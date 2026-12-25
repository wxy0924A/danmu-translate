import Foundation
import AVFoundation
import AVKit
import CoreMedia
import CoreVideo
import CoreImage
import UIKit
import Combine

/// Host UIView whose backing layer is the sample-buffer layer used both inline
/// and as the PiP source. SwiftUI must keep this view in the window so the same
/// layer can continue rendering while the app is in the background.
final class SubtitleDisplayView: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }

    var displayLayer: AVSampleBufferDisplayLayer {
        layer as! AVSampleBufferDisplayLayer
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        displayLayer.videoGravity = .resizeAspect
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

@MainActor
final class SubtitlePiPController: NSObject, ObservableObject {
    let displayView = SubtitleDisplayView()

    @Published private(set) var isActive = false
    @Published private(set) var isStarting = false
    @Published private(set) var statusText = "画中画未开启"

    private var pipController: AVPictureInPictureController?
    private var timer: Timer?
    private var entries: [SubtitleEntry] = []
    private var lastSignature = ""
    private var configured = false

    private let canvasSize = CGSize(width: 720, height: 405)
    private let ciContext = CIContext(options: [.cacheIntermediates: false])
    private let colorSpace = CGColorSpaceCreateDeviceRGB()
    private var pixelBufferPool: CVPixelBufferPool?
    private var poolSize = CGSize.zero

    override init() {
        super.init()
        displayView.backgroundColor = .black
        displayView.displayLayer.videoGravity = .resizeAspect
    }

    var isSupported: Bool {
        AVPictureInPictureController.isPictureInPictureSupported()
    }

    /// Call after the display view has been added to a window.
    func attach() {
        configureIfNeeded()
        startTimer()
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 100_000_000)
            self?.render(force: true)
        }
    }

    func configureIfNeeded() {
        guard !configured else { return }
        configured = true

        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            statusText = "当前设备不支持画中画"
            return
        }

        let source = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: displayView.displayLayer,
            playbackDelegate: self
        )
        let controller = AVPictureInPictureController(contentSource: source)
        controller.delegate = self
        controller.requiresLinearPlayback = true
        controller.canStartPictureInPictureAutomaticallyFromInline = false
        pipController = controller
        startTimer()
    }

    /// Explicit user-triggered PiP start. Must be called while the app is in
    /// the foreground; iOS may decline if the layer has no renderable content yet.
    func start() async {
        configureIfNeeded()
        guard let controller = pipController else {
            statusText = "当前设备不支持画中画"
            return
        }
        if controller.isPictureInPictureActive {
            isActive = true
            statusText = "画中画已开启"
            return
        }
        if isStarting { return }

        isStarting = true
        statusText = "正在开启画中画…"
        activateAudioSession()
        render(force: true)

        // The layer becomes PiP-ready a moment after the first enqueued frame.
        for _ in 0..<50 {
            if Task.isCancelled { break }
            if controller.isPictureInPicturePossible {
                controller.startPictureInPicture()
                isStarting = false
                return
            }
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        isStarting = false
        if !controller.isPictureInPictureActive {
            statusText = "画中画尚未就绪：请保持 App 在前台后重试"
        }
    }

    func stop() {
        isStarting = false
        pipController?.stopPictureInPicture()
        isActive = false
        statusText = "画中画已关闭"
    }

    /// Stops PiP and releases the background audio session.
    func shutdown() {
        stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    func update(entries: [SubtitleEntry]) {
        let now = Date()
        self.entries = Array(entries.filter { $0.expiresAt > now }.suffix(2))
        renderIfChanged()
    }

    private func startTimer() {
        guard timer == nil else { return }
        let newTimer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tick()
            }
        }
        RunLoop.main.add(newTimer, forMode: .common)
        timer = newTimer
    }

    private func tick() {
        let now = Date()
        let before = entries.count
        entries.removeAll { $0.expiresAt <= now }
        if entries.count != before {
            renderIfChanged()
        }
        if displayView.displayLayer.status == .failed {
            displayView.displayLayer.flush()
            render(force: true)
        }
    }

    private func currentSignature() -> String {
        entries.map { "\($0.id.uuidString)|\($0.kind.rawValue)|\($0.text)" }.joined(separator: "\n")
    }

    private func renderIfChanged() {
        if currentSignature() != lastSignature {
            render(force: true)
        }
    }

    private func activateAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            // Audio activation is best-effort; PiP layer can still start inline.
        }
    }

    private func render(force: Bool) {
        let signature = currentSignature()
        if !force && signature == lastSignature { return }

        guard let image = makeCanvasImage()?.cgImage else { return }
        guard let pixelBuffer = makePixelBuffer(from: image) else { return }
        guard let sampleBuffer = makeSampleBuffer(from: pixelBuffer) else { return }

        if displayView.displayLayer.status == .failed {
            displayView.displayLayer.flush()
        }
        displayView.displayLayer.enqueue(sampleBuffer)
        lastSignature = signature
    }

    private func makeSampleBuffer(from pixelBuffer: CVPixelBuffer) -> CMSampleBuffer? {
        var formatDescription: CMVideoFormatDescription?
        let formatStatus = CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescriptionOut: &formatDescription
        )
        guard formatStatus == noErr, let formatDescription else { return nil }

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 30),
            presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        let sampleStatus = CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescription: formatDescription,
            sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer
        )
        guard sampleStatus == noErr else { return nil }
        return sampleBuffer
    }

    private func makePixelBuffer(from cgImage: CGImage) -> CVPixelBuffer? {
        if poolSize != canvasSize || pixelBufferPool == nil {
            let attributes: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
                kCVPixelBufferWidthKey as String: Int(canvasSize.width),
                kCVPixelBufferHeightKey as String: Int(canvasSize.height),
                kCVPixelBufferCGImageCompatibilityKey as String: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()
            ]
            CVPixelBufferPoolCreate(
                kCFAllocatorDefault,
                nil,
                attributes as CFDictionary,
                &pixelBufferPool
            )
            poolSize = canvasSize
        }
        guard let pool = pixelBufferPool else { return nil }
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pixelBuffer)
        guard status == kCVReturnSuccess, let pixelBuffer else { return nil }
        let bounds = CGRect(origin: .zero, size: canvasSize)
        ciContext.render(
            CIImage(cgImage: cgImage),
            to: pixelBuffer,
            bounds: bounds,
            colorSpace: colorSpace
        )
        return pixelBuffer
    }

    private func makeCanvasImage() -> UIImage? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: canvasSize, format: format)
        return renderer.image { rendererContext in
            drawCanvas(in: rendererContext.cgContext)
        }
    }

    private func drawCanvas(in context: CGContext) {
        let backgroundColor = UIColor(red: 0.035, green: 0.047, blue: 0.078, alpha: 1.0)
        backgroundColor.setFill()
        context.fill(CGRect(origin: .zero, size: canvasSize))

        let panel = CGRect(x: 20, y: 20, width: canvasSize.width - 40, height: canvasSize.height - 40)
        let panelPath = UIBezierPath(roundedRect: panel, cornerRadius: 24)
        UIColor(white: 1.0, alpha: 0.055).setFill()
        panelPath.fill()
        UIColor(white: 1.0, alpha: 0.11).setStroke()
        panelPath.lineWidth = 1.5
        panelPath.stroke()

        let now = Date()
        let visible = Array(entries.filter { $0.expiresAt > now }.suffix(2))
        if visible.isEmpty {
            drawWaiting(in: context)
        } else if visible.count == 1 {
            drawSingle(visible[0])
        } else {
            drawPair(visible[0], visible[1])
        }
    }

    private func drawWaiting(in context: CGContext) {
        let title = "等待屏幕画面"
        let titleAttributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 34, weight: .bold),
            .foregroundColor: UIColor.white.withAlphaComponent(0.94)
        ]
        let titleSize = (title as NSString).size(withAttributes: titleAttributes)
        (title as NSString).draw(
            at: CGPoint(x: (canvasSize.width - titleSize.width) / 2, y: 126),
            withAttributes: titleAttributes
        )

        let subtitle = "开启屏幕共享后，打开 TikTok 即可自动识别弹幕"
        let subtitleAttributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 21, weight: .medium),
            .foregroundColor: UIColor.white.withAlphaComponent(0.55)
        ]
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        var centerAttributes = subtitleAttributes
        centerAttributes[.paragraphStyle] = paragraph
        (subtitle as NSString).draw(
            with: CGRect(x: 48, y: 208, width: canvasSize.width - 96, height: 88),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: centerAttributes,
            context: nil
        )
    }

    private func drawSingle(_ entry: SubtitleEntry) {
        let badgeRect = drawBadge(entry.kind.badge, origin: CGPoint(x: 42, y: 46), fontSize: 19)
        let textTop = badgeRect.maxY + 22
        let rect = CGRect(x: 42, y: textTop, width: canvasSize.width - 84, height: 294 - textTop)
        drawCaption(entry.text, in: rect, fontSize: 33, weight: .semibold)
    }

    private func drawPair(_ first: SubtitleEntry, _ second: SubtitleEntry) {
        drawBlock(first, top: 38, bottom: 190)
        let divider = UIBezierPath()
        divider.move(to: CGPoint(x: 42, y: 195))
        divider.addLine(to: CGPoint(x: canvasSize.width - 42, y: 195))
        divider.lineWidth = 1
        UIColor(white: 1.0, alpha: 0.10).setStroke()
        divider.stroke()
        drawBlock(second, top: 204, bottom: 350)
    }

    private func drawBlock(_ entry: SubtitleEntry, top: CGFloat, bottom: CGFloat) {
        let badgeRect = drawBadge(entry.kind.badge, origin: CGPoint(x: 42, y: top), fontSize: 16)
        let rect = CGRect(
            x: 42,
            y: badgeRect.maxY + 8,
            width: canvasSize.width - 84,
            height: max(20, bottom - badgeRect.maxY - 10)
        )
        drawCaption(entry.text, in: rect, fontSize: 25, weight: .medium)
    }

    @discardableResult
    private func drawBadge(_ text: String, origin: CGPoint, fontSize: CGFloat) -> CGRect {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: fontSize, weight: .bold),
            .foregroundColor: UIColor.white
        ]
        let size = (text as NSString).size(withAttributes: attributes)
        let rect = CGRect(x: origin.x, y: origin.y, width: size.width + 24, height: size.height + 8)
        let path = UIBezierPath(roundedRect: rect, cornerRadius: rect.height / 2)
        badgeColor(for: text).setFill()
        path.fill()
        (text as NSString).draw(
            at: CGPoint(x: rect.minX + 12, y: rect.minY + 4),
            withAttributes: attributes
        )
        return rect
    }

    private func badgeColor(for badge: String) -> UIColor {
        switch badge {
        case "译":
            return UIColor(red: 0.11, green: 0.66, blue: 0.40, alpha: 0.95)
        case "未确认":
            return UIColor(red: 0.75, green: 0.20, blue: 0.23, alpha: 0.95)
        default:
            return UIColor(red: 0.72, green: 0.43, blue: 0.17, alpha: 0.95)
        }
    }

    private func drawCaption(_ text: String, in rect: CGRect, fontSize: CGFloat, weight: UIFont.Weight) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineSpacing = 4
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: fontSize, weight: weight),
            .foregroundColor: UIColor.white.withAlphaComponent(0.96),
            .paragraphStyle: paragraph
        ]
        (text as NSString).draw(
            with: rect,
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: attributes,
            context: nil
        )
    }
}

extension SubtitlePiPController: AVPictureInPictureControllerDelegate {
    // AVKit may call these from any thread. Keep the delegate requirements
    // nonisolated, then hop to the main actor before touching published state.
    nonisolated func pictureInPictureControllerDidStartPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isActive = true
            self.isStarting = false
            self.statusText = "画中画已开启"
            self.render(force: true)
        }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isActive = false
            self.isStarting = false
            self.statusText = "画中画已关闭"
        }
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        let message = error.localizedDescription
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isActive = false
            self.isStarting = false
            self.statusText = "画中画启动失败：\(message)"
        }
    }
}

extension SubtitlePiPController: AVPictureInPictureSampleBufferPlaybackDelegate {
    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        didTransitionToRenderSize newRenderSize: CMVideoDimensions
    ) {
        // The subtitle canvas has a fixed 720x405 layout; no relayout is needed.
    }

    nonisolated func pictureInPictureControllerTimeRangeForPlayback(
        _ pictureInPictureController: AVPictureInPictureController
    ) -> CMTimeRange {
        CMTimeRange(start: .zero, duration: .positiveInfinity)
    }

    nonisolated func pictureInPictureControllerIsPlaybackPaused(
        _ pictureInPictureController: AVPictureInPictureController
    ) -> Bool {
        false
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        setPlaying playing: Bool
    ) {
        guard !playing else { return }
        // Keep the live subtitle stream alive if the user taps pause in PiP.
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.activateAudioSession()
            self.render(force: true)
            if #available(iOS 16.0, *) {
                pictureInPictureController.invalidatePlaybackState()
            }
        }
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        skipByInterval skipInterval: CMTime,
        completion completionHandler: @escaping () -> Void
    ) {
        completionHandler()
    }
}
