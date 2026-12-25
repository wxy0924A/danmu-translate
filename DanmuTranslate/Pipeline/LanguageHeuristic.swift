import Foundation
import NaturalLanguage

enum LanguageHeuristic {
    /// True only for text that is confidently Simplified Chinese. Traditional
    /// Chinese, Japanese and Korean still go through translation so the target
    /// is consistently Simplified Chinese.
    static func isMostlyChinese(_ text: String) -> Bool {
        var han = 0
        var kana = 0
        var hangul = 0
        var latin = 0
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF:
                han += 1
            case 0x3040...0x30FF:
                kana += 1
            case 0xAC00...0xD7AF, 0x1100...0x11FF, 0x3130...0x318F:
                hangul += 1
            case 0x0041...0x005A, 0x0061...0x007A:
                latin += 1
            default:
                break
            }
        }
        let total = han + kana + hangul + latin
        guard total > 0, kana == 0, hangul == 0 else { return false }
        guard Double(han) / Double(total) >= 0.5 else { return false }

        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        return recognizer.dominantLanguage == .simplifiedChinese
    }
}
