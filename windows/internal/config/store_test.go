package config

import (
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/Denszh/ai-net-guard/windows/internal/models"
)

func TestBackupSnapshotAndUndo(t *testing.T) {
	tmp := t.TempDir()
	target := filepath.Join(tmp, "config.json")
	backupDir := filepath.Join(tmp, "backups")

	if err := os.WriteFile(target, []byte(`{"v":1}`), 0o644); err != nil {
		t.Fatal(err)
	}
	if _, err := Snapshot("update v2", []string{target}, backupDir); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(target, []byte(`{"v":2}`), 0o644); err != nil {
		t.Fatal(err)
	}
	msg, err := UndoLast(backupDir)
	if err != nil {
		t.Fatalf("UndoLast failed: %v", err)
	}
	if msg == "" {
		t.Fatal("expected non-empty undo message")
	}
	got, err := os.ReadFile(target)
	if err != nil {
		t.Fatal(err)
	}
	if string(got) != `{"v":1}` {
		t.Fatalf("expected restored v1, got %s", string(got))
	}
}

func TestConfigLoadSaveAndStats(t *testing.T) {
	tmp := t.TempDir()
	t.Setenv("AINETGUARD_DATA_DIR", tmp)

	s := Load()
	if len(s.MonitoredApps) == 0 {
		t.Fatal("expected default monitored apps")
	}
	s.ExpectedExitIP = "203.0.113.10"
	if err := Save(s); err != nil {
		t.Fatal(err)
	}
	reloaded := Load()
	if reloaded.ExpectedExitIP != "203.0.113.10" {
		t.Fatalf("expected 203.0.113.10, got %s", reloaded.ExpectedExitIP)
	}

	stats := map[string]models.DailyStatsRecord{}
	RecordSample(stats, time.Now(), map[string]uint64{"claude": 1024}, map[string]uint64{"claude": 512}, map[string]string{"claude": "Claude"}, []string{"s1"}, false, 0, 3.0)
	RecordProbeLatency(stats, 120, time.Now())
	if err := SaveStats(stats); err != nil {
		t.Fatal(err)
	}
	loadedStats := LoadStats()
	if len(loadedStats) != 1 {
		t.Fatalf("expected 1 stats day, got %d", len(loadedStats))
	}
}
