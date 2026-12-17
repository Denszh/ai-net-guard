import Foundation

/// AI NetGuard 界面语言（中文 / English）。
/// 默认跟随系统语言：系统首选语言为英文时显示英文界面，否则保持中文。
/// 可在设置里用 `UserDefaults` 键 `uiLanguage` 写 `en` / `zh-Hans` 覆盖（空字符串或缺失表示跟随系统）。
enum L10n {
    static let overrideKey = "uiLanguage"

    /// 解析首选语言列表是否为英文界面。
    static func isEnglish(preferredLanguages: [String]) -> Bool {
        guard let first = preferredLanguages.first else { return false }
        return first.lowercased().hasPrefix("en")
    }

    static var languageOverride: String {
        (UserDefaults.standard.string(forKey: overrideKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 把用户设置归一化为 `en` / `zh-Hans` / 空字符串（跟随系统）。
    static func normalizedOverride(_ raw: String) -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value == "en" { return "en" }
        if value == "zh" || value == "zh-hans" || value == "zh-cn" { return "zh-Hans" }
        return ""
    }

    /// 计算最终界面语言；`override` 为空时跟随系统首选语言。
    static func effectiveLanguage(override: String?, preferredLanguages: [String]) -> String {
        let normalized = normalizedOverride(override ?? languageOverride)
        if normalized == "en" { return "en" }
        if normalized == "zh-Hans" { return "zh-Hans" }
        return isEnglish(preferredLanguages: preferredLanguages) ? "en" : "zh-Hans"
    }

    static var currentLanguage: String {
        effectiveLanguage(override: languageOverride, preferredLanguages: Locale.preferredLanguages)
    }

    static var isEnglish: Bool {
        currentLanguage == "en"
    }

    /// 把界面里的中文字符串翻译成当前界面语言；非英文界面或找不到译文时原样返回。
    static func t(_ zh: String) -> String {
        guard isEnglish else { return zh }
        return translate(zh)
    }

    /// 纯函数版本，便于自测：从中文源串查英文译文（精确匹配优先，再按含占位符的模板匹配）。
    static func translate(_ zh: String, table: [String: String] = enTable) -> String {
        if let exact = table[zh] { return exact }
        for template in templates {
            if !template.prefix.isEmpty && !zh.hasPrefix(template.prefix) { continue }
            let ns = zh as NSString
            let range = NSRange(location: 0, length: ns.length)
            guard let match = template.regex.firstMatch(in: zh, options: [], range: range) else { continue }
            var result = template.english
            for i in stride(from: match.numberOfRanges - 1, through: 1, by: -1) {
                let captured = ns.substring(with: match.range(at: i))
                result = result.replacingOccurrences(of: "{\(i - 1)}", with: captured)
            }
            return result
        }
        return zh
    }

    private struct Template {
        let prefix: String
        let regex: NSRegularExpression
        let english: String
    }

    private static let templates: [Template] = {
        var result: [Template] = []
        for (zh, eng) in enTable where zh.contains("{") {
            let pattern = patternFor(zh)
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { continue }
            let prefix = zh.components(separatedBy: "{").first ?? ""
            result.append(Template(prefix: prefix, regex: regex, english: eng))
        }
        // 前缀更长的优先，减少误匹配
        result.sort { $0.prefix.count > $1.prefix.count }
        return result
    }()

    private static func patternFor(_ template: String) -> String {
        var pattern = "^"
        var index = template.startIndex
        while index < template.endIndex {
            if template[index] == "{",
               let close = template[index...].firstIndex(of: "}"),
               let number = Int(template[template.index(after: index)..<close]) {
                pattern += "(.*?)"
                _ = number
                index = template.index(after: close)
                continue
            }
            let ch = template[index]
            pattern += NSRegularExpression.escapedPattern(for: String(ch))
            index = template.index(after: index)
        }
        pattern += "$"
        return pattern
    }
}
