package config

import (
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/Denszh/ai-net-guard/windows/internal/models"
)

func writeSessionFile(t *testing.T, path, text string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(text), 0o644); err != nil {
		t.Fatal(err)
	}
}

func appendSessionFile(t *testing.T, path, text string) {
	t.Helper()
	f, err := os.OpenFile(path, os.O_APPEND|os.O_WRONLY, 0o644)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	if _, err := f.WriteString(text); err != nil {
		t.Fatal(err)
	}
}

func claudeSessionLine(stamp string, input, output, cacheRead, cacheWrite int) string {
	return `{"timestamp":"` + stamp + `","type":"assistant","message":{"model":"claude-sonnet-4-5","usage":{"input_tokens":` +
		itoa(input) + `,"output_tokens":` + itoa(output) +
		`,"cache_read_input_tokens":` + itoa(cacheRead) +
		`,"cache_creation_input_tokens":` + itoa(cacheWrite) + `}}}` + "\n"
}

func codexSessionLine(stamp string, input, output, cached int) string {
	return `{"timestamp":"` + stamp + `","type":"token_count","payload":{"info":{"last_token_usage":{"input_tokens":` +
		itoa(input) + `,"output_tokens":` + itoa(output) +
		`,"cached_input_tokens":` + itoa(cached) + `}}}}` + "\n"
}

func itoa(n int) string {
	if n == 0 {
		return "0"
	}
	neg := n < 0
	if neg {
		n = -n
	}
	var buf [24]byte
	i := len(buf)
	for n > 0 {
		i--
		buf[i] = byte('0' + n%10)
		n /= 10
	}
	if neg {
		i--
		buf[i] = '-'
	}
	return string(buf[i:])
}

func scanForTest(t *testing.T, root string, now time.Time, forceFull, useCache bool) (models.AISessionSummary, SessionScanDebug) {
	t.Helper()
	summary := sessionIndex.scan([]string{root}, now, forceFull, useCache, false)
	return summary, LastSessionScanDebug()
}

func TestScanAISessionsIncremental(t *testing.T) {
	now := time.Date(2026, 12, 10, 12, 0, 0, 0, time.UTC)
	todayStamp := now.Format(time.RFC3339Nano)
	earlierStamp := now.Add(-48 * time.Hour).Format(time.RFC3339Nano)

	root := t.TempDir()
	proj := filepath.Join(root, "projects", "p1")
	fileA := filepath.Join(proj, "a.jsonl")
	c1 := claudeSessionLine(todayStamp, 10, 5, 2, 1)
	x1 := codexSessionLine(earlierStamp, 7, 3, 1)
	writeSessionFile(t, fileA, c1+x1)

	sessionIndex.reset()
	cold, coldDebug := scanForTest(t, root, now, true, false)
	if cold.TodayTurns != 1 || cold.WeekTurns != 2 ||
		cold.TodayTotalTokens() != 18 || cold.WeekTotalTokens != 29 ||
		cold.TodaySessions != 1 || cold.WeekSessions != 1 ||
		cold.LastActiveModel != "claude-sonnet-4-5" {
		t.Fatalf("cold summary = %+v", cold)
	}
	if coldDebug.ParsedLines != 2 {
		t.Fatalf("cold debug = %+v", coldDebug)
	}

	warm, warmDebug := scanForTest(t, root, now, false, true)
	if warm != cold {
		t.Fatalf("unchanged summary drifted: cold=%+v warm=%+v", cold, warm)
	}
	if warmDebug.Skipped != 1 || warmDebug.BytesRead != 0 || warmDebug.ParsedLines != 0 {
		t.Fatalf("unchanged scan did I/O: %+v", warmDebug)
	}

	c2 := claudeSessionLine(todayStamp, 1, 1, 0, 0)
	appendSessionFile(t, fileA, c2)
	incremental, incDebug := scanForTest(t, root, now, false, true)
	if incremental.TodayTurns != 2 || incremental.WeekTurns != 3 || incremental.TodayTotalTokens() != 20 {
		t.Fatalf("incremental summary = %+v", incremental)
	}
	if incDebug.BytesRead != int64(len(c2)) || incDebug.ParsedLines != 1 {
		t.Fatalf("incremental read = %+v (want %d bytes)", incDebug, len(c2))
	}

	sessionIndex.reset()
	full, _ := scanForTest(t, root, now, true, false)
	if full != incremental {
		t.Fatalf("incremental != full: inc=%+v full=%+v", incremental, full)
	}
}

func TestScanAISessionsPartialLine(t *testing.T) {
	now := time.Date(2026, 12, 10, 12, 0, 0, 0, time.UTC)
	stamp := now.Format(time.RFC3339Nano)

	root := t.TempDir()
	file := filepath.Join(root, "projects", "p1", "b.jsonl")
	line := claudeSessionLine(stamp, 4, 2, 0, 0)
	half := len(line) / 2
	writeSessionFile(t, file, line[:half])

	sessionIndex.reset()
	partial, _ := scanForTest(t, root, now, false, true)
	if partial.TodayTurns != 0 || partial.WeekTurns != 0 {
		t.Fatalf("partial line counted: %+v", partial)
	}

	appendSessionFile(t, file, line[half:])
	completed, _ := scanForTest(t, root, now, false, true)
	if completed.TodayTurns != 1 || completed.TodayTotalTokens() != 6 {
		t.Fatalf("partial line not counted once: %+v", completed)
	}
}

func TestScanAISessionsRewrite(t *testing.T) {
	now := time.Date(2026, 12, 10, 12, 0, 0, 0, time.UTC)
	todayStamp := now.Format(time.RFC3339Nano)
	earlierStamp := now.Add(-48 * time.Hour).Format(time.RFC3339Nano)

	root := t.TempDir()
	file := filepath.Join(root, "projects", "p1", "c.jsonl")
	writeSessionFile(t, file, claudeSessionLine(todayStamp, 10, 5, 2, 1)+codexSessionLine(earlierStamp, 7, 3, 1))

	sessionIndex.reset()
	_, _ = scanForTest(t, root, now, true, false)

	writeSessionFile(t, file, claudeSessionLine(todayStamp, 4, 0, 0, 0))
	after, _ := scanForTest(t, root, now, false, true)
	if after.TodayTurns != 1 || after.WeekTurns != 1 || after.TodayTotalTokens() != 4 {
		t.Fatalf("rewrite not reparsed: %+v", after)
	}
}
