import Foundation
import CoreGraphics

enum TextSimilarity {
    /// Lowercased, whitespace/punctuation-free key used for voting and dedupe.
    static func normalized(_ text: String) -> String {
        text.lowercased().unicodeScalars.filter { scalar in
            !CharacterSet.whitespacesAndNewlines.contains(scalar)
                && !CharacterSet.punctuationCharacters.contains(scalar)
        }.map(String.init).joined()
    }

    /// Character edit-distance similarity in 0...1.
    static func similarity(_ lhs: String, _ rhs: String) -> Double {
        let a = Array(normalized(lhs))
        let b = Array(normalized(rhs))
        if a.isEmpty && b.isEmpty { return 1.0 }
        if a.isEmpty || b.isEmpty { return 0.0 }
        if a == b { return 1.0 }
        var previous = Array(0...b.count)
        var current = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            current[0] = i
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
            }
            swap(&previous, &current)
        }
        let distance = previous[b.count]
        return max(0.0, 1.0 - Double(distance) / Double(max(a.count, b.count)))
    }
}

struct StableCandidate: Sendable {
    let id: Int
    let text: String
    let box: CGRect
    let confidence: Float
    let lowConfidence: Bool
    let firstSeen: TimeInterval
    let seenAt: TimeInterval
}

struct UnconfirmedCandidate: Sendable {
    let id: Int
    let text: String
    let box: CGRect
    let confidence: Float
    let firstSeen: TimeInterval
}

enum TrackerEvent: Sendable {
    case stable(StableCandidate)
    case unconfirmed(UnconfirmedCandidate)
}

private struct TrackedCandidate {
    let id: Int
    var box: CGRect
    var velocity: CGVector
    var firstSeen: TimeInterval
    var lastSeen: TimeInterval
    var seenFrames: Int
    var votes: [String: Int]
    var confidenceByText: [String: [Float]]
    var lastText: String
    var lowConfidenceFrames: Int
    var submitted: Bool
    var unconfirmedEmitted: Bool
}

private struct MatchPair {
    let observationIndex: Int
    let trackID: Int
    let cost: Double
}

/// Multi-frame line tracker: predicts moving boxes, greedily matches OCR lines,
/// votes on the text, rejects edge-truncated lines and emits one stable event
/// per line. Low-confidence lines require an extra vote and are rechecked by
/// the pipeline using a cropped/upscaled image.
final class TextTracker {
    private var tracks: [TrackedCandidate] = []
    private var nextID = 0
    private var recentSubmitted: [String: TimeInterval] = [:]

    private let expiry: TimeInterval = 1.1
    private let submissionCooldown: TimeInterval = 5.0
    private let maxStableAge: TimeInterval = 4.5

    func reset() {
        tracks.removeAll()
        nextID = 0
        recentSubmitted.removeAll()
    }

    func isActive(id: Int, now: TimeInterval) -> Bool {
        guard let track = tracks.first(where: { $0.id == id }) else { return false }
        return now - track.lastSeen <= 1.0 && now - track.firstSeen <= maxStableAge
    }

    func ingest(observations: [OCRObservation], timestamp: TimeInterval) -> [TrackerEvent] {
        purgeOldSubmissions(now: timestamp)

        // 1. Greedy global assignment by lowest cost. Costs use the predicted
        // box so steady horizontal/vertical scrolling does not confuse lines.
        var pairs: [MatchPair] = []
        for (obsIndex, observation) in observations.enumerated() {
            for track in tracks {
                let predicted = predictedBox(for: track, at: timestamp)
                if let cost = matchCost(observation: observation, predicted: predicted, track: track) {
                    pairs.append(MatchPair(observationIndex: obsIndex, trackID: track.id, cost: cost))
                }
            }
        }
        pairs.sort { $0.cost < $1.cost }

        var indexByID = [Int: Int]()
        for (index, track) in tracks.enumerated() { indexByID[track.id] = index }

        var usedObservations = Set<Int>()
        var usedTracks = Set<Int>()
        for pair in pairs {
            if usedObservations.contains(pair.observationIndex) || usedTracks.contains(pair.trackID) {
                continue
            }
            guard let trackIndex = indexByID[pair.trackID] else { continue }
            let observation = observations[pair.observationIndex]
            usedObservations.insert(pair.observationIndex)
            usedTracks.insert(pair.trackID)

            var track = tracks[trackIndex]
            let dt = timestamp - track.lastSeen
            let oldCenter = center(of: track.box)
            let newCenter = center(of: observation.box)
            if dt > 0.001 {
                let measuredDX = Double((newCenter.x - oldCenter.x) / CGFloat(dt))
                let measuredDY = Double((newCenter.y - oldCenter.y) / CGFloat(dt))
                let clampedDX = max(-1.0, min(1.0, measuredDX))
                let clampedDY = max(-1.0, min(1.0, measuredDY))
                let blendedDX = Double(track.velocity.dx) * 0.5 + clampedDX * 0.5
                let blendedDY = Double(track.velocity.dy) * 0.5 + clampedDY * 0.5
                track.velocity = CGVector(dx: blendedDX, dy: blendedDY)
            }
            track.box = observation.box
            track.lastSeen = timestamp
            track.seenFrames += 1
            track.votes[observation.text, default: 0] += 1
            track.confidenceByText[observation.text, default: []].append(observation.confidence)
            track.lastText = observation.text
            if observation.confidence < 0.55 { track.lowConfidenceFrames += 1 }
            tracks[trackIndex] = track
        }

        // 2. Unmatched observations start new tracks.
        for (obsIndex, observation) in observations.enumerated() where !usedObservations.contains(obsIndex) {
            nextID += 1
            let newTrack = TrackedCandidate(
                id: nextID,
                box: observation.box,
                velocity: .zero,
                firstSeen: timestamp,
                lastSeen: timestamp,
                seenFrames: 1,
                votes: [observation.text: 1],
                confidenceByText: [observation.text: [observation.confidence]],
                lastText: observation.text,
                lowConfidenceFrames: observation.confidence < 0.55 ? 1 : 0,
                submitted: false,
                unconfirmedEmitted: false
            )
            tracks.append(newTrack)
        }

        // 3. Expire disappeared tracks.
        tracks.removeAll { timestamp - $0.lastSeen > expiry || timestamp - $0.firstSeen > maxStableAge + 1.0 }

        // 4. Emit stable / unconfirmed events.
        var events: [TrackerEvent] = []
        for index in tracks.indices {
            if tracks[index].submitted { continue }
            let track = tracks[index]

            if let unconfirmed = makeUnconfirmedIfNeeded(track: track, now: timestamp) {
                tracks[index].unconfirmedEmitted = true
                events.append(.unconfirmed(unconfirmed))
            }

            guard let stable = makeStableIfReady(track: tracks[index], now: timestamp) else {
                continue
            }
            let key = TextSimilarity.normalized(stable.text)
            if let previous = recentSubmitted[key], timestamp - previous < submissionCooldown {
                // Same text was emitted moments ago by another line. Suppress
                // the duplicate but keep the track alive for result relevance.
                tracks[index].submitted = true
                continue
            }
            recentSubmitted[key] = timestamp
            tracks[index].submitted = true
            events.append(.stable(stable))
        }
        return events
    }

    private func makeStableIfReady(track: TrackedCandidate, now: TimeInterval) -> StableCandidate? {
        let age = now - track.firstSeen
        guard age > 0, age <= maxStableAge else { return nil }
        guard let best = bestText(for: track) else { return nil }
        // The most recent OCR read must agree with the winning vote; otherwise
        // wait for the line to stop flickering.
        guard track.lastText == best.text else { return nil }

        let bestVotes = best.votes
        let totalVotes = track.votes.values.reduce(0, +)
        guard totalVotes > 0, Double(bestVotes) / Double(totalVotes) >= 0.60 else { return nil }

        let box = track.box
        // Do not submit text touching the ROI boundary: it is likely cut off.
        guard box.minX > 0.012, box.maxX < 0.988, box.minY > 0.01, box.maxY < 0.99 else { return nil }

        let lowConfidence = best.confidence < 0.62 || track.lowConfidenceFrames > 0
        let requiredVotes = lowConfidence ? 3 : 2
        guard bestVotes >= requiredVotes else { return nil }

        return StableCandidate(
            id: track.id,
            text: best.text,
            box: box,
            confidence: best.confidence,
            lowConfidence: lowConfidence,
            firstSeen: track.firstSeen,
            seenAt: now
        )
    }

    private func makeUnconfirmedIfNeeded(track: TrackedCandidate, now: TimeInterval) -> UnconfirmedCandidate? {
        guard !track.unconfirmedEmitted, track.seenFrames >= 2, now - track.firstSeen >= 0.55 else {
            return nil
        }
        guard let best = bestText(for: track) else { return nil }
        let lowRatio = Double(track.lowConfidenceFrames) / Double(max(1, track.seenFrames))
        guard best.confidence < 0.50 || (lowRatio >= 0.5 && best.confidence < 0.62) else {
            return nil
        }
        return UnconfirmedCandidate(
            id: track.id,
            text: best.text,
            box: track.box,
            confidence: best.confidence,
            firstSeen: track.firstSeen
        )
    }

    private func bestText(for track: TrackedCandidate) -> (text: String, votes: Int, confidence: Float)? {
        let sorted = track.votes.sorted { lhs, rhs in
            if lhs.key == rhs.key { return false }
            if lhs.value != rhs.value { return lhs.value > rhs.value }
            if lhs.key == track.lastText { return true }
            if rhs.key == track.lastText { return false }
            return lhs.key.count > rhs.key.count
        }
        guard let first = sorted.first else { return nil }
        let confidences = track.confidenceByText[first.key] ?? []
        let average = confidences.isEmpty ? 0 : confidences.reduce(0, +) / Float(confidences.count)
        return (first.key, first.value, average)
    }

    private func predictedBox(for track: TrackedCandidate, at now: TimeInterval) -> CGRect {
        let dt = max(0, min(0.5, now - track.lastSeen))
        return track.box.offsetBy(
            dx: CGFloat(track.velocity.dx) * CGFloat(dt),
            dy: CGFloat(track.velocity.dy) * CGFloat(dt)
        )
    }

    private func matchCost(
        observation: OCRObservation,
        predicted: CGRect,
        track: TrackedCandidate
    ) -> Double? {
        let dx = Double(observation.box.midX - predicted.midX)
        let dy = Double(observation.box.midY - predicted.midY)
        let distance = hypot(dx, dy)
        let intersection = intersectionArea(observation.box, predicted)
        let unionArea = Double(observation.box.width * observation.box.height + predicted.width * predicted.height) - intersection
        let iou = unionArea > 0.00001 ? intersection / unionArea : 0
        let similarity = TextSimilarity.similarity(observation.text, track.lastText)
        let sameLine = abs(dy) <= 0.075

        if distance <= 0.16 && iou > 0.01 {
            return distance + (1 - iou) * 0.06 - similarity * 0.04
        }
        if distance <= 0.16 {
            return distance + 0.04 - similarity * 0.03
        }
        if sameLine && similarity >= 0.55 && distance <= 0.65 {
            return distance * 0.5 + (1 - similarity) * 0.2
        }
        if sameLine && iou > 0.03 && distance <= 0.35 {
            return distance + 0.1 - similarity * 0.05
        }
        return nil
    }

    private func center(of rect: CGRect) -> CGPoint {
        CGPoint(x: rect.midX, y: rect.midY)
    }

    private func intersectionArea(_ lhs: CGRect, _ rhs: CGRect) -> Double {
        guard lhs.intersects(rhs) else { return 0 }
        let intersection = lhs.intersection(rhs)
        return Double(intersection.width * intersection.height)
    }

    private func purgeOldSubmissions(now: TimeInterval) {
        recentSubmitted = recentSubmitted.filter { now - $0.value < submissionCooldown }
    }
}
