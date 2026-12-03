package proxyctl

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"
)

type ProxyGroup struct {
	Name       string         `json:"name"`
	Type       string         `json:"type"`
	Now        string         `json:"now"`
	All        []string       `json:"all"`
	CanSwitch  bool           `json:"canSwitch"`
	NodeDelays map[string]int `json:"nodeDelays,omitempty"`
}

type ControllerSnapshot struct {
	Available bool         `json:"available"`
	Source    string       `json:"source,omitempty"`
	Groups    []ProxyGroup `json:"groups,omitempty"`
	Error     string       `json:"error,omitempty"`
}

type controllerTarget struct {
	source    string
	secret    string
	newClient func(timeout time.Duration) *http.Client
	baseURL   string
}

type rawProxyResponse struct {
	Proxies map[string]rawProxyItem `json:"proxies"`
}

type rawProxyItem struct {
	Name    string            `json:"name"`
	Type    string            `json:"type"`
	Now     string            `json:"now"`
	All     []string          `json:"all"`
	History []rawProxyHistory `json:"history"`
}

type rawProxyHistory struct {
	Delay int `json:"delay"`
}

var switchableGroupTypes = map[string]bool{
	"Selector":    true,
	"Fallback":    true,
	"URLTest":     true,
	"LoadBalance": true,
}

func ParseProxiesJSON(raw []byte) ([]ProxyGroup, error) {
	var parsed rawProxyResponse
	if err := json.Unmarshal(raw, &parsed); err != nil {
		return nil, fmt.Errorf("解析代理控制器返回失败: %w", err)
	}

	delays := make(map[string]int, len(parsed.Proxies))
	for key, item := range parsed.Proxies {
		name := item.Name
		if name == "" {
			name = key
		}
		if len(item.History) > 0 {
			last := item.History[len(item.History)-1].Delay
			if last > 0 {
				delays[name] = last
			}
		}
	}

	var groups []ProxyGroup
	for key, item := range parsed.Proxies {
		if !switchableGroupTypes[item.Type] || len(item.All) == 0 {
			continue
		}
		name := item.Name
		if name == "" {
			name = key
		}
		nd := map[string]int{}
		for _, member := range item.All {
			if d, ok := delays[member]; ok {
				nd[member] = d
			}
		}
		groups = append(groups, ProxyGroup{
			Name:       name,
			Type:       item.Type,
			Now:        item.Now,
			All:        append([]string(nil), item.All...),
			CanSwitch:  item.Type == "Selector",
			NodeDelays: nd,
		})
	}

	sort.Slice(groups, func(i, j int) bool {
		gi, gj := groups[i], groups[j]
		if gi.Name == "GLOBAL" && gj.Name != "GLOBAL" {
			return false
		}
		if gj.Name == "GLOBAL" && gi.Name != "GLOBAL" {
			return true
		}
		if gi.CanSwitch != gj.CanSwitch {
			return gi.CanSwitch
		}
		return strings.ToLower(gi.Name) < strings.ToLower(gj.Name)
	})
	return groups, nil
}

func InferBestGroupForApp(appName, customPolicyName string, groups []ProxyGroup) string {
	if len(groups) == 0 {
		return ""
	}
	findExactOrCI := func(target string) string {
		t := strings.TrimSpace(target)
		if t == "" {
			return ""
		}
		for _, g := range groups {
			if strings.EqualFold(g.Name, t) {
				return g.Name
			}
		}
		return ""
	}
	if match := findExactOrCI(customPolicyName); match != "" {
		return match
	}

	lowApp := strings.ToLower(appName)
	var appHints []string
	switch {
	case strings.Contains(lowApp, "google") || strings.Contains(lowApp, "chrome") || strings.Contains(lowApp, "gemini") || strings.Contains(lowApp, "antigravity"):
		appHints = []string{"Google", "Gemini", "AI"}
	case strings.Contains(lowApp, "claude"):
		appHints = []string{"Claude", "Anthropic", "AI", "OpenAI"}
	case strings.Contains(lowApp, "chatgpt") || strings.Contains(lowApp, "openai") || strings.Contains(lowApp, "codex"):
		appHints = []string{"OpenAI", "ChatGPT", "AI"}
	case strings.Contains(lowApp, "telegram"):
		appHints = []string{"Telegram"}
	case strings.Contains(lowApp, "youtube"):
		appHints = []string{"YouTube"}
	case strings.Contains(lowApp, "microsoft") || strings.Contains(lowApp, "edge"):
		appHints = []string{"Microsoft", "Bing"}
	case strings.Contains(lowApp, "cursor"):
		appHints = []string{"Cursor", "AI", "OpenAI"}
	}
	for _, hint := range appHints {
		if match := findExactOrCI(hint); match != "" {
			return match
		}
	}

	for _, fallback := range []string{"Proxies", "PROXY", "Proxy", "节点选择", "Select", "Final", "MATCH"} {
		if match := findExactOrCI(fallback); match != "" {
			return match
		}
	}
	for _, g := range groups {
		if g.CanSwitch && g.Name != "GLOBAL" {
			return g.Name
		}
	}
	return groups[0].Name
}

func extractClashVergeConfig(yamlContent string) (pipePath, tcpAddr, secret string) {
	for _, rawLine := range strings.Split(yamlContent, "\n") {
		line := strings.TrimSpace(rawLine)
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		switch {
		case strings.HasPrefix(line, "external-controller-pipe:"):
			val := strings.TrimSpace(strings.TrimPrefix(line, "external-controller-pipe:"))
			pipePath = trimYAMLQuotes(val)
		case strings.HasPrefix(line, "external-controller:"):
			val := strings.TrimSpace(strings.TrimPrefix(line, "external-controller:"))
			tcpAddr = trimYAMLQuotes(val)
		case strings.HasPrefix(line, "secret:"):
			val := strings.TrimSpace(strings.TrimPrefix(line, "secret:"))
			secret = trimYAMLQuotes(val)
		}
	}
	return pipePath, tcpAddr, secret
}

func trimYAMLQuotes(s string) string {
	s = strings.TrimSpace(s)
	if len(s) >= 2 {
		if (s[0] == '\'' && s[len(s)-1] == '\'') || (s[0] == '"' && s[len(s)-1] == '"') {
			return s[1 : len(s)-1]
		}
	}
	return s
}

func readClashVergeHints() (pipePath, tcpAddr, secret string) {
	appData := os.Getenv("APPDATA")
	if appData == "" {
		if home, err := os.UserHomeDir(); err == nil {
			appData = filepath.Join(home, "AppData", "Roaming")
		}
	}
	if appData == "" {
		return "", "", ""
	}
	candidates := []string{
		filepath.Join(appData, "io.github.clash-verge-rev.clash-verge-rev", "clash-verge.yaml"),
	}
	for _, p := range candidates {
		data, err := os.ReadFile(p)
		if err == nil {
			return extractClashVergeConfig(string(data))
		}
	}
	return "", "", ""
}

func listGroupsFromTargets(targets []controllerTarget) ControllerSnapshot {
	var lastErr error
	for _, t := range targets {
		client := t.newClient(2 * time.Second)
		req, err := http.NewRequestWithContext(context.Background(), http.MethodGet, t.baseURL+"/proxies", nil)
		if err != nil {
			lastErr = err
			continue
		}
		if t.secret != "" {
			req.Header.Set("Authorization", "Bearer "+t.secret)
		}
		resp, err := client.Do(req)
		if err != nil {
			lastErr = err
			continue
		}
		body, readErr := io.ReadAll(io.LimitReader(resp.Body, 4*1024*1024))
		_ = resp.Body.Close()
		if readErr != nil {
			lastErr = readErr
			continue
		}
		if resp.StatusCode < 200 || resp.StatusCode >= 300 {
			lastErr = fmt.Errorf("HTTP %d", resp.StatusCode)
			continue
		}
		groups, parseErr := ParseProxiesJSON(body)
		if parseErr != nil {
			lastErr = parseErr
			continue
		}
		if len(groups) > 0 {
			return ControllerSnapshot{
				Available: true,
				Source:    t.source,
				Groups:    groups,
			}
		}
	}
	msg := "未检测到可热切换的 Clash / Mihomo 控制接口"
	if lastErr != nil {
		msg = fmt.Sprintf("%s (%v)", msg, lastErr)
	}
	return ControllerSnapshot{
		Available: false,
		Error:     msg,
	}
}

func switchNodeFromTargets(targets []controllerTarget, group, node string) error {
	if strings.TrimSpace(group) == "" || strings.TrimSpace(node) == "" {
		return fmt.Errorf("策略组名和目标节点不能为空")
	}
	var lastErr error
	for _, t := range targets {
		client := t.newClient(3 * time.Second)
		if err := switchViaClient(client, t.baseURL, t.secret, group, node); err == nil {
			return nil
		} else {
			lastErr = err
		}
	}
	if lastErr != nil {
		return lastErr
	}
	return fmt.Errorf("未找到可用的 Clash / Mihomo 控制通道")
}

func switchViaClient(client *http.Client, baseURL, secret, group, node string) error {
	payload, err := json.Marshal(map[string]string{"name": node})
	if err != nil {
		return err
	}
	endpoint := strings.TrimRight(baseURL, "/") + "/proxies/" + url.PathEscape(group)
	req, err := http.NewRequestWithContext(context.Background(), http.MethodPut, endpoint, bytes.NewReader(payload))
	if err != nil {
		return err
	}
	req.Header.Set("Content-Type", "application/json")
	if secret != "" {
		req.Header.Set("Authorization", "Bearer "+secret)
	}
	resp, err := client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		msgBytes, _ := io.ReadAll(io.LimitReader(resp.Body, 512))
		msg := strings.TrimSpace(string(msgBytes))
		if msg != "" {
			return fmt.Errorf("切换失败 (HTTP %d): %s", resp.StatusCode, msg)
		}
		return fmt.Errorf("切换失败 (HTTP %d)", resp.StatusCode)
	}
	return nil
}
