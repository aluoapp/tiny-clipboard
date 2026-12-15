import Foundation

public enum TextTransformKind: String, CaseIterable, Identifiable, Sendable {
    case uppercase
    case lowercase
    case trimSingleLine
    case prettyJSON

    public var id: String { rawValue }

    public var symbolName: String {
        switch self {
        case .uppercase: return "textformat.size.larger"
        case .lowercase: return "textformat.size.smaller"
        case .trimSingleLine: return "text.alignleft"
        case .prettyJSON: return "curlybraces"
        }
    }

    public func title(in language: ResolvedLanguage) -> String {
        L10n.string("transform.\(rawValue)", language: language)
    }
}

public enum TextTransformer {
    public static func isValidJSON(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (trimmed.hasPrefix("{") && trimmed.hasSuffix("}")) ||
              (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")),
              let data = trimmed.data(using: .utf8) else {
            return false
        }
        return (try? JSONSerialization.jsonObject(with: data)) != nil
    }

    public static func transform(_ text: String, kind: TextTransformKind) -> String? {
        switch kind {
        case .uppercase:
            return text.uppercased()
        case .lowercase:
            return text.lowercased()
        case .trimSingleLine:
            let parts = text
                .components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }
            return parts.joined(separator: " ")
        case .prettyJSON:
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let data = trimmed.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data),
                  let pretty = try? JSONSerialization.data(
                    withJSONObject: obj,
                    options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                  ),
                  let result = String(data: pretty, encoding: .utf8) else {
                return nil
            }
            return result
        }
    }
}
