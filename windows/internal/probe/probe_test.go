package probe

import (
	"testing"
	"time"

	"github.com/Denszh/ai-net-guard/windows/internal/models"
)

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

func TestParseDNSLeakJSON(t *testing.T) {
	cnRaw := []byte(`{"dns":{"ip":"120.222.32.86","geo":"China - China Mobile"},"edns":{"ip":"223.73.227.0","geo":"China - China Mobile"}}`)
	resCN, ok := ParseDNSLeakJSON(cnRaw, "TW", time.Now())
	if !ok || resCN.Status != models.DNSLeakLeaked {
		t.Fatalf("expected DNSLeakLeaked for China Mobile DNS, got ok=%v res=%+v", ok, resCN)
	}

	twRaw := []byte(`{"dns":{"ip":"2404:6800:4008:c02::129","geo":"Taiwan - Google LLC"}}`)
	resTW, ok := ParseDNSLeakJSON(twRaw, "TW", time.Now())
	if !ok || resTW.Status != models.DNSLeakSafe {
		t.Fatalf("expected DNSLeakSafe for Taiwan DNS, got ok=%v res=%+v", ok, resTW)
	}
}

func TestCombineDNSLeakProbes(t *testing.T) {
	now := time.Now()
	cnRaw := []byte(`{"dns":{"ip":"120.222.32.86","geo":"China - China Mobile"},"edns":{"ip":"223.73.227.0","geo":"China - China Mobile"}}`)
	twRaw := []byte(`{"dns":{"ip":"2404:6800:4008:c02::129","geo":"Taiwan - Google LLC"}}`)
	resCN, _ := ParseDNSLeakJSON(cnRaw, "TW", now)
	resTW, _ := ParseDNSLeakJSON(twRaw, "TW", now)

	split := CombineDNSLeakProbes(resTW, resCN, now)
	if split.Status != models.DNSLeakSplitRouting {
		t.Fatalf("expected DNSLeakSplitRouting when proxy is safe and direct is CN, got %+v", split)
	}

	safe := CombineDNSLeakProbes(resTW, resTW, now)
	if safe.Status != models.DNSLeakSafe {
		t.Fatalf("expected DNSLeakSafe when both are safe, got %+v", safe)
	}

	leaked := CombineDNSLeakProbes(resCN, resCN, now)
	if leaked.Status != models.DNSLeakLeaked {
		t.Fatalf("expected DNSLeakLeaked when proxy is leaked, got %+v", leaked)
	}
}

func TestAggregateChannelKeepsEDNSLeak(t *testing.T) {
	safe := &models.DNSLeakProbeResult{Status: models.DNSLeakSafe, ResolverIP: "1.1.1.1", ResolverGeo: "Taiwan - Google", Detail: "ok"}
	ednsOnly := &models.DNSLeakProbeResult{
		Status: models.DNSLeakLeaked, ResolverIP: "8.8.8.8", ResolverGeo: "United States",
		EdnsIP: "223.5.5.5", EdnsGeo: "China - AliDNS", Detail: "检测到国内 DNS",
	}
	got := aggregateChannel([]*models.DNSLeakProbeResult{safe, ednsOnly})
	if got == nil || got.Status != models.DNSLeakLeaked || got.ResolverIP != "8.8.8.8" || got.ResolverGeo != "United States" {
		t.Fatalf("edns-only leak hidden or geo mismatched: %+v", got)
	}
}

func TestEvaluateTimezoneMatch(t *testing.T) {
	twOffset := 8 * 3600
	twQuality := &models.ExitIPQuality{
		Country:               "TW",
		Timezone:              "Asia/Taipei",
		TimezoneOffsetSeconds: &twOffset,
	}

	ok, detail, _ := EvaluateTimezoneMatch("CST", 8*3600, twQuality, "TW")
	if !ok {
		t.Fatalf("expected UTC+8 local vs Asia/Taipei UTC+8 to match, got detail=%q", detail)
	}

	okNY, detailNY, guidanceNY := EvaluateTimezoneMatch("EST", -5*3600, twQuality, "TW")
	if okNY || guidanceNY == "" {
		t.Fatalf("expected UTC-5 vs UTC+8 mismatch with guidance, got ok=%v detail=%q", okNY, detailNY)
	}
}
