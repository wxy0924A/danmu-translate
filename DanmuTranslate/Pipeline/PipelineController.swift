import Foundation
import UIKit
import Combine
import CoreGraphics

/// Main-thread orchestrator: poll the App Group ring, OCR at most one frame at a
/// time, track/vote text, recheck low-confidence lines, translate up to two
/// lines concurrently, then publish verified results to the subtitle store.
@MainActor
final class PipelineController: ObservableObject {
    struct Stats {
        var ocrFrames = 0
        var stable = 0
        var translated = 0
        var passthrough = 0
        var fallback = 0
        var unconfirmed = 0
        var cached = 0
        var queued = 0
        var dropped = 0
    }

    @Published private(set) var isRunning = false
    @Published private(set) var statusText = "未启动"
    @Published private(set) var lastError: String?
    @Published private(set) var lastFramePreview: UIImage?
    @Published private(set) var lastFrameAgeText = "—"
    @Published private(set) var lastOCRAt: Date?
    @Published private(set) var isFrameStale = false
    @Published private(set) var stats = Stats()

    let pip: SubtitlePiPController
    let store: SubtitleStore
    let settings: AppSettings

    private let ring: SharedFrameRing?
    private let ocr = OCRService()
    private let tracker = TextTracker()
    private let client = DeepSeekClient()

    private var loopTask: Task<Void, Never>?
    private var sessionID = UUID()
    private var lastSequence: UInt64 = 0
    private var lastFrameAt: Date?
    private var lastPreviewAt = Date.distantPast
    private var pendingRechecks = 0

    private var queue: [TranslationJob] = []
    private var activeJobs: [UUID: ActiveJob] = [:]
    private var cache: [String: String] = [:]
    private var cacheOrder: [String] = []

    private struct TranslationJob: Identifiable, Sendable {
        let id: UUID
        let trackID: Int
        let source: String
        let firstSeen: TimeInterval
        let enqueuedAt: Date
        let deadline: Date
    }

    private struct ActiveJob {
        let job: TranslationJob
        let task: Task<Void, Never>
    }

    private enum TranslationOutcome {
        case success(String)
        case failure(String)
    }

    init(settings: AppSettings) {
        self.settings = settings
        self.pip = SubtitlePiPController()
        self.store = SubtitleStore()
        self.ring = SharedFrameRing()
    }

    var queueCount: Int { queue.count }
    var activeCount: Int { activeJobs.count }

    func start() {
        guard !isRunning else { return }
        guard ring != nil else {
            statusText = "App Group 不可用，无法读取屏幕画面"
            lastError = "请在主 App 与广播扩展中配置相同的 App Group（当前为 \(SharedConstants.appGroupID)）。"
            return
        }
        sessionID = UUID()
        isRunning = true
        isFrameStale = false
        lastSequence = 0
        lastFrameAt = nil
        lastPreviewAt = .distantPast
        lastFrameAgeText = "—"
        lastOCRAt = nil
        lastError = settings.hasAPIKey ? nil : "未配置 DeepSeek API Key，当前只显示原文"
        statusText = settings.hasAPIKey ? "等待屏幕画面…" : "未配置 API Key：只显示原文"
        stats = Stats()
        tracker.reset()
        queue.removeAll()
        pendingRechecks = 0
        store.removeAll()
        pip.update(entries: [])
        loopTask = Task { [weak self] in
            await self?.runLoop()
        }
    }

    /// Stops OCR and translation but leaves PiP alone.
    func stop() {
        isRunning = false
        sessionID = UUID()
        loopTask?.cancel()
        loopTask = nil
        queue.removeAll()
        for active in activeJobs.values {
            active.task.cancel()
        }
        activeJobs.removeAll()
        pendingRechecks = 0
        isFrameStale = false
        statusText = "已停止"
        store.removeAll()
        pip.update(entries: [])
    }

    /// Full stop from the home screen: OCR, translation, PiP and audio session.
    func stopAll() {
        stop()
        pip.shutdown()
    }

    private func runLoop() async {
        let session = sessionID
        let waitingStartedAt = Date()
        while !Task.isCancelled && isRunning && session == sessionID {
            let cycleStart = Date()
            if let frame = ring?.latest() {
                let now = Date()
                lastFrameAt = now
                if isFrameStale { isFrameStale = false }
                lastFrameAgeText = String(
                    format: "%.2f s",
                    max(0, now.timeIntervalSince1970 - frame.metadata.timestamp)
                )
                if frame.metadata.sequence != lastSequence {
                    lastSequence = frame.metadata.sequence
                    await process(frame: frame)
                    guard session == sessionID, !Task.isCancelled else { return }
                }
            } else {
                let now = Date()
                let hasBeenWaitingTooLong: Bool
                if let lastFrameAt {
                    hasBeenWaitingTooLong = now.timeIntervalSince(lastFrameAt) > 1.2
                } else {
                    hasBeenWaitingTooLong = now.timeIntervalSince(waitingStartedAt) > 1.2
                }
                if hasBeenWaitingTooLong && !isFrameStale && isRunning {
                    isFrameStale = true
                }
            }

            expireJobs(now: Date())
            updateIdleStatus()
            refreshDisplay()

            let elapsed = Date().timeIntervalSince(cycleStart)
            let sleepSeconds = max(0.02, 0.2 - elapsed)
            try? await Task.sleep(nanoseconds: UInt64(sleepSeconds * 1_000_000_000))
        }
    }

    private func process(frame: SharedFrame) async {
        guard let cgImage = frame.makeCGImage() else { return }
        if Date().timeIntervalSince(lastPreviewAt) > 0.35 {
            lastPreviewAt = Date()
            lastFramePreview = UIImage(cgImage: cgImage)
        }
        do {
            let observations = try await ocr.recognize(cgImage: cgImage)
            guard isRunning, !Task.isCancelled else { return }
            stats.ocrFrames += 1
            lastOCRAt = Date()
            let events = tracker.ingest(observations: observations, timestamp: frame.metadata.timestamp)
            for event in events {
                handle(event, cgImage: cgImage)
            }
        } catch {
            if !Task.isCancelled && isRunning {
                lastError = "OCR 失败：\(error.localizedDescription)"
            }
        }
    }

    private func handle(_ event: TrackerEvent, cgImage: CGImage) {
        switch event {
        case .unconfirmed(let candidate):
            stats.unconfirmed += 1
            guard isRunning, isTrackDeliverable(id: candidate.id, firstSeen: candidate.firstSeen) else { return }
            store.add(
                source: TextSimilarity.normalized(candidate.text),
                text: candidate.text,
                kind: .unconfirmed
            )
            refreshDisplay()

        case .stable(let candidate):
            stats.stable += 1
            guard isRunning, isTrackDeliverable(id: candidate.id, firstSeen: candidate.firstSeen) else { return }
            let session = sessionID
            pendingRechecks += 1
            Task { @MainActor [weak self] in
                guard let self else { return }
                defer {
                    if self.sessionID == session {
                        self.pendingRechecks = max(0, self.pendingRechecks - 1)
                    }
                }
                guard self.isRunning, self.sessionID == session else { return }

                var text = candidate.text
                if candidate.lowConfidence {
                    var recheckResult: OCRObservation?
                    do {
                        recheckResult = try await self.ocr.recognizeTop(
                            cgImage: cgImage,
                            normalizedBox: candidate.box
                        )
                    } catch {
                        recheckResult = nil
                    }
                    guard self.isRunning, self.sessionID == session else { return }
                    let accepted = recheckResult.map { result in
                        result.confidence >= 0.55
                            && (TextSimilarity.similarity(result.text, candidate.text) >= 0.55
                                || result.confidence >= 0.82)
                    } ?? false
                    guard accepted, let verified = recheckResult else {
                        let fallback = recheckResult?.text ?? candidate.text
                        self.stats.unconfirmed += 1
                        if self.isTrackDeliverable(id: candidate.id, firstSeen: candidate.firstSeen) {
                            self.store.add(
                                source: TextSimilarity.normalized(fallback),
                                text: fallback,
                                kind: .unconfirmed
                            )
                            self.refreshDisplay()
                        }
                        return
                    }
                    text = verified.text
                }
                self.enqueueTranslation(source: text, track: candidate)
            }
        }
    }

    private func enqueueTranslation(source: String, track: StableCandidate) {
        guard isRunning, isTrackDeliverable(id: track.id, firstSeen: track.firstSeen) else {
            stats.dropped += 1
            return
        }
        let clean = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        let key = TextSimilarity.normalized(clean)

        if LanguageHeuristic.isMostlyChinese(clean) {
            store.add(source: key, text: clean, kind: .original)
            stats.passthrough += 1
            refreshDisplay()
            return
        }
        if let cached = cachedTranslation(for: clean) {
            store.add(source: key, text: cached, kind: .translation)
            stats.cached += 1
            refreshDisplay()
            return
        }

        let now = Date()
        let deadline = Date(timeIntervalSince1970: track.seenAt)
            .addingTimeInterval(TranslationContract.productionTimeout)
        guard now < deadline else {
            lastError = "翻译超时"
            store.add(source: key, text: clean, kind: .original)
            stats.fallback += 1
            refreshDisplay()
            return
        }
        guard settings.translationOptions() != nil else {
            lastError = "未配置 DeepSeek API Key 或接口地址，当前显示原文"
            store.add(source: key, text: clean, kind: .original)
            stats.fallback += 1
            refreshDisplay()
            return
        }

        let job = TranslationJob(
            id: UUID(),
            trackID: track.id,
            source: clean,
            firstSeen: track.firstSeen,
            enqueuedAt: now,
            deadline: deadline
        )
        queue.append(job)
        stats.queued += 1
        pump()
    }

    /// At most two in-flight requests. Jobs beyond that wait for a free slot,
    /// but never past their deadline.
    private func pump() {
        while activeJobs.count < 2, !queue.isEmpty {
            let job = queue.removeFirst()
            let now = Date()
            guard isRunning, now < job.deadline else {
                deliver(job, outcome: .failure("翻译排队超时"))
                continue
            }
            guard isJobTrackAlive(job, now: now) else {
                stats.dropped += 1
                continue
            }
            guard let options = settings.translationOptions() else {
                deliver(job, outcome: .failure("未配置 DeepSeek API Key 或接口地址"))
                continue
            }

            let task = Task { [weak self] in
                guard let self else { return }
                let outcome: TranslationOutcome
                do {
                    let raw = try await self.client.translate(source: job.source, options: options)
                    let validated = try TranslationValidator.validate(raw: raw, source: job.source)
                    outcome = .success(validated)
                } catch is CancellationError {
                    return
                } catch {
                    if Task.isCancelled { return }
                    outcome = .failure(error.localizedDescription)
                }
                if Task.isCancelled { return }
                self.finishJob(id: job.id, outcome: outcome)
            }
            activeJobs[job.id] = ActiveJob(job: job, task: task)
        }
    }

    private func finishJob(id: UUID, outcome: TranslationOutcome) {
        guard let active = activeJobs.removeValue(forKey: id) else { return }
        deliver(active.job, outcome: outcome)
        pump()
    }

    private func expireJobs(now: Date) {
        let expiredActive = activeJobs.filter { now >= $0.value.job.deadline }
        for (id, active) in expiredActive {
            activeJobs.removeValue(forKey: id)
            active.task.cancel()
            deliver(active.job, outcome: .failure("翻译超时"))
        }

        let expiredQueued = queue.filter { now >= $0.deadline }
        if !expiredQueued.isEmpty {
            queue.removeAll { now >= $0.deadline }
            for job in expiredQueued {
                deliver(job, outcome: .failure("翻译排队超时"))
            }
        }

        let nowSeconds = now.timeIntervalSince1970
        let deadQueued = queue.filter { !tracker.isActive(id: $0.trackID, now: nowSeconds) }
        if !deadQueued.isEmpty {
            queue.removeAll { !tracker.isActive(id: $0.trackID, now: nowSeconds) }
            stats.dropped += deadQueued.count
        }

        pump()
    }

    private func deliver(_ job: TranslationJob, outcome: TranslationOutcome) {
        switch outcome {
        case .success(let translation):
            putInCache(source: job.source, translation: translation)
            guard isRunning, isTrackDeliverable(id: job.trackID, firstSeen: job.firstSeen) else {
                stats.dropped += 1
                return
            }
            store.add(
                source: TextSimilarity.normalized(job.source),
                text: translation,
                kind: .translation
            )
            stats.translated += 1
            lastError = nil
            refreshDisplay()

        case .failure(let message):
            guard isRunning, isTrackDeliverable(id: job.trackID, firstSeen: job.firstSeen) else {
                stats.dropped += 1
                return
            }
            lastError = message
            store.add(
                source: TextSimilarity.normalized(job.source),
                text: job.source,
                kind: .original
            )
            stats.fallback += 1
            refreshDisplay()
        }
    }

    private func isTrackDeliverable(id: Int, firstSeen: TimeInterval, now: Date = Date()) -> Bool {
        let nowSeconds = now.timeIntervalSince1970
        guard nowSeconds - firstSeen <= 4.0 else { return false }
        return tracker.isActive(id: id, now: nowSeconds)
    }

    private func isJobTrackAlive(_ job: TranslationJob, now: Date) -> Bool {
        let nowSeconds = now.timeIntervalSince1970
        guard nowSeconds - job.firstSeen <= 4.0 else { return false }
        return tracker.isActive(id: job.trackID, now: nowSeconds)
    }

    private func updateIdleStatus() {
        guard isRunning else { return }
        if isFrameStale {
            statusText = "未收到屏幕画面：请确认屏幕共享已开始，且 App 与扩展属于同一 App Group"
            return
        }
        if !settings.hasAPIKey {
            statusText = "未配置 API Key：只显示原文"
            return
        }
        if !queue.isEmpty || !activeJobs.isEmpty || pendingRechecks > 0 {
            statusText = "翻译中…"
        } else {
            statusText = "运行中"
        }
    }

    private func refreshDisplay() {
        store.prune()
        pip.update(entries: store.visibleEntries)
    }

    private func cachedTranslation(for source: String) -> String? {
        let key = TextSimilarity.normalized(source)
        guard let value = cache[key] else { return nil }
        cacheOrder.removeAll { $0 == key }
        cacheOrder.append(key)
        return value
    }

    private func putInCache(source: String, translation: String) {
        let key = TextSimilarity.normalized(source)
        guard !key.isEmpty else { return }
        cache[key] = translation
        cacheOrder.removeAll { $0 == key }
        cacheOrder.append(key)
        while cacheOrder.count > 50 {
            let oldest = cacheOrder.removeFirst()
            cache.removeValue(forKey: oldest)
        }
    }
}
