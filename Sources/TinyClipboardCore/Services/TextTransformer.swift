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

    private static let trackingQueryParams: Set<String> = [
        "fbclid", "gclid", "dclid", "msclkid", "yclid", "mc_cid", "mc_eid",
        "igshid", "spm", "vd_source", "share_source", "share_medium", "share_plat",
        "share_session_id", "share_from", "from_spmid", "spm_id_from", "buvid",
        "is_story_h5", "mid", "p", "refer", "ref", "ref_src", "ref_url",
        "si", "feature", "s", "t", "_hsenc", "_hsmi", "trk", "scid"
    ]

    /// Strips common tracking query parameters (utm_*, fbclid, spm, vd_source, etc.).
    /// Returns nil if the URL has no tracking parameters to remove.
    public static func cleanTrackingURL(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: trimmed),
              let queryItems = components.queryItems,
              !queryItems.isEmpty else {
            return nil
        }

        let filtered = queryItems.filter { item in
            let lower = item.name.lowercased()
            if lower.hasPrefix("utm_") { return false }
            return !trackingQueryParams.contains(lower)
        }

        guard filtered.count < queryItems.count else { return nil }
        components.queryItems = filtered.isEmpty ? nil : filtered
        return components.url?.absoluteString
    }
}
