package proxyctl

import (
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestParseProxiesJSONAndInferGroup(t *testing.T) {
	sample := []byte(`{
	  "proxies": {
	    "GLOBAL": {"name":"GLOBAL","type":"Selector","now":"Proxies","all":["Proxies","DIRECT"]},
	    "Proxies": {"name":"Proxies","type":"Selector","now":"HK","all":["HK","SG","JP"]},
	    "Google": {"name":"Google","type":"Selector","now":"US","all":["Proxies","US","SG","JP"]},
	    "AutoBest": {"name":"AutoBest","type":"URLTest","now":"SG","all":["SG","JP"]},
	    "SG": {"name":"SG","type":"Shadowsocks","history":[{"delay":48}]},
	    "JP": {"name":"JP","type":"Shadowsocks","history":[{"delay":72}]}
	  }
	}`)

	groups, err := ParseProxiesJSON(sample)
	if err != nil {
		t.Fatalf("ParseProxiesJSON failed: %v", err)
	}
	if len(groups) != 4 {
		t.Fatalf("expected 4 groups, got %d: %+v", len(groups), groups)
	}
	if groups[len(groups)-1].Name != "GLOBAL" {
		t.Fatalf("expected GLOBAL sorted last, got %s", groups[len(groups)-1].Name)
	}

	var googleGroup *ProxyGroup
	for i := range groups {
		if groups[i].Name == "Google" {
			googleGroup = &groups[i]
			break
		}
	}
	if googleGroup == nil || !googleGroup.CanSwitch || googleGroup.NodeDelays["SG"] != 48 || googleGroup.NodeDelays["JP"] != 72 {
		t.Fatalf("unexpected Google group: %+v", googleGroup)
	}

	if got := InferBestGroupForApp("Google Chrome", "", groups); got != "Google" {
		t.Fatalf("expected inferred group Google for Google Chrome, got %q", got)
	}
	if got := InferBestGroupForApp("Custom Browser", "Proxies", groups); got != "Proxies" {
		t.Fatalf("expected explicit customPolicyName Proxies, got %q", got)
	}
}

func TestExtractClashVergeConfigAndSwitch(t *testing.T) {
	yaml := `
mixed-port: 7897
external-controller: '127.0.0.1:9097'
secret: 'my-secret-token'
external-controller-pipe: \\.\pipe\verge-mihomo
`
	pipePath, tcpAddr, secret := extractClashVergeConfig(yaml)
	if pipePath != `\\.\pipe\verge-mihomo` || tcpAddr != "127.0.0.1:9097" || secret != "my-secret-token" {
		t.Fatalf("unexpected extracted config: pipe=%q tcp=%q secret=%q", pipePath, tcpAddr, secret)
	}

	var gotPath, gotAuth string
	var gotBody map[string]string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPut {
			w.WriteHeader(http.StatusMethodNotAllowed)
			return
		}
		gotPath = r.URL.Path
		gotAuth = r.Header.Get("Authorization")
		b, _ := io.ReadAll(r.Body)
		_ = json.Unmarshal(b, &gotBody)
		w.WriteHeader(http.StatusNoContent)
	}))
	defer srv.Close()

	if err := switchViaClient(srv.Client(), srv.URL, "my-secret-token", "Google", "SG"); err != nil {
		t.Fatalf("switchViaClient failed: %v", err)
	}
	if gotPath != "/proxies/Google" || gotAuth != "Bearer my-secret-token" || gotBody["name"] != "SG" {
		t.Fatalf("unexpected PUT request: path=%q auth=%q body=%+v", gotPath, gotAuth, gotBody)
	}
}
