package classifier

import (
	"fmt"
	"strconv"
	"strings"

	"github.com/Denszh/ai-net-guard/windows/internal/models"
)

var (
	WebRTCStunTurnPorts = map[int]bool{
		3478: true, 3479: true, 5349: true, 5350: true,
		19302: true, 19303: true, 19305: true, 19307: true, 19309: true,
	}
	StunMagicCookie = []byte{0x21, 0x12, 0xA4, 0x42}
)

func StripIPv6Scope(ip string) string {
	if idx := strings.IndexByte(ip, '%'); idx >= 0 {
		return ip[:idx]
	}
	return ip
}

func ParseIPv4(ip string) (uint32, bool) {
	clean := StripIPv6Scope(strings.TrimSpace(ip))
	parts := strings.Split(clean, ".")
	if len(parts) != 4 {
		return 0, false
	}
	var res uint32
	for _, p := range parts {
		if p == "" {
			return 0, false
		}
		v, err := strconv.Atoi(p)
		if err != nil || v < 0 || v > 255 {
			return 0, false
		}
		res = (res << 8) | uint32(v)
	}
	return res, true
}

func IPv4(a, b, c, d uint8) uint32 {
	return (uint32(a) << 24) | (uint32(b) << 16) | (uint32(c) << 8) | uint32(d)
}

func MatchesCIDR(ip, network uint32, prefixLen int) bool {
	if prefixLen <= 0 {
		return true
	}
	if prefixLen >= 32 {
		return ip == network
	}
	mask := ^uint32((1 << (32 - prefixLen)) - 1)
	return (ip & mask) == (network & mask)
}

func IsLoopback(ip string) bool {
	clean := strings.ToLower(StripIPv6Scope(strings.TrimSpace(ip)))
	if clean == "::1" || clean == "localhost" {
		return true
	}
	if v4, ok := ParseIPv4(clean); ok {
		return MatchesCIDR(v4, IPv4(127, 0, 0, 0), 8)
	}
	return false
}

func IsNoiseOrMulticast(ip string) bool {
	clean := strings.ToLower(StripIPv6Scope(strings.TrimSpace(ip)))
	if clean == "" || clean == "*" || clean == "::" {
		return true
	}
	if v4, ok := ParseIPv4(clean); ok {
		if MatchesCIDR(v4, IPv4(0, 0, 0, 0), 8) {
			return true
		}
		if MatchesCIDR(v4, IPv4(224, 0, 0, 0), 4) {
			return true
		}
		if MatchesCIDR(v4, IPv4(240, 0, 0, 0), 4) {
			return true
		}
		if v4 == 0xFFFFFFFF {
			return true
		}
		return false
	}
	if strings.HasPrefix(clean, "fe80:") || strings.HasPrefix(clean, "ff") {
		return true
	}
	return false
}

func IsFakeIP28(ip string) bool {
	v4, ok := ParseIPv4(ip)
	if !ok {
		return false
	}
	return MatchesCIDR(v4, IPv4(28, 0, 0, 0), 8)
}

func IsFakeIP198(ip string) bool {
	v4, ok := ParseIPv4(ip)
	if !ok {
		return false
	}
	return MatchesCIDR(v4, IPv4(198, 18, 0, 0), 15)
}

func IsTailscaleCGNAT(ip string) bool {
	v4, ok := ParseIPv4(ip)
	if !ok {
		return false
	}
	return MatchesCIDR(v4, IPv4(100, 64, 0, 0), 10)
}

// IsPrivateOrATrustRange 私有地址段（RFC 1918 / 链路本地 / IPv6 ULA）。
// 只在连接走物理网卡时用来区分“局域网”与“直连公网”；198.18/15 是 fake-ip 段，不在此列。
func IsPrivateOrATrustRange(ip string) bool {
	clean := strings.ToLower(StripIPv6Scope(strings.TrimSpace(ip)))
	if v4, ok := ParseIPv4(clean); ok {
		return MatchesCIDR(v4, IPv4(10, 0, 0, 0), 8) ||
			MatchesCIDR(v4, IPv4(172, 16, 0, 0), 12) ||
			MatchesCIDR(v4, IPv4(192, 168, 0, 0), 16) ||
			MatchesCIDR(v4, IPv4(169, 254, 0, 0), 16)
	}
	return strings.HasPrefix(clean, "fc") || strings.HasPrefix(clean, "fd")
}

// Classify categorizes a socket connection into a RouteKind. Returns "" for noise/multicast.
//
// 主判断：本机地址是系统按路由表选出来的出口网卡地址，网卡角色就是这条连接真正走的路；
// 本机地址对不上任何网卡时，才退回按地址段推断。
func Classify(
	localIP string,
	remoteIP string,
	remotePort int,
	proxyHost string,
	proxyPort int,
	health models.TunnelHealth,
) models.RouteKind {
	cleanLocal := StripIPv6Scope(strings.TrimSpace(localIP))
	cleanRemote := StripIPv6Scope(strings.TrimSpace(remoteIP))

	if IsNoiseOrMulticast(cleanRemote) {
		return ""
	}

	if IsLoopback(cleanRemote) {
		if (cleanRemote == proxyHost || IsLoopback(cleanRemote)) && remotePort == proxyPort {
			return models.RouteProxyLock
		}
		return models.RouteLocalIPC
	}

	if role, ok := health.LocalIPRoles[cleanLocal]; ok {
		switch role {
		case models.RoleFullTunnel:
			return models.RouteShadowrocket
		case models.RoleMesh:
			return models.RouteTailscale
		case models.RoleSplitTunnel:
			return models.RouteATrust
		case models.RolePhysical:
			return classifyOverPhysical(cleanRemote, health)
		}
	}

	// 兜底：采集失败或地址刚变时按地址段推断。
	if health.ShadowrocketIPs[cleanLocal] || IsFakeIP28(cleanRemote) || IsFakeIP28(cleanLocal) ||
		(health.ShadowrocketTunnelUp && (IsFakeIP198(cleanRemote) || IsFakeIP198(cleanLocal))) {
		return models.RouteShadowrocket
	}

	if health.ATrustIPs[cleanLocal] {
		return models.RouteATrust
	}

	if health.TailscaleIPs[cleanLocal] || IsTailscaleCGNAT(cleanRemote) || IsTailscaleCGNAT(cleanLocal) {
		return models.RouteTailscale
	}

	if IsPrivateOrATrustRange(cleanRemote) || IsFakeIP198(cleanRemote) {
		return models.RouteATrust
	}

	return models.RouteDirectLeak
}

// classifyOverPhysical 走物理网卡的连接：对端在本机子网或私有地址段里算局域网，其余都是直连公网。
func classifyOverPhysical(remote string, health models.TunnelHealth) models.RouteKind {
	if v4, ok := ParseIPv4(remote); ok {
		for _, sn := range health.LocalSubnets {
			if sn.Contains(v4) {
				return models.RouteATrust
			}
		}
		// 198.18/15 是基准测试保留段，公网上不存在，走物理网卡时不会是外网。
		if IsFakeIP198(remote) {
			return models.RouteATrust
		}
	}
	if IsPrivateOrATrustRange(remote) {
		return models.RouteATrust
	}
	return models.RouteDirectLeak
}

func EvaluateGeoFence(expectedCountries, expectedIPPrefix, actualIP, actualCountry string) string {
	ip := strings.TrimSpace(actualIP)
	if ip == "" {
		return ""
	}

	rawTokens := strings.FieldsFunc(strings.ToUpper(expectedCountries), func(r rune) bool {
		return r == ',' || r == ' ' || r == '，'
	})
	var blocked []string
	var allowed []string
	for _, tok := range rawTokens {
		t := strings.TrimSpace(tok)
		if t == "" {
			continue
		}
		if strings.HasPrefix(t, "!") {
			if rest := strings.TrimPrefix(t, "!"); rest != "" {
				blocked = append(blocked, rest)
			}
		} else {
			allowed = append(allowed, t)
		}
	}

	if len(blocked) > 0 || len(allowed) > 0 {
		actual := strings.ToUpper(strings.TrimSpace(actualCountry))
		if actual != "" {
			for _, b := range blocked {
				if b == actual {
					return fmt.Sprintf("地区黑名单命中: %s (禁止 %s)", actual, strings.Join(blocked, ","))
				}
			}
		}
		if len(allowed) > 0 {
			found := false
			for _, a := range allowed {
				if a == actual {
					found = true
					break
				}
			}
			if !found {
				disp := actual
				if disp == "" {
					disp = "?"
				}
				return fmt.Sprintf("地区不符: %s ∉ [%s]", disp, strings.Join(allowed, ","))
			}
		}
	}

	prefix := strings.TrimSpace(expectedIPPrefix)
	if prefix != "" && !strings.HasPrefix(ip, prefix) {
		return fmt.Sprintf("IP 不符: %s ≠ %s*", ip, prefix)
	}
	return ""
}

func EvaluateExitIPDrift(expectedExitIP, lastStableIP, actualIP, actualCountry string, strictLockEnabled bool) string {
	if !strictLockEnabled {
		return ""
	}
	ip := strings.TrimSpace(actualIP)
	if ip == "" {
		return ""
	}
	country := actualCountry
	if country == "" {
		country = "?"
	}

	baseline := strings.TrimSpace(expectedExitIP)
	if baseline != "" {
		if ip != baseline {
			return fmt.Sprintf("出口 IP 偏离基准：%s (%s) ≠ %s", ip, country, baseline)
		}
		return ""
	}

	prev := strings.TrimSpace(lastStableIP)
	if prev != "" && ip != prev {
		return fmt.Sprintf("出口 IP 突变：%s → %s (%s)", prev, ip, country)
	}
	return ""
}

func IsWebRTCLeakConnection(proto string, remotePort int, routeKind models.RouteKind) bool {
	if routeKind != models.RouteDirectLeak {
		return false
	}
	if WebRTCStunTurnPorts[remotePort] {
		return true
	}
	if strings.EqualFold(proto, "UDP") && remotePort != 53 && remotePort != 123 {
		return true
	}
	return false
}

func BuildSTUNBindingRequest(transactionID []byte) []byte {
	pkt := make([]byte, 0, 20)
	pkt = append(pkt, 0x00, 0x01) // Binding Request
	pkt = append(pkt, 0x00, 0x00) // Length: 0
	pkt = append(pkt, StunMagicCookie...)
	if len(transactionID) >= 12 {
		pkt = append(pkt, transactionID[:12]...)
	} else {
		pkt = append(pkt, transactionID...)
		for i := len(transactionID); i < 12; i++ {
			pkt = append(pkt, 0)
		}
	}
	return pkt
}

func ParseSTUNBindingResponse(data, expectedTransactionID []byte) string {
	if len(data) < 20 {
		return ""
	}
	if data[0] != 0x01 || data[1] != 0x01 {
		return ""
	}
	for i := 0; i < 4; i++ {
		if data[4+i] != StunMagicCookie[i] {
			return ""
		}
	}
	if len(expectedTransactionID) >= 12 {
		for i := 0; i < 12; i++ {
			if data[8+i] != expectedTransactionID[i] {
				return ""
			}
		}
	}

	msgLen := (int(data[2]) << 8) | int(data[3])
	endIdx := 20 + msgLen
	if endIdx > len(data) {
		endIdx = len(data)
	}

	offset := 20
	fallbackIP := ""
	for offset+4 <= endIdx {
		attrType := (int(data[offset]) << 8) | int(data[offset+1])
		attrLen := (int(data[offset+2]) << 8) | int(data[offset+3])
		valStart := offset + 4
		valEnd := valStart + attrLen
		if valEnd > endIdx {
			break
		}
		if (attrType == 0x0020 || attrType == 0x0001) && attrLen >= 8 {
			family := data[valStart+1]
			if family == 0x01 { // IPv4
				if attrType == 0x0020 {
					b0 := data[valStart+4] ^ StunMagicCookie[0]
					b1 := data[valStart+5] ^ StunMagicCookie[1]
					b2 := data[valStart+6] ^ StunMagicCookie[2]
					b3 := data[valStart+7] ^ StunMagicCookie[3]
					return fmt.Sprintf("%d.%d.%d.%d", b0, b1, b2, b3)
				} else if fallbackIP == "" {
					fallbackIP = fmt.Sprintf("%d.%d.%d.%d", data[valStart+4], data[valStart+5], data[valStart+6], data[valStart+7])
				}
			}
		}
		paddedLen := (attrLen + 3) &^ 3
		offset = valStart + paddedLen
	}
	return fallbackIP
}
