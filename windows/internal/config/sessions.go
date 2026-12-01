package config

import (
	"bufio"
	"encoding/json"
	"io/fs"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"

	"github.com/Denszh/ai-net-guard/windows/internal/models"
)

func ScanAISessions() models.AISessionSummary {
	home, err := os.UserHomeDir()
	if err != nil || home == "" {
		return models.AISessionSummary{}
	}
	roots := []string{
		filepath.Join(home, ".claude", "projects"),
		filepath.Join(home, ".codex", "sessions"),
	}

	now := time.Now()
	startOfToday := time.Date(now.Year(), now.Month(), now.Day(), 0, 0, 0, 0, now.Location())
	sevenDaysAgo := startOfToday.AddDate(0, 0, -6)

	type fileEntry struct {
		path  string
		mtime time.Time
	}
	var recent []fileEntry

	for _, root := range roots {
		if _, err := os.Stat(root); err != nil {
			continue
		}
		_ = filepath.WalkDir(root, func(path string, d fs.DirEntry, walkErr error) error {
			if walkErr != nil {
				return nil
			}
			if d.IsDir() {
				return nil
			}
			if !strings.HasSuffix(strings.ToLower(d.Name()), ".jsonl") {
				return nil
			}
			info, err := d.Info()
			if err != nil {
				return nil
			}
			if !info.ModTime().Before(sevenDaysAgo) {
				recent = append(recent, fileEntry{path: path, mtime: info.ModTime()})
			}
			return nil
		})
	}

	if len(recent) == 0 {
		return models.AISessionSummary{}
	}

	sort.Slice(recent, func(i, j int) bool {
		return recent[i].mtime.After(recent[j].mtime)
	})
	if len(recent) > 200 {
		recent = recent[:200]
	}

	var summary models.AISessionSummary
	summary.ScannedFiles = len(recent)
	todaySessions := map[string]bool{}
	weekSessions := map[string]bool{}
	var latestModelTime time.Time

	for _, f := range recent {
		sessionKey := strings.TrimSuffix(filepath.Base(f.path), filepath.Ext(f.path))
		file, err := os.Open(f.path)
		if err != nil {
			continue
		}

		fileHasToday := false
		fileHasWeek := false
		scanner := bufio.NewScanner(file)
		scanner.Buffer(make([]byte, 64*1024), 4*1024*1024)

		for scanner.Scan() {
			line := scanner.Text()
			if !strings.Contains(line, `"usage"`) && !strings.Contains(line, `"assistant"`) {
				continue
			}
			var obj map[string]any
			if err := json.Unmarshal([]byte(line), &obj); err != nil {
				continue
			}

			msgDate := f.mtime
			if ts, ok := obj["timestamp"].(string); ok && ts != "" {
				if parsed, err := time.Parse(time.RFC3339Nano, ts); err == nil {
					msgDate = parsed
				} else if parsed2, err := time.Parse(time.RFC3339, ts); err == nil {
					msgDate = parsed2
				}
			}
			if msgDate.Before(sevenDaysAgo) {
				continue
			}

			var usage map[string]any
			var modelName string
			if msg, ok := obj["message"].(map[string]any); ok {
				usage, _ = msg["usage"].(map[string]any)
				modelName, _ = msg["model"].(string)
			} else if payload, ok := obj["payload"].(map[string]any); ok {
				if info, ok := payload["info"].(map[string]any); ok {
					usage, _ = info["last_token_usage"].(map[string]any)
				}
			}
			if usage == nil {
				continue
			}

			inTok := intFromAny(usage["input_tokens"])
			outTok := intFromAny(usage["output_tokens"])
			cacheTok := intFromAny(usage["cache_read_input_tokens"]) +
				intFromAny(usage["cache_creation_input_tokens"]) +
				intFromAny(usage["cached_input_tokens"])
			totalTok := inTok + outTok + cacheTok
			if totalTok <= 0 {
				continue
			}

			summary.WeekTurns++
			summary.WeekTotalTokens += totalTok
			fileHasWeek = true

			if !msgDate.Before(startOfToday) {
				summary.TodayTurns++
				summary.TodayInputTokens += inTok
				summary.TodayOutputTokens += outTok
				summary.TodayCacheReadTokens += cacheTok
				fileHasToday = true
			}

			if modelName != "" && !msgDate.Before(latestModelTime) {
				latestModelTime = msgDate
				summary.LastActiveModel = modelName
			}
		}
		_ = file.Close()

		if fileHasWeek {
			weekSessions[sessionKey] = true
		}
		if fileHasToday {
			todaySessions[sessionKey] = true
		}
	}

	summary.TodaySessions = len(todaySessions)
	summary.WeekSessions = len(weekSessions)
	return summary
}

func intFromAny(v any) int {
	switch x := v.(type) {
	case float64:
		return int(x)
	case int:
		return x
	case int64:
		return int(x)
	default:
		return 0
	}
}
