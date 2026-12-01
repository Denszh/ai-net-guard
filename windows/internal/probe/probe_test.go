package probe

import "testing"

func TestClassifyExitIPQuality(t *testing.T) {
	q1 := ClassifyExitIPQuality("203.0.113.1", "JP", "Tokyo", "NTT Communications", "OCN", "AS4713")
	if q1.IsUnsupportedForClaude || q1.IsHostingDatacenter {
		t.Fatalf("expected clean ISP, got %+v", q1)
	}

	q2 := ClassifyExitIPQuality("52.1.2.3", "US", "Ashburn", "Amazon Technologies Inc.", "AWS", "AS16509")
	if !q2.IsHostingDatacenter || q2.IsUnsupportedForClaude {
		t.Fatalf("expected datacenter flag, got %+v", q2)
	}

	q3 := ClassifyExitIPQuality("1.2.3.4", "HK", "Hong Kong", "HKBN", "HKBN", "AS9269")
	if !q3.IsUnsupportedForClaude {
		t.Fatalf("expected unsupported flag for HK, got %+v", q3)
	}
}

func TestComputeEffectiveLatencyMs(t *testing.T) {
	pre := 0.800
	start := 0.950
	tot := 1.000
	got := ComputeEffectiveLatencyMs(&pre, &start, &tot)
	if got == nil || *got != 150 {
		t.Fatalf("expected 150ms 1-RTT, got %v", got)
	}
}
