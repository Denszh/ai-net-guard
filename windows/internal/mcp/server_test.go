package mcp

import (
	"bytes"
	"encoding/json"
	"strings"
	"testing"
)

func TestMCPInitializeToolsAndCall(t *testing.T) {
	t.Setenv("AINETGUARD_DATA_DIR", t.TempDir())

	input := strings.Join([]string{
		`{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}`,
		`{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}`,
		`{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"get_config","arguments":{}}}`,
		`{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"generate_proxy_rules","arguments":{"format":"clash","policy":"JP-ISP","services":"claude"}}}`,
	}, "\n") + "\n"

	var out bytes.Buffer
	RunLoopWithIO(strings.NewReader(input), &out)

	lines := strings.Split(strings.TrimSpace(out.String()), "\n")
	if len(lines) != 4 {
		t.Fatalf("expected 4 JSON-RPC responses, got %d: %s", len(lines), out.String())
	}

	var initResp map[string]any
	if err := json.Unmarshal([]byte(lines[0]), &initResp); err != nil {
		t.Fatalf("invalid init json: %v", err)
	}
	resObj, _ := initResp["result"].(map[string]any)
	if resObj["protocolVersion"] != SupportedProtocolVersion {
		t.Fatalf("unexpected protocolVersion: %v", resObj["protocolVersion"])
	}

	var listResp map[string]any
	if err := json.Unmarshal([]byte(lines[1]), &listResp); err != nil {
		t.Fatalf("invalid tools/list json: %v", err)
	}
	listRes, _ := listResp["result"].(map[string]any)
	tools, _ := listRes["tools"].([]any)
	if len(tools) != 9 {
		t.Fatalf("expected 9 MCP tools, got %d", len(tools))
	}
}
