package engine

import (
	"testing"
	"time"

	"github.com/Denszh/ai-net-guard/windows/internal/models"
)

func TestMonitorEngineRefreshAndPause(t *testing.T) {
	t.Setenv("AINETGUARD_DATA_DIR", t.TempDir())
	eng := NewMonitorEngine()
	eng.RefreshSample()

	st := eng.State()
	if st.HealthReport == nil {
		t.Fatal("expected initial health report after RefreshSample")
	}
	eng.SetKillSwitchEnabled(true)
	if !eng.State().KillSwitchEffectivelyOn {
		t.Fatal("expected kill switch to be active")
	}

	eng.PauseKillSwitch(5)
	st = eng.State()
	if st.KillSwitchEffectivelyOn || st.KillSwitchPauseRemainSec <= 0 {
		t.Fatalf("expected kill switch paused, got %+v", st)
	}
	eng.ResumeKillSwitchFromPause()
	if !eng.State().KillSwitchEffectivelyOn {
		t.Fatal("expected kill switch resumed")
	}

	// Ensure Stop persists cleanly
	eng.Stop()
	_ = time.Millisecond
	_ = models.AppVersion
}
