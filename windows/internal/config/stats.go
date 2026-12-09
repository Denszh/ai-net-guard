package config

import (
	"encoding/json"
	"os"
	"path/filepath"
	"time"

	"github.com/Denszh/ai-net-guard/windows/internal/models"
)

func StatsURL() string {
	return filepath.Join(AppSupportDir(), "stats.json")
}

func DateKey(t time.Time) string {
	return t.Format("2006-01-02")
}

func LoadStats() map[string]models.DailyStatsRecord {
	raw, err := os.ReadFile(StatsURL())
	if err != nil {
		return map[string]models.DailyStatsRecord{}
	}
	var decoded map[string]models.DailyStatsRecord
	if err := json.Unmarshal(raw, &decoded); err != nil || decoded == nil {
		return map[string]models.DailyStatsRecord{}
	}
	return decoded
}

func SaveStats(stats map[string]models.DailyStatsRecord) error {
	cutoff := DateKey(time.Now().AddDate(0, 0, -90))
	pruned := make(map[string]models.DailyStatsRecord, len(stats))
	for k, v := range stats {
		if k >= cutoff {
			pruned[k] = v
		}
	}
	data, err := json.Marshal(pruned)
	if err != nil {
		return err
	}
	return WriteFileAtomic(StatsURL(), data)
}

func RecordSample(
	stats map[string]models.DailyStatsRecord,
	now time.Time,
	deltaInByApp map[string]uint64,
	deltaOutByApp map[string]uint64,
	appNames map[string]string,
	activeSessionIDs []string,
	hasLeak bool,
	leakEventsCount int,
	durationSec float64,
) {
	key := DateKey(now)
	rec, ok := stats[key]
	if !ok {
		rec = models.DailyStatsRecord{
			DateKey:    key,
			BytesByApp: map[string]uint64{},
			AppNames:   map[string]string{},
		}
	}
	if rec.BytesByApp == nil {
		rec.BytesByApp = map[string]uint64{}
	}
	if rec.AppNames == nil {
		rec.AppNames = map[string]string{}
	}

	for appID, bIn := range deltaInByApp {
		rec.TotalBytesIn += bIn
		rec.BytesByApp[appID] += bIn
	}
	for appID, bOut := range deltaOutByApp {
		rec.TotalBytesOut += bOut
		rec.BytesByApp[appID] += bOut
	}
	for appID, name := range appNames {
		rec.AppNames[appID] = name
	}

	existingSessions := make(map[string]bool, len(rec.SessionIDs))
	for _, sid := range rec.SessionIDs {
		existingSessions[sid] = true
	}
	for _, sid := range activeSessionIDs {
		if len(rec.SessionIDs) >= 2000 {
			break
		}
		if !existingSessions[sid] {
			existingSessions[sid] = true
			rec.SessionIDs = append(rec.SessionIDs, sid)
		}
	}

	if hasLeak {
		rec.LeakSamples++
	} else {
		rec.SafeSamples++
	}
	rec.LeakEvents += leakEventsCount
	rec.MonitoredSeconds += durationSec
	stats[key] = rec
}

func RecordProbeLatency(stats map[string]models.DailyStatsRecord, latencyMs int, now time.Time) {
	key := DateKey(now)
	rec, ok := stats[key]
	if !ok {
		rec = models.DailyStatsRecord{
			DateKey:    key,
			BytesByApp: map[string]uint64{},
			AppNames:   map[string]string{},
		}
	}
	rec.LatencySumMs += latencyMs
	rec.LatencyCount++
	stats[key] = rec
}

func DailySeries(stats map[string]models.DailyStatsRecord, days int) []models.DailyStatsRecord {
	if days <= 0 {
		days = 7
	}
	now := time.Now()
	today := time.Date(now.Year(), now.Month(), now.Day(), 0, 0, 0, 0, now.Location())
	series := make([]models.DailyStatsRecord, 0, days)
	for offset := days - 1; offset >= 0; offset-- {
		d := today.AddDate(0, 0, -offset)
		key := DateKey(d)
		if rec, ok := stats[key]; ok {
			series = append(series, rec)
		} else {
			series = append(series, models.DailyStatsRecord{DateKey: key})
		}
	}
	return series
}
