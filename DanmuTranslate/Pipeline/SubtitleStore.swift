import Foundation
import Combine

enum SubtitleKind: String, Sendable {
    case translation
    case original
    case unconfirmed

    var badge: String {
        switch self {
        case .translation: return "译"
        case .original: return "原文"
        case .unconfirmed: return "未确认"
        }
    }
}

struct SubtitleEntry: Identifiable, Equatable, Sendable {
    let id: UUID
    let source: String
    let text: String
    let kind: SubtitleKind
    let createdAt: Date
    let expiresAt: Date
}

/// The PiP overlay keeps only the newest one or two entries. Each entry lives
/// for three seconds unless pushed out by newer captions.
@MainActor
final class SubtitleStore: ObservableObject {
    @Published private(set) var entries: [SubtitleEntry] = []
    private let lifetime: TimeInterval = 3.0

    var visibleEntries: [SubtitleEntry] {
        let now = Date()
        return entries.filter { $0.expiresAt > now }
    }

    func add(source: String, text: String, kind: SubtitleKind, now: Date = Date()) {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        entries.removeAll { entry in
            entry.expiresAt <= now || entry.source == source
        }
        let entry = SubtitleEntry(
            id: UUID(),
            source: source,
            text: cleaned,
            kind: kind,
            createdAt: now,
            expiresAt: now.addingTimeInterval(lifetime)
        )
        entries.append(entry)
        if entries.count > 2 {
            entries = Array(entries.suffix(2))
        }
    }

    func prune(now: Date = Date()) {
        let filtered = entries.filter { $0.expiresAt > now }
        if filtered.count != entries.count {
            entries = filtered
        }
    }

    func removeAll() {
        if !entries.isEmpty { entries.removeAll() }
    }
}
