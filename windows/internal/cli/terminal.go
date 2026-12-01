package cli

import (
	"fmt"
	"os"
	"strings"
	"unicode/utf8"
)

type Tone string

const (
	ToneBrand Tone = "brand"
	ToneGreen Tone = "green"
	ToneAmber Tone = "amber"
	ToneRed   Tone = "red"
)

type TerminalStyle struct {
	UseColor  bool
	CardWidth int
}

func AutoStyle(args []string) TerminalStyle {
	noColor := os.Getenv("NO_COLOR") != ""
	forceColor := false
	for _, a := range args {
		if a == "--no-color" {
			noColor = true
		} else if a == "--color" {
			forceColor = true
		}
	}
	isTTY := isTerminal(os.Stdout)
	return TerminalStyle{
		UseColor:  forceColor || (!noColor && isTTY),
		CardWidth: 82,
	}
}

func PlainStyle() TerminalStyle {
	return TerminalStyle{UseColor: false, CardWidth: 82}
}

func isTerminal(f *os.File) bool {
	if f == nil {
		return false
	}
	fi, err := f.Stat()
	if err != nil {
		return false
	}
	return (fi.Mode() & os.ModeCharDevice) != 0
}

func IsStdinTTY() bool {
	return isTerminal(os.Stdin)
}

func (s TerminalStyle) wrap(code, text string) string {
	if !s.UseColor {
		return text
	}
	return "\x1b[" + code + "m" + text + "\x1b[0m"
}

func (s TerminalStyle) Bold(t string) string      { return s.wrap("1", t) }
func (s TerminalStyle) Dim(t string) string       { return s.wrap("2", t) }
func (s TerminalStyle) Muted(t string) string     { return s.wrap("90", t) }
func (s TerminalStyle) Brand(t string) string     { return s.wrap("36", t) }
func (s TerminalStyle) BoldBrand(t string) string { return s.wrap("1;36", t) }
func (s TerminalStyle) Green(t string) string     { return s.wrap("32", t) }
func (s TerminalStyle) BoldGreen(t string) string { return s.wrap("1;32", t) }
func (s TerminalStyle) Amber(t string) string     { return s.wrap("33", t) }
func (s TerminalStyle) BoldAmber(t string) string { return s.wrap("1;33", t) }
func (s TerminalStyle) Red(t string) string       { return s.wrap("31", t) }
func (s TerminalStyle) BoldRed(t string) string   { return s.wrap("1;31", t) }

func StripANSI(s string) string {
	var b strings.Builder
	b.Grow(len(s))
	inEsc := false
	for i := 0; i < len(s); i++ {
		if s[i] == 0x1b && i+1 < len(s) && s[i+1] == '[' {
			inEsc = true
			i++
			continue
		}
		if inEsc {
			if (s[i] >= 'A' && s[i] <= 'Z') || (s[i] >= 'a' && s[i] <= 'z') {
				inEsc = false
			}
			continue
		}
		b.WriteByte(s[i])
	}
	return b.String()
}

func DisplayWidth(s string) int {
	plain := StripANSI(s)
	w := 0
	for _, r := range plain {
		if r == '\t' {
			w += 2
		} else if isWideRune(r) {
			w += 2
		} else if r >= 0x20 {
			w++
		}
	}
	return w
}

func isWideRune(r rune) bool {
	return (r >= 0x1100 && r <= 0x115F) ||
		(r >= 0x2E80 && r <= 0x9FFF) ||
		(r >= 0xAC00 && r <= 0xD7AF) ||
		(r >= 0xF900 && r <= 0xFAFF) ||
		(r >= 0xFE10 && r <= 0xFE6F) ||
		(r >= 0xFF00 && r <= 0xFF60) ||
		(r >= 0xFFE0 && r <= 0xFFE6) ||
		(r >= 0x1F300 && r <= 0x1FAFF)
}

func PadRight(s string, width int) string {
	dw := DisplayWidth(s)
	if dw >= width {
		return s
	}
	return s + strings.Repeat(" ", width-dw)
}

func TruncateDisplay(s string, maxWidth int) string {
	if maxWidth <= 1 || DisplayWidth(s) <= maxWidth {
		return s
	}
	plain := StripANSI(s)
	var b strings.Builder
	w := 0
	for _, r := range plain {
		rw := 1
		if isWideRune(r) {
			rw = 2
		}
		if w+rw > maxWidth-1 {
			b.WriteRune('…')
			break
		}
		b.WriteRune(r)
		w += rw
	}
	return b.String()
}

func GradeFor(score int) (letter, label string) {
	switch {
	case score >= 95:
		return "A+", "固若金汤"
	case score >= 85:
		return "A", "安全受控"
	case score >= 70:
		return "B", "基本安全"
	case score >= 50:
		return "C", "存在风险"
	default:
		return "F", "高危暴露"
	}
}

func RenderCard(title, rightBadge string, lines []string, width int, tone Tone, style TerminalStyle) string {
	if width < 48 {
		width = 48
	}
	inner := width - 4

	borderColor := func(t string) string {
		switch tone {
		case ToneGreen:
			return style.Green(t)
		case ToneAmber:
			return style.Amber(t)
		case ToneRed:
			return style.Red(t)
		default:
			return style.Brand(t)
		}
	}

	top := borderColor("╭" + strings.Repeat("─", width-2) + "╮")
	bot := borderColor("╰" + strings.Repeat("─", width-2) + "╯")
	sep := borderColor("├" + strings.Repeat("─", width-2) + "┤")
	v := borderColor("│")

	titlePlainW := DisplayWidth(title)
	badgePlainW := DisplayWidth(rightBadge)
	gap := inner - titlePlainW - badgePlainW
	if gap < 1 {
		gap = 1
	}
	headerLine := fmt.Sprintf("%s %s%s%s %s", v, style.Bold(title), strings.Repeat(" ", gap), rightBadge, v)

	out := []string{top, headerLine, sep}
	for _, ln := range lines {
		if utf8.RuneCountInString(StripANSI(ln)) == 0 {
			out = append(out, fmt.Sprintf("%s %s %s", v, strings.Repeat(" ", inner), v))
			continue
		}
		out = append(out, fmt.Sprintf("%s %s %s", v, PadRight(ln, inner), v))
	}
	out = append(out, bot)
	return strings.Join(out, "\n")
}

type TableColumn struct {
	Title string
}

func RenderTable(cols []TableColumn, rows [][]string, style TerminalStyle) string {
	widths := make([]int, len(cols))
	for i, c := range cols {
		widths[i] = DisplayWidth(c.Title)
	}
	for _, r := range rows {
		for i := 0; i < len(cols) && i < len(r); i++ {
			if w := DisplayWidth(r[i]); w > widths[i] {
				widths[i] = w
			}
		}
	}

	var lines []string
	var hdr []string
	var div []string
	for i, c := range cols {
		hdr = append(hdr, style.Bold(PadRight(c.Title, widths[i])))
		div = append(div, style.Muted(strings.Repeat("─", widths[i])))
	}
	lines = append(lines, "  "+strings.Join(hdr, "  "))
	lines = append(lines, "  "+strings.Join(div, "  "))
	for _, r := range rows {
		var cells []string
		for i := range cols {
			val := ""
			if i < len(r) {
				val = r[i]
			}
			cells = append(cells, PadRight(val, widths[i]))
		}
		lines = append(lines, "  "+strings.Join(cells, "  "))
	}
	return strings.Join(lines, "\n")
}
