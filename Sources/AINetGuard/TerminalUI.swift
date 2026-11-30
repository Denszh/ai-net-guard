import Darwin
import Foundation

struct TerminalStyle {
    let colorEnabled: Bool
    let isTTY: Bool
    let columns: Int
    let rows: Int

    static func auto(arguments: [String] = CommandLine.arguments) -> TerminalStyle {
        let env = ProcessInfo.processInfo.environment
        let tty = isatty(STDOUT_FILENO) != 0
        let term = (env["TERM"] ?? "").lowercased()
        let noColorEnv = env["NO_COLOR"] != nil
        let forceColorEnv = (env["FORCE_COLOR"] ?? "").isEmpty == false && env["FORCE_COLOR"] != "0"

        var useColor = tty && !noColorEnv && term != "dumb"
        if forceColorEnv && !noColorEnv {
            useColor = true
        }
        if arguments.contains("--no-color") {
            useColor = false
        } else if arguments.contains("--color") {
            useColor = true
        }

        let size = terminalSize()
        return TerminalStyle(
            colorEnabled: useColor,
            isTTY: tty,
            columns: size.columns,
            rows: size.rows
        )
    }

    static func plain(columns: Int = 88, rows: Int = 28) -> TerminalStyle {
        TerminalStyle(colorEnabled: false, isTTY: false, columns: columns, rows: rows)
    }

    static func terminalSize() -> (columns: Int, rows: Int) {
        var ws = winsize()
        if ioctl(STDOUT_FILENO, TIOCGWINSZ, &ws) == 0, ws.ws_col > 0, ws.ws_row > 0 {
            return (Int(ws.ws_col), Int(ws.ws_row))
        }
        if let colsStr = ProcessInfo.processInfo.environment["COLUMNS"], let c = Int(colsStr), c > 0 {
            let r = ProcessInfo.processInfo.environment["LINES"].flatMap(Int.init) ?? 28
            return (c, max(16, r))
        }
        return (96, 28)
    }

    var cardWidth: Int {
        min(104, max(76, columns - 2))
    }

    // MARK: - Semantic ANSI TrueColor Helpers

    private func wrap(_ code: String, _ text: String) -> String {
        guard colorEnabled, !text.isEmpty else { return text }
        return "\u{1B}[\(code)m\(text)\u{1B}[0m"
    }

    func bold(_ text: String) -> String { wrap("1", text) }
    func dim(_ text: String) -> String { wrap("2", text) }
    func inverse(_ text: String) -> String { wrap("7", text) }

    func brand(_ text: String) -> String { wrap("38;2;56;189;248", text) }   // #38BDF8 sky-400
    func orange(_ text: String) -> String { wrap("38;2;249;115;22", text) } // #F97316 orange-500
    func green(_ text: String) -> String { wrap("38;2;52;211;153", text) }  // #34D399 emerald-400
    func amber(_ text: String) -> String { wrap("38;2;251;191;36", text) }  // #FBBF24 amber-400
    func red(_ text: String) -> String { wrap("38;2;248;113;113", text) }   // #F87171 red-400
    func muted(_ text: String) -> String { wrap("38;2;148;163;184", text) } // #94A3B8 slate-400
    func white(_ text: String) -> String { wrap("38;2;241;245;249", text) } // #F1F5F9 slate-100

    func boldBrand(_ text: String) -> String { wrap("1;38;2;56;189;248", text) }
    func boldOrange(_ text: String) -> String { wrap("1;38;2;249;115;22", text) }
    func boldGreen(_ text: String) -> String { wrap("1;38;2;52;211;153", text) }
    func boldAmber(_ text: String) -> String { wrap("1;38;2;251;191;36", text) }
    func boldRed(_ text: String) -> String { wrap("1;38;2;248;113;113", text) }

    func statusBadge(for status: OverallStatus) -> String {
        switch status {
        case .safe: return boldGreen("● \(status.title)")
        case .warning: return boldAmber("▲ \(status.title)")
        case .leak: return boldRed("✖ \(status.title)")
        }
    }

    func routeBadge(_ kind: RouteKind?) -> String {
        guard let kind else { return muted("─ 未运行") }
        switch kind {
        case .proxyLock: return green("● \(kind.shortLabel)")
        case .shadowrocketTUN: return brand("● \(kind.shortLabel)")
        case .aTrust: return muted("◆ \(kind.shortLabel)")
        case .tailscale: return brand("◆ \(kind.shortLabel)")
        case .localIPC: return muted("○ \(kind.shortLabel)")
        case .directLeak: return boldRed("✖ \(kind.shortLabel)")
        case .unknown: return amber("? \(kind.shortLabel)")
        }
    }
}

enum TerminalUI {
    struct TableColumn {
        let header: String
        let rightAligned: Bool
        let minWidth: Int

        init(_ header: String, rightAligned: Bool = false, minWidth: Int = 0) {
            self.header = header
            self.rightAligned = rightAligned
            self.minWidth = minWidth
        }
    }

    enum BorderTone {
        case muted
        case brand
        case green
        case amber
        case red
    }

    // MARK: - ANSI Stripping & CJK Display-Width Calculation

    static func stripANSI(_ string: String) -> String {
        var result = String()
        result.reserveCapacity(string.count)
        var i = string.startIndex
        while i < string.endIndex {
            let ch = string[i]
            if ch == "\u{1B}" {
                let next = string.index(after: i)
                if next < string.endIndex && string[next] == "[" {
                    var j = string.index(after: next)
                    while j < string.endIndex {
                        let c = string[j]
                        if (c >= "@" && c <= "~") {
                            i = string.index(after: j)
                            break
                        }
                        j = string.index(after: j)
                    }
                    if j == string.endIndex {
                        break
                    }
                    continue
                }
            }
            result.append(ch)
            i = string.index(after: i)
        }
        return result
    }

    static func displayWidth(_ string: String) -> Int {
        let plain = stripANSI(string)
        var total = 0
        for ch in plain {
            total += graphemeWidth(ch)
        }
        return total
    }

    static func graphemeWidth(_ ch: Character) -> Int {
        let scalars = ch.unicodeScalars
        guard let first = scalars.first else { return 0 }
        // Variation selector-16 upgrades certain symbols to emoji presentation
        let hasEmojiVS16 = scalars.contains { $0.value == 0xFE0F }
        if hasEmojiVS16 && first.value >= 0x2600 {
            return 2
        }
        var maxW = 0
        for s in scalars {
            let w = scalarWidth(s)
            if w > maxW { maxW = w }
        }
        return maxW
    }

    private static func scalarWidth(_ scalar: UnicodeScalar) -> Int {
        let v = scalar.value
        // Control chars, zero-width & combining marks, variation selectors
        if v < 0x20 || (v >= 0x7F && v < 0xA0) { return 0 }
        if v == 0x200B || v == 0x200C || v == 0x200D || v == 0xFEFF { return 0 }
        if (0x0300...0x036F).contains(v)
            || (0x1AB0...0x1AFF).contains(v)
            || (0x1DC0...0x1DFF).contains(v)
            || (0x20D0...0x20FF).contains(v)
            || (0xFE00...0xFE0F).contains(v)
            || (0xFE20...0xFE2F).contains(v)
            || (0xE0100...0xE01EF).contains(v) {
            return 0
        }

        // Box drawing, block elements, crisp 1-cell geometric/UI symbols
        if (0x2500...0x259F).contains(v) || (0x25A0...0x25FF).contains(v) {
            return 1
        }
        if v == 0x2713 || v == 0x2714 || v == 0x2716 || v == 0x2717 || v == 0x2718 || v == 0x25B8 || v == 0x2026 || v == 0x00B7 {
            return 1
        }

        // East Asian Wide / Fullwidth CJK + Hangul + Kana + Emoji
        if (0x1100...0x115F).contains(v)
            || v == 0x2329 || v == 0x232A
            || (0x2E80...0x303E).contains(v)
            || (0x3041...0x33FF).contains(v)
            || (0x3400...0x4DBF).contains(v)
            || (0x4E00...0xA4CF).contains(v)
            || (0xA960...0xA97F).contains(v)
            || (0xAC00...0xD7A3).contains(v)
            || (0xF900...0xFAFF).contains(v)
            || (0xFE10...0xFE19).contains(v)
            || (0xFE30...0xFE6F).contains(v)
            || (0xFF00...0xFF60).contains(v)
            || (0xFFE0...0xFFE6).contains(v)
            || (0x1F300...0x1FAFF).contains(v)
            || (0x20000...0x2FFFD).contains(v)
            || (0x30000...0x3FFFD).contains(v) {
            return 2
        }
        return 1
    }

    static func padRight(_ string: String, width: Int) -> String {
        let cur = displayWidth(string)
        if cur >= width { return string }
        return string + String(repeating: " ", count: width - cur)
    }

    static func padLeft(_ string: String, width: Int) -> String {
        let cur = displayWidth(string)
        if cur >= width { return string }
        return String(repeating: " ", count: width - cur) + string
    }

    /// Truncate ANSI-formatted string safely so visible width <= maxWidth.
    static func truncate(_ string: String, maxWidth: Int, style: TerminalStyle? = nil) -> String {
        guard maxWidth > 0 else { return "" }
        if displayWidth(string) <= maxWidth { return string }
        let targetWidth = maxWidth >= 2 ? maxWidth - 1 : maxWidth

        var out = String()
        var curWidth = 0
        var i = string.startIndex
        var hadANSI = false

        while i < string.endIndex {
            let ch = string[i]
            if ch == "\u{1B}" {
                let next = string.index(after: i)
                if next < string.endIndex && string[next] == "[" {
                    var j = string.index(after: next)
                    while j < string.endIndex {
                        let c = string[j]
                        if c >= "@" && c <= "~" {
                            let seqEnd = string.index(after: j)
                            out.append(contentsOf: string[i..<seqEnd])
                            hadANSI = true
                            i = seqEnd
                            break
                        }
                        j = string.index(after: j)
                    }
                    if j == string.endIndex { break }
                    continue
                }
            }
            let w = graphemeWidth(ch)
            if curWidth + w > targetWidth {
                break
            }
            out.append(ch)
            curWidth += w
            i = string.index(after: i)
        }
        if maxWidth >= 2 {
            out.append("…")
        }
        if hadANSI && (style?.colorEnabled ?? true) {
            out.append("\u{1B}[0m")
        }
        return out
    }

    static func fitLine(_ string: String, width: Int, style: TerminalStyle? = nil) -> String {
        let clipped = truncate(string, maxWidth: width, style: style)
        return padRight(clipped, width: width)
    }

    // MARK: - Grade & Progress Bar

    static func gradeFor(score: Int) -> (letter: String, label: String) {
        switch score {
        case 90...100: return ("A", "优秀防漏")
        case 75..<90: return ("B", "基本安全")
        case 60..<75: return ("C", "存在隐患")
        case 40..<60: return ("D", "高危暴露")
        default: return ("F", "严重直连风险")
        }
    }

    static func renderProgressBar(score: Int, maxScore: Int = 100, width: Int = 20, style: TerminalStyle) -> String {
        let clamped = max(0, min(maxScore, score))
        let ratio = maxScore > 0 ? Double(clamped) / Double(maxScore) : 0
        let filled = Int((ratio * Double(width)).rounded())
        let empty = max(0, width - filled)

        let filledStr = String(repeating: "█", count: filled)
        let emptyStr = String(repeating: "░", count: empty)

        let coloredFill: String
        if clamped >= 90 {
            coloredFill = style.green(filledStr)
        } else if clamped >= 70 {
            coloredFill = style.brand(filledStr)
        } else if clamped >= 50 {
            coloredFill = style.amber(filledStr)
        } else {
            coloredFill = style.red(filledStr)
        }
        return coloredFill + style.dim(emptyStr)
    }

    // MARK: - Box-Drawing Card & Table

    private static func borderColorize(_ s: String, tone: BorderTone, style: TerminalStyle) -> String {
        switch tone {
        case .muted: return style.muted(s)
        case .brand: return style.brand(s)
        case .green: return style.green(s)
        case .amber: return style.amber(s)
        case .red: return style.red(s)
        }
    }

    static func renderCard(
        title: String,
        rightBadge: String? = nil,
        lines: [String],
        width: Int,
        tone: BorderTone = .muted,
        style: TerminalStyle,
        indent: String = "  "
    ) -> String {
        let outerWidth = max(44, width)
        let innerWidth = outerWidth - 4 // "│ " + content + " │"

        let topBorder: String
        if let rightBadge, !rightBadge.isEmpty {
            let leftPart = "╭─ \(title) "
            let rightPart = " \(rightBadge) ─╮"
            let used = displayWidth(leftPart) + displayWidth(rightPart)
            let dashes = max(1, outerWidth - used)
            topBorder = borderColorize("╭─ ", tone: tone, style: style)
                + style.bold(title)
                + borderColorize(" " + String(repeating: "─", count: dashes) + " ", tone: tone, style: style)
                + rightBadge
                + borderColorize(" ─╮", tone: tone, style: style)
        } else {
            let titleWidth = displayWidth(title)
            let dashes = max(1, outerWidth - 4 - titleWidth)
            topBorder = borderColorize("╭─ ", tone: tone, style: style)
                + style.bold(title)
                + borderColorize(" " + String(repeating: "─", count: dashes) + "╮", tone: tone, style: style)
        }

        let bottomBorder = borderColorize("╰" + String(repeating: "─", count: outerWidth - 2) + "╯", tone: tone, style: style)
        let leftBar = borderColorize("│ ", tone: tone, style: style)
        let rightBar = borderColorize(" │", tone: tone, style: style)

        var out: [String] = [indent + topBorder]
        for line in lines {
            let fitted = fitLine(line, width: innerWidth, style: style)
            out.append(indent + leftBar + fitted + rightBar)
        }
        out.append(indent + bottomBorder)
        return out.joined(separator: "\n")
    }

    static func renderTable(
        columns: [TableColumn],
        rows: [[String]],
        style: TerminalStyle,
        indent: String = "  "
    ) -> String {
        guard !columns.isEmpty else { return "" }
        var widths = columns.map { max($0.minWidth, displayWidth($0.header)) }
        for row in rows {
            for idx in 0..<min(columns.count, row.count) {
                widths[idx] = max(widths[idx], displayWidth(row[idx]))
            }
        }

        let hSep = { (left: String, mid: String, right: String) -> String in
            let segs = widths.map { String(repeating: "─", count: $0 + 2) }
            return indent + style.muted(left + segs.joined(separator: mid) + right)
        }

        let formatRow = { (cells: [String], isHeader: Bool) -> String in
            var renderedCells: [String] = []
            for idx in 0..<columns.count {
                let raw = idx < cells.count ? cells[idx] : ""
                let w = widths[idx]
                let padded = columns[idx].rightAligned ? padLeft(raw, width: w) : padRight(raw, width: w)
                renderedCells.append(" " + (isHeader ? style.bold(padded) : padded) + " ")
            }
            let pipe = style.muted("│")
            return indent + pipe + renderedCells.joined(separator: pipe) + pipe
        }

        var lines: [String] = [
            hSep("┌", "┬", "┐"),
            formatRow(columns.map(\.header), true),
            hSep("├", "┼", "┤")
        ]
        for row in rows {
            lines.append(formatRow(row, false))
        }
        lines.append(hSep("└", "┴", "┘"))
        return lines.joined(separator: "\n")
    }

    static func wrapLines(_ text: String, maxWidth: Int) -> [String] {
        guard maxWidth > 8 else { return [text] }
        var result: [String] = []
        var current = ""
        var currentW = 0
        for ch in text {
            if ch == "\n" {
                result.append(current)
                current = ""
                currentW = 0
                continue
            }
            let w = graphemeWidth(ch)
            if currentW + w > maxWidth && !current.isEmpty {
                result.append(current)
                current = String(ch)
                currentW = w
            } else {
                current.append(ch)
                currentW += w
            }
        }
        if !current.isEmpty || result.isEmpty {
            result.append(current)
        }
        return result
    }
}
