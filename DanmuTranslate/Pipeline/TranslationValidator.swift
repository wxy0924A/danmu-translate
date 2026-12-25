import Foundation

enum TranslationValidationError: Error, LocalizedError, Sendable {
    case empty
    case notJSONObject
    case missingTranslation
    case markdownFence
    case explanationPrefix
    case notChinese
    case missingProtectedTokens([String])
    case tooLong

    var errorDescription: String? {
        switch self {
        case .empty:
            return "译文为空"
        case .notJSONObject:
            return "输出不是纯 JSON 对象"
        case .missingTranslation:
            return "JSON 缺少 translation 字段"
        case .markdownFence:
            return "输出包含 Markdown 代码块"
        case .explanationPrefix:
            return "输出包含译文以外的解释"
        case .notChinese:
            return "译文不是简体中文"
        case .missingProtectedTokens(let tokens):
            return "译文未保留：\(tokens.joined(separator: "、"))"
        case .tooLong:
            return "译文异常过长"
        }
    }
}

/// Strict post-stream validation. The model's raw output only reaches this file
/// after the SSE stream ends, and only a validated `translation` reaches UI.
enum TranslationValidator {
    private struct Payload: Decodable {
        let translation: String
    }

    static func validate(raw: String, source: String) throws -> String {
        let cleaned = raw.replacingOccurrences(of: "\u{FEFF}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { throw TranslationValidationError.empty }
        guard !cleaned.contains("```") else { throw TranslationValidationError.markdownFence }
        guard cleaned.first == "{", cleaned.last == "}" else {
            throw TranslationValidationError.notJSONObject
        }
        guard let data = cleaned.data(using: .utf8),
              let payload = try? JSONDecoder().decode(Payload.self, from: data)
        else {
            // Valid JSON of the wrong shape (e.g. {"translation": 123}) also lands here.
            throw TranslationValidationError.notJSONObject
        }

        let translation = payload.translation.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !translation.isEmpty else { throw TranslationValidationError.missingTranslation }
        guard !translation.contains("```") else { throw TranslationValidationError.markdownFence }

        let forbiddenPrefixes = ["Translation:", "Translation：", "翻译：", "翻译:", "译文：", "译文:", "Here is", "Sure,"]
        if forbiddenPrefixes.contains(where: { translation.hasPrefix($0) }) {
            throw TranslationValidationError.explanationPrefix
        }

        let sourceHasLetters = source.unicodeScalars.contains { CharacterSet.letters.contains($0) }
        if sourceHasLetters && !containsHan(translation) {
            throw TranslationValidationError.notChinese
        }

        let tokens = protectedTokens(in: source)
        let missing = tokens.filter { !translation.contains($0) }
        guard missing.isEmpty else {
            throw TranslationValidationError.missingProtectedTokens(missing)
        }

        let limit = max(60, min(240, source.count * 4 + 24))
        guard translation.count <= limit else { throw TranslationValidationError.tooLong }
        return translation
    }

    private static func containsHan(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF:
                return true
            default:
                return false
            }
        }
    }

    /// URLs, @mentions, #hashtags and numerals have to survive translation.
    private static func protectedTokens(in text: String) -> [String] {
        let patterns = [
            #"https?://[^\s，。！？、；：）】》」』]+"#,
            #"www\.[^\s，。！？、；：）】》」』]+"#,
            #"[@#][A-Za-z0-9_\p{Han}]+"#,
            #"\d+(?:[.,:]\d+)*%?"#
        ]
        var seen = Set<String>()
        var result: [String] = []
        let fullRange = NSRange(text.startIndex..., in: text)
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            for match in regex.matches(in: text, range: fullRange) {
                guard let range = Range(match.range, in: text) else { continue }
                var token = String(text[range])
                while let last = token.last, ".,;:!?)]}\"'".contains(last) {
                    token.removeLast()
                }
                guard !token.isEmpty, !seen.contains(token) else { continue }
                seen.insert(token)
                result.append(token)
            }
        }
        return result
    }
}
