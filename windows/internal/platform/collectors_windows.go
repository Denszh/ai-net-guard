//go:build windows

package platform

import (
	"context"
	"encoding/binary"
	"fmt"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
	"unsafe"

	"github.com/Denszh/ai-net-guard/windows/internal/classifier"
	"github.com/Denszh/ai-net-guard/windows/internal/models"
)

type cachedProcessEntry struct {
	ppid     int32
	exeLower string
	cachedAt time.Time
	entry    ProcessEntry
}

type cachedListenerEntry struct {
	name      string
	appPath   string
	found     bool
	expiresAt time.Time
}

var (
	procCacheMu     sync.Mutex
	procCache       = map[int32]cachedProcessEntry{}
	listenerCacheMu sync.Mutex
	listenerCache   = map[int]cachedListenerEntry{}
)

func InvalidateNetworkCaches() {
	listenerCacheMu.Lock()
	listenerCache = map[int]cachedListenerEntry{}
	listenerCacheMu.Unlock()
}

var (
	modKernel32 = syscall.NewLazyDLL("kernel32.dll")
	modAdvapi32 = syscall.NewLazyDLL("advapi32.dll")
	modIphlpapi = syscall.NewLazyDLL("iphlpapi.dll")
	modNtdll    = syscall.NewLazyDLL("ntdll.dll")

	procCreateToolhelp32Snapshot   = modKernel32.NewProc("CreateToolhelp32Snapshot")
	procProcess32FirstW            = modKernel32.NewProc("Process32FirstW")
	procProcess32NextW             = modKernel32.NewProc("Process32NextW")
	procOpenProcess                = modKernel32.NewProc("OpenProcess")
	procCloseHandle                = modKernel32.NewProc("CloseHandle")
	procQueryFullProcessImageNameW = modKernel32.NewProc("QueryFullProcessImageNameW")
	procReadProcessMemory          = modKernel32.NewProc("ReadProcessMemory")
	procTerminateProcess           = modKernel32.NewProc("TerminateProcess")
	procGetConsoleMode             = modKernel32.NewProc("GetConsoleMode")
	procSetConsoleMode             = modKernel32.NewProc("SetConsoleMode")
	procGetStdHandle               = modKernel32.NewProc("GetStdHandle")

	procNtSuspendProcess        = modNtdll.NewProc("NtSuspendProcess")
	procNtResumeProcess         = modNtdll.NewProc("NtResumeProcess")
	procNtQueryInformationProc  = modNtdll.NewProc("NtQueryInformationProcess")
	procNtQuerySystemInfo       = modNtdll.NewProc("NtQuerySystemInformation")

	procGetExtendedTcpTable = modIphlpapi.NewProc("GetExtendedTcpTable")
	procGetExtendedUdpTable = modIphlpapi.NewProc("GetExtendedUdpTable")
	procGetBestInterface    = modIphlpapi.NewProc("GetBestInterface")
	procGetIfTable          = modIphlpapi.NewProc("GetIfTable")

	procRegOpenKeyExW     = modAdvapi32.NewProc("RegOpenKeyExW")
	procRegCloseKey       = modAdvapi32.NewProc("RegCloseKey")
	procRegQueryValueExW  = modAdvapi32.NewProc("RegQueryValueExW")
	procRegSetValueExW    = modAdvapi32.NewProc("RegSetValueExW")
	procRegDeleteValueW   = modAdvapi32.NewProc("RegDeleteValueW")
	procRegCreateKeyExW   = modAdvapi32.NewProc("RegCreateKeyExW")
)

const (
	th32csSnapProcess              = 0x00000002
	processQueryLimitedInformation = 0x1000
	processQueryInformation        = 0x0400
	processVMRead                  = 0x0010
	processTerminate               = 0x0001
	processSuspendResume           = 0x0800

	afInet  = 2
	afInet6 = 23

	tcpTableOwnerPIDAll = 5
	udpTableOwnerPID    = 1
	mibTCPStateListen   = 2

	hkeyCurrentUser  = uintptr(0x80000001)
	hkeyLocalMachine = uintptr(0x80000002)
	keyRead          = 0x20019
	keyWrite         = 0x20006
	regSZ            = 1
	regDWORD         = 4
)

type processEntry32W struct {
	Size              uint32
	Usage             uint32
	ProcessID         uint32
	DefaultHeapID     uintptr
	ModuleID          uint32
	Threads           uint32
	ParentProcessID   uint32
	PriClassBase      int32
	Flags             uint32
	ExeFile           [260]uint16
}

type mibIfRow struct {
	Name          [256]uint16
	Index         uint32
	Type          uint32
	Mtu           uint32
	Speed         uint32
	PhysAddrLen   uint32
	PhysAddr      [8]byte
	AdminStatus   uint32
	OperStatus    uint32
	LastChange    uint32
	InOctets      uint32
	InUcastPkts   uint32
	InNUcastPkts  uint32
	InDiscards    uint32
	InErrors      uint32
	InUnknown     uint32
	OutOctets     uint32
	OutUcastPkts  uint32
	OutNUcastPkts uint32
	OutDiscards   uint32
	OutErrors     uint32
	OutQLen       uint32
	DescrLen      uint32
	Descr         [256]byte
}

func EnableVirtualTerminal() {
	const stdOutputHandle = ^uintptr(10) // -11
	const enableVT = 0x0004
	h, _, _ := procGetStdHandle.Call(stdOutputHandle)
	if h == 0 || h == ^uintptr(0) {
		return
	}
	var mode uint32
	r, _, _ := procGetConsoleMode.Call(h, uintptr(unsafe.Pointer(&mode)))
	if r != 0 {
		_, _, _ = procSetConsoleMode.Call(h, uintptr(mode|enableVT))
	}
}

func CollectProcesses() map[int32]ProcessEntry {
	result := map[int32]ProcessEntry{}
	snap, _, _ := procCreateToolhelp32Snapshot.Call(th32csSnapProcess, 0)
	if snap == 0 || snap == ^uintptr(0) {
		return result
	}
	defer procCloseHandle.Call(snap)

	now := time.Now()
	procCacheMu.Lock()
	prevCache := procCache
	procCacheMu.Unlock()
	nextCache := make(map[int32]cachedProcessEntry, len(prevCache)+32)

	var pe processEntry32W
	pe.Size = uint32(unsafe.Sizeof(pe))
	r, _, _ := procProcess32FirstW.Call(snap, uintptr(unsafe.Pointer(&pe)))
	for r != 0 {
		pid := int32(pe.ProcessID)
		ppid := int32(pe.ParentProcessID)
		exeName := syscall.UTF16ToString(pe.ExeFile[:])
		if pid > 0 {
			exeLower := strings.ToLower(exeName)
			if prev, ok := prevCache[pid]; ok && prev.ppid == ppid && prev.exeLower == exeLower && now.Sub(prev.cachedAt) < 60*time.Second {
				result[pid] = prev.entry
				nextCache[pid] = prev
			} else {
				exePath := queryProcessImagePath(uint32(pid))
				cmdLine := queryProcessCommandLine(uint32(pid))
				if cmdLine == "" {
					cmdLine = exePath
				}
				if cmdLine == "" {
					cmdLine = exeName
				}
				base := exeLower
				if base == "" && exePath != "" {
					base = strings.ToLower(filepath.Base(exePath))
				}
				entry := ProcessEntry{
					PID:                pid,
					PPID:               ppid,
					Args:               cmdLine,
					ExecutablePath:     exePath,
					ExecutableBasename: base,
				}
				result[pid] = entry
				nextCache[pid] = cachedProcessEntry{
					ppid:     ppid,
					exeLower: exeLower,
					cachedAt: now,
					entry:    entry,
				}
			}
		}
		pe.Size = uint32(unsafe.Sizeof(pe))
		r, _, _ = procProcess32NextW.Call(snap, uintptr(unsafe.Pointer(&pe)))
	}

	procCacheMu.Lock()
	procCache = nextCache
	procCacheMu.Unlock()
	return result
}

func queryProcessImagePath(pid uint32) string {
	h, _, _ := procOpenProcess.Call(processQueryLimitedInformation, 0, uintptr(pid))
	if h == 0 {
		return ""
	}
	defer procCloseHandle.Call(h)

	buf := make([]uint16, 1024)
	sz := uint32(len(buf))
	r, _, _ := procQueryFullProcessImageNameW.Call(h, 0, uintptr(unsafe.Pointer(&buf[0])), uintptr(unsafe.Pointer(&sz)))
	if r == 0 || sz == 0 {
		return ""
	}
	return syscall.UTF16ToString(buf[:sz])
}

func queryProcessCommandLine(pid uint32) string {
	if unsafe.Sizeof(uintptr(0)) != 8 {
		return ""
	}
	h, _, _ := procOpenProcess.Call(processQueryInformation|processVMRead, 0, uintptr(pid))
	if h == 0 {
		return ""
	}
	defer procCloseHandle.Call(h)

	// PROCESS_BASIC_INFORMATION (48 bytes on 64-bit: PebBaseAddress at offset 8)
	var pbi [6]uintptr
	var retLen uint32
	status, _, _ := procNtQueryInformationProc.Call(h, 0, uintptr(unsafe.Pointer(&pbi[0])), unsafe.Sizeof(pbi), uintptr(unsafe.Pointer(&retLen)))
	if status != 0 || pbi[1] == 0 {
		return ""
	}
	pebAddr := pbi[1]

	// Read PEB.ProcessParameters (offset 0x20 on 64-bit Windows)
	var procParamsAddr uintptr
	if !readRemoteBytes(h, pebAddr+0x20, (*byte)(unsafe.Pointer(&procParamsAddr)), unsafe.Sizeof(procParamsAddr)) || procParamsAddr == 0 {
		return ""
	}

	// Read RTL_USER_PROCESS_PARAMETERS.CommandLine UNICODE_STRING at offset 0x70
	// UNICODE_STRING (16 bytes on 64-bit): Length uint16, MaximumLength uint16, pad 4, Buffer uintptr
	var uniStr struct {
		Length    uint16
		MaxLength uint16
		Pad       uint32
		Buffer    uintptr
	}
	if !readRemoteBytes(h, procParamsAddr+0x70, (*byte)(unsafe.Pointer(&uniStr)), unsafe.Sizeof(uniStr)) {
		return ""
	}
	if uniStr.Length == 0 || uniStr.Buffer == 0 || uniStr.Length > 16384 {
		return ""
	}

	u16Len := int(uniStr.Length) / 2
	buf := make([]uint16, u16Len)
	if !readRemoteBytes(h, uniStr.Buffer, (*byte)(unsafe.Pointer(&buf[0])), uintptr(u16Len*2)) {
		return ""
	}
	return syscall.UTF16ToString(buf)
}

func readRemoteBytes(hProcess, addr uintptr, dst *byte, size uintptr) bool {
	var read uintptr
	r, _, _ := procReadProcessMemory.Call(hProcess, addr, uintptr(unsafe.Pointer(dst)), size, uintptr(unsafe.Pointer(&read)))
	return r != 0 && read == size
}

func CollectSockets(pids map[int32]bool) []RawSocket {
	if len(pids) == 0 {
		return nil
	}
	var out []RawSocket
	out = append(out, collectTCP4(pids)...)
	out = append(out, collectTCP6(pids)...)
	out = append(out, collectUDP4(pids)...)
	out = append(out, collectUDP6(pids)...)
	return out
}

func collectTCP4(pids map[int32]bool) []RawSocket {
	buf := queryExtendedTable(procGetExtendedTcpTable, afInet, tcpTableOwnerPIDAll)
	if len(buf) < 4 {
		return nil
	}
	count := int(binary.LittleEndian.Uint32(buf[0:4]))
	const rowSize = 24
	if 4+count*rowSize > len(buf) {
		count = (len(buf) - 4) / rowSize
	}
	var out []RawSocket
	for i := 0; i < count; i++ {
		off := 4 + i*rowSize
		row := buf[off : off+rowSize]
		pid := int32(binary.LittleEndian.Uint32(row[20:24]))
		if pids != nil && !pids[pid] {
			continue
		}
		state := tcpStateName(binary.LittleEndian.Uint32(row[0:4]))
		localIP := ipv4FromBytes(row[4:8])
		localPort := int(binary.BigEndian.Uint16(row[8:10]))
		remoteIP := ipv4FromBytes(row[12:16])
		remotePort := int(binary.BigEndian.Uint16(row[16:18]))
		out = append(out, RawSocket{
			PID: pid, Proto: "TCP", LocalIP: localIP, LocalPort: localPort,
			RemoteIP: remoteIP, RemotePort: remotePort, State: state,
		})
	}
	return out
}

func collectTCP6(pids map[int32]bool) []RawSocket {
	buf := queryExtendedTable(procGetExtendedTcpTable, afInet6, tcpTableOwnerPIDAll)
	if len(buf) < 4 {
		return nil
	}
	count := int(binary.LittleEndian.Uint32(buf[0:4]))
	const rowSize = 56
	if 4+count*rowSize > len(buf) {
		count = (len(buf) - 4) / rowSize
	}
	var out []RawSocket
	for i := 0; i < count; i++ {
		off := 4 + i*rowSize
		row := buf[off : off+rowSize]
		pid := int32(binary.LittleEndian.Uint32(row[52:56]))
		if pids != nil && !pids[pid] {
			continue
		}
		localIP := net.IP(row[0:16]).String()
		localPort := int(binary.BigEndian.Uint16(row[20:22]))
		remoteIP := net.IP(row[24:40]).String()
		remotePort := int(binary.BigEndian.Uint16(row[44:46]))
		state := tcpStateName(binary.LittleEndian.Uint32(row[48:52]))
		out = append(out, RawSocket{
			PID: pid, Proto: "TCP", LocalIP: localIP, LocalPort: localPort,
			RemoteIP: remoteIP, RemotePort: remotePort, State: state,
		})
	}
	return out
}

func collectUDP4(pids map[int32]bool) []RawSocket {
	buf := queryExtendedTable(procGetExtendedUdpTable, afInet, udpTableOwnerPID)
	if len(buf) < 4 {
		return nil
	}
	count := int(binary.LittleEndian.Uint32(buf[0:4]))
	const rowSize = 12
	if 4+count*rowSize > len(buf) {
		count = (len(buf) - 4) / rowSize
	}
	var out []RawSocket
	for i := 0; i < count; i++ {
		off := 4 + i*rowSize
		row := buf[off : off+rowSize]
		pid := int32(binary.LittleEndian.Uint32(row[8:12]))
		if pids != nil && !pids[pid] {
			continue
		}
		localIP := ipv4FromBytes(row[0:4])
		localPort := int(binary.BigEndian.Uint16(row[4:6]))
		out = append(out, RawSocket{
			PID: pid, Proto: "UDP", LocalIP: localIP, LocalPort: localPort,
			RemoteIP: "0.0.0.0", RemotePort: 0, State: "UDP",
		})
	}
	return out
}

func collectUDP6(pids map[int32]bool) []RawSocket {
	buf := queryExtendedTable(procGetExtendedUdpTable, afInet6, udpTableOwnerPID)
	if len(buf) < 4 {
		return nil
	}
	count := int(binary.LittleEndian.Uint32(buf[0:4]))
	const rowSize = 28
	if 4+count*rowSize > len(buf) {
		count = (len(buf) - 4) / rowSize
	}
	var out []RawSocket
	for i := 0; i < count; i++ {
		off := 4 + i*rowSize
		row := buf[off : off+rowSize]
		pid := int32(binary.LittleEndian.Uint32(row[24:28]))
		if pids != nil && !pids[pid] {
			continue
		}
		localIP := net.IP(row[0:16]).String()
		localPort := int(binary.BigEndian.Uint16(row[20:22]))
		out = append(out, RawSocket{
			PID: pid, Proto: "UDP", LocalIP: localIP, LocalPort: localPort,
			RemoteIP: "::", RemotePort: 0, State: "UDP",
		})
	}
	return out
}

func queryExtendedTable(proc *syscall.LazyProc, af, tableClass uintptr) []byte {
	var size uint32
	_, _, _ = proc.Call(0, uintptr(unsafe.Pointer(&size)), 0, af, tableClass, 0)
	if size == 0 {
		return nil
	}
	size += 4096
	buf := make([]byte, size)
	ret, _, _ := proc.Call(uintptr(unsafe.Pointer(&buf[0])), uintptr(unsafe.Pointer(&size)), 0, af, tableClass, 0)
	if ret == 122 { // ERROR_INSUFFICIENT_BUFFER
		buf = make([]byte, size+8192)
		ret, _, _ = proc.Call(uintptr(unsafe.Pointer(&buf[0])), uintptr(unsafe.Pointer(&size)), 0, af, tableClass, 0)
	}
	if ret != 0 {
		return nil
	}
	return buf[:size]
}

func ipv4FromBytes(b []byte) string {
	return fmt.Sprintf("%d.%d.%d.%d", b[0], b[1], b[2], b[3])
}

func tcpStateName(s uint32) string {
	switch s {
	case 1:
		return "CLOSED"
	case 2:
		return "LISTEN"
	case 3:
		return "SYN_SENT"
	case 4:
		return "SYN_RCVD"
	case 5:
		return "ESTABLISHED"
	case 6:
		return "FIN_WAIT1"
	case 7:
		return "FIN_WAIT2"
	case 8:
		return "CLOSE_WAIT"
	case 9:
		return "CLOSING"
	case 10:
		return "LAST_ACK"
	case 11:
		return "TIME_WAIT"
	case 12:
		return "DELETE_TCB"
	default:
		return "TCP"
	}
}

func IdentifyListener(port int) (name string, appPath string, ok bool) {
	if port <= 0 || port > 65535 {
		return "", "", false
	}
	now := time.Now()
	listenerCacheMu.Lock()
	if cached, hit := listenerCache[port]; hit && cached.expiresAt.After(now) {
		listenerCacheMu.Unlock()
		return cached.name, cached.appPath, cached.found
	}
	listenerCacheMu.Unlock()

	check := func(buf []byte, rowSize, portOff, stateOff, pidOff int) (int32, bool) {
		if len(buf) < 4 {
			return 0, false
		}
		count := int(binary.LittleEndian.Uint32(buf[0:4]))
		if 4+count*rowSize > len(buf) {
			count = (len(buf) - 4) / rowSize
		}
		for i := 0; i < count; i++ {
			row := buf[4+i*rowSize : 4+(i+1)*rowSize]
			state := binary.LittleEndian.Uint32(row[stateOff : stateOff+4])
			if state != mibTCPStateListen {
				continue
			}
			lPort := int(binary.BigEndian.Uint16(row[portOff : portOff+2]))
			if lPort == port {
				pid := int32(binary.LittleEndian.Uint32(row[pidOff : pidOff+4]))
				return pid, true
			}
		}
		return 0, false
	}

	var pid int32
	var found bool
	if buf4 := queryExtendedTable(procGetExtendedTcpTable, afInet, tcpTableOwnerPIDAll); len(buf4) > 0 {
		pid, found = check(buf4, 24, 8, 0, 20)
	}
	if !found {
		if buf6 := queryExtendedTable(procGetExtendedTcpTable, afInet6, tcpTableOwnerPIDAll); len(buf6) > 0 {
			pid, found = check(buf6, 56, 20, 48, 52)
		}
	}
	if !found || pid <= 0 {
		listenerCacheMu.Lock()
		listenerCache[port] = cachedListenerEntry{expiresAt: now.Add(5 * time.Second)}
		listenerCacheMu.Unlock()
		return "", "", false
	}
	exePath := queryProcessImagePath(uint32(pid))
	cmdLine := queryProcessCommandLine(uint32(pid))
	hint := exePath
	if hint == "" {
		hint = cmdLine
	}
	if hint == "" {
		// 以 SYSTEM 身份运行的服务（如 Clash Verge 服务模式的 verge-mihomo.exe）可能打不开进程句柄，
		// 进程快照里的可执行文件名不需要句柄也能拿到。
		if entry, ok := CollectProcesses()[pid]; ok {
			hint = entry.ExecutableBasename
		}
	}
	if hint == "" {
		hint = fmt.Sprintf("pid-%d", pid)
	}
	canon := CanonicalProxyName(hint)
	if exePath == "" {
		if p, foundPath := ResolveProxyAppPath(canon); foundPath {
			exePath = p
		}
	}
	listenerCacheMu.Lock()
	listenerCache[port] = cachedListenerEntry{
		name:      canon,
		appPath:   exePath,
		found:     true,
		expiresAt: now.Add(30 * time.Second),
	}
	listenerCacheMu.Unlock()
	return canon, exePath, true
}

func ReadSystemProxy() SystemProxyInfo {
	var info SystemProxyInfo
	var hKey uintptr
	subKey, _ := syscall.UTF16PtrFromString(`Software\Microsoft\Windows\CurrentVersion\Internet Settings`)
	ret, _, _ := procRegOpenKeyExW.Call(hkeyCurrentUser, uintptr(unsafe.Pointer(subKey)), 0, keyRead, uintptr(unsafe.Pointer(&hKey)))
	if ret != 0 {
		return info
	}
	defer procRegCloseKey.Call(hKey)

	if en, ok := regQueryDWORD(hKey, "ProxyEnable"); ok {
		info.Enabled = en != 0
	}
	if !info.Enabled {
		return info
	}
	server, ok := regQueryString(hKey, "ProxyServer")
	if !ok || strings.TrimSpace(server) == "" {
		return info
	}
	parseWindowsProxyServer(server, &info)
	return info
}

func parseWindowsProxyServer(raw string, info *SystemProxyInfo) {
	s := strings.TrimSpace(raw)
	if !strings.Contains(s, "=") {
		h, p := splitHostPortDefault(s)
		if p > 0 {
			info.HTTPHost = h
			info.HTTPPort = p
		}
		return
	}
	for _, part := range strings.Split(s, ";") {
		kv := strings.SplitN(strings.TrimSpace(part), "=", 2)
		if len(kv) != 2 {
			continue
		}
		proto := strings.ToLower(strings.TrimSpace(kv[0]))
		h, p := splitHostPortDefault(kv[1])
		if p <= 0 {
			continue
		}
		switch proto {
		case "http":
			info.HTTPHost = h
			info.HTTPPort = p
		case "https":
			if info.HTTPPort == 0 {
				info.HTTPHost = h
				info.HTTPPort = p
			}
		case "socks":
			info.SOCKSHost = h
			info.SOCKSPort = p
		}
	}
}

func splitHostPortDefault(val string) (string, int) {
	v := strings.TrimSpace(val)
	v = strings.TrimPrefix(v, "http://")
	v = strings.TrimPrefix(v, "https://")
	v = strings.TrimPrefix(v, "socks5://")
	v = strings.TrimPrefix(v, "socks://")
	host, portStr, err := net.SplitHostPort(v)
	if err == nil {
		p, err2 := strconv.Atoi(portStr)
		if err2 == nil && p > 0 {
			if host == "" {
				host = "127.0.0.1"
			}
			return host, p
		}
	}
	idx := strings.LastIndex(v, ":")
	if idx > 0 {
		p, err2 := strconv.Atoi(v[idx+1:])
		if err2 == nil && p > 0 {
			return v[:idx], p
		}
	}
	return "", 0
}

func CollectTunnels(health *models.TunnelHealth) {
	ifaces, err := net.Interfaces()
	if err != nil {
		return
	}

	// 系统去公网会走哪张网卡：用几个公网地址问 GetBestInterface。
	// Clash / Mihomo TUN 的 0/1 + 128/1 拆分路由、全局 VPN 都会让这里返回隧道网卡。
	bestIfIndexes := map[uint32]bool{}
	for _, probe := range [][4]byte{{8, 8, 8, 8}, {1, 1, 1, 1}, {208, 67, 222, 222}} {
		var idx uint32
		// IPAddr 参数要求网络字节序：内存里依次是 a.b.c.d
		dw := uint32(probe[0]) | uint32(probe[1])<<8 | uint32(probe[2])<<16 | uint32(probe[3])<<24
		if r, _, _ := procGetBestInterface.Call(uintptr(dw), uintptr(unsafe.Pointer(&idx))); r == 0 && idx != 0 {
			bestIfIndexes[idx] = true
		}
	}

	ifDescrByIndex := map[uint32]string{}
	ifTypeByIndex := map[uint32]uint32{}
	for _, row := range readIfRows() {
		if row.DescrLen > 0 && int(row.DescrLen) <= len(row.Descr) {
			descr := strings.TrimRight(string(row.Descr[:row.DescrLen]), "\x00")
			ifDescrByIndex[row.Index] = descr
		}
		ifTypeByIndex[row.Index] = row.Type
	}

	if health.ShadowrocketIPs == nil {
		health.ShadowrocketIPs = map[string]bool{}
	}
	if health.ATrustIPs == nil {
		health.ATrustIPs = map[string]bool{}
	}
	if health.TailscaleIPs == nil {
		health.TailscaleIPs = map[string]bool{}
	}
	if health.LocalIPRoles == nil {
		health.LocalIPRoles = map[string]models.InterfaceRole{}
	}

	var tunnels []models.TunnelInfo
	for _, iface := range ifaces {
		if iface.Flags&net.FlagUp == 0 || iface.Flags&net.FlagLoopback != 0 {
			continue
		}
		addrs, err := iface.Addrs()
		if err != nil || len(addrs) == 0 {
			continue
		}

		var v4s []string
		var subnets []models.IPv4Subnet
		allIPSet := map[string]bool{}
		for _, a := range addrs {
			ipNet, ok := a.(*net.IPNet)
			if !ok || ipNet.IP == nil {
				continue
			}
			ipStr := classifier.StripIPv6Scope(ipNet.IP.String())
			if strings.HasPrefix(strings.ToLower(ipStr), "fe80:") {
				continue
			}
			allIPSet[ipStr] = true
			if v4 := ipNet.IP.To4(); v4 != nil {
				v4s = append(v4s, v4.String())
				if ones, bits := ipNet.Mask.Size(); bits == 32 {
					if n, ok := classifier.ParseIPv4(v4.String()); ok {
						subnets = append(subnets, models.IPv4Subnet{Network: n, PrefixLen: ones})
					}
				}
			}
		}
		if len(v4s) == 0 {
			continue
		}

		descr := strings.ToLower(ifDescrByIndex[uint32(iface.Index)] + " " + iface.Name)
		isVirtual := strings.Contains(descr, "wintun") ||
			strings.Contains(descr, "tun") ||
			strings.Contains(descr, "tap") ||
			strings.Contains(descr, "clash") ||
			strings.Contains(descr, "mihomo") ||
			strings.Contains(descr, "flclash") ||
			strings.Contains(descr, "sing-box") ||
			strings.Contains(descr, "singbox") ||
			strings.Contains(descr, "hiddify") ||
			strings.Contains(descr, "nekobox") ||
			strings.Contains(descr, "v2ray") ||
			strings.Contains(descr, "wireguard") ||
			strings.Contains(descr, "tailscale") ||
			strings.Contains(descr, "surflare") ||
			strings.Contains(descr, "crown") ||
			strings.Contains(descr, "surfshark") ||
			strings.Contains(descr, "mullvad") ||
			strings.Contains(descr, "nord") ||
			strings.Contains(descr, "expressvpn") ||
			strings.Contains(descr, "vpn") ||
			strings.Contains(descr, "meta") ||
			ifTypeByIndex[uint32(iface.Index)] == 131 // IF_TYPE_TUNNEL

		isTailscale := strings.Contains(descr, "tailscale")
		if !isTailscale {
			for _, ip := range v4s {
				if classifier.IsTailscaleCGNAT(ip) {
					isTailscale = true
					break
				}
			}
		}

		isFakeIP := false
		for _, ip := range v4s {
			if classifier.IsFakeIP28(ip) || classifier.IsFakeIP198(ip) {
				isFakeIP = true
				break
			}
		}

		isDefaultRoute := bestIfIndexes[uint32(iface.Index)]

		// 网卡角色由路由决定：接管公网出口的隧道是 TUN，其余隧道是内网，物理网卡去公网就是直连。
		var role models.InterfaceRole
		switch {
		case isTailscale:
			role = models.RoleMesh
		case isFakeIP || (isDefaultRoute && isVirtual):
			role = models.RoleFullTunnel
		case isVirtual:
			role = models.RoleSplitTunnel
		default:
			role = models.RolePhysical
		}
		for ip := range allIPSet {
			health.LocalIPRoles[ip] = role
		}
		if role == models.RolePhysical {
			health.LocalSubnets = append(health.LocalSubnets, subnets...)
			continue
		}

		var ips []string
		for ip := range allIPSet {
			ips = append(ips, ip)
		}
		sort.Strings(ips)

		if isTailscale {
			health.TailscaleTunnelUp = true
			if health.TailscaleIface == "" {
				health.TailscaleIface = iface.Name
			}
			for ip := range allIPSet {
				health.TailscaleIPs[ip] = true
			}
			tunnels = append(tunnels, models.TunnelInfo{
				Interface: iface.Name,
				Label:     "TS",
				IPs:       ips,
			})
		} else if isFakeIP || (isDefaultRoute && isVirtual) {
			health.ShadowrocketTunnelUp = true
			if health.ShadowrocketIface == "" {
				health.ShadowrocketIface = iface.Name
			}
			for ip := range allIPSet {
				health.ShadowrocketIPs[ip] = true
			}
			lbl := "VPN"
			if isFakeIP {
				lbl = "TUN"
			}
			tunnels = append(tunnels, models.TunnelInfo{
				Interface: iface.Name,
				Label:     lbl,
				IPs:       ips,
			})
		} else {
			isPrivate := false
			for _, ip := range v4s {
				if classifier.IsPrivateOrATrustRange(ip) {
					isPrivate = true
					break
				}
			}
			if isPrivate {
				health.ATrustTunnelUp = true
				if health.ATrustIface == "" {
					health.ATrustIface = iface.Name
				}
				for ip := range allIPSet {
					health.ATrustIPs[ip] = true
				}
				tunnels = append(tunnels, models.TunnelInfo{
					Interface: iface.Name,
					Label:     "内网",
					IPs:       ips,
				})
			}
		}
	}

	sort.Slice(tunnels, func(i, j int) bool {
		return tunnels[i].Interface < tunnels[j].Interface
	})
	health.ActiveTunnels = tunnels
}

func readIfRows() []mibIfRow {
	var size uint32
	_, _, _ = procGetIfTable.Call(0, uintptr(unsafe.Pointer(&size)), 0)
	if size < 4 {
		return nil
	}
	buf := make([]byte, size+4096)
	ret, _, _ := procGetIfTable.Call(uintptr(unsafe.Pointer(&buf[0])), uintptr(unsafe.Pointer(&size)), 0)
	if ret != 0 || size < 4 {
		return nil
	}
	count := int(binary.LittleEndian.Uint32(buf[0:4]))
	rowSize := int(unsafe.Sizeof(mibIfRow{}))
	if 4+count*rowSize > len(buf) {
		count = (len(buf) - 4) / rowSize
	}
	rows := make([]mibIfRow, 0, count)
	for i := 0; i < count; i++ {
		var r mibIfRow
		copy((*[unsafe.Sizeof(mibIfRow{})]byte)(unsafe.Pointer(&r))[:], buf[4+i*rowSize:4+(i+1)*rowSize])
		rows = append(rows, r)
	}
	return rows
}

func CollectInterfaceBytes() InterfaceBytes {
	var total InterfaceBytes
	for _, r := range readIfRows() {
		if r.Type == 24 { // IF_TYPE_SOFTWARE_LOOPBACK
			continue
		}
		if r.OperStatus < 4 { // not operational
			continue
		}
		total.BytesIn += uint64(r.InOctets)
		total.BytesOut += uint64(r.OutOctets)
	}
	return total
}

func FreezeProcesses(pids []int32) []int32 {
	self := int32(os.Getpid())
	var affected []int32
	for _, pid := range pids {
		if pid <= 4 || pid == self {
			continue
		}
		h, _, _ := procOpenProcess.Call(processSuspendResume, 0, uintptr(pid))
		if h == 0 {
			continue
		}
		status, _, _ := procNtSuspendProcess.Call(h)
		procCloseHandle.Call(h)
		if status == 0 {
			affected = append(affected, pid)
		}
	}
	return affected
}

func ResumeProcesses(pids []int32) []int32 {
	self := int32(os.Getpid())
	var affected []int32
	for _, pid := range pids {
		if pid <= 4 || pid == self {
			continue
		}
		h, _, _ := procOpenProcess.Call(processSuspendResume, 0, uintptr(pid))
		if h == 0 {
			continue
		}
		status, _, _ := procNtResumeProcess.Call(h)
		procCloseHandle.Call(h)
		if status == 0 {
			affected = append(affected, pid)
		}
	}
	return affected
}

func TerminateProcesses(pids []int32) []int32 {
	self := int32(os.Getpid())
	var affected []int32
	for _, pid := range pids {
		if pid <= 4 || pid == self {
			continue
		}
		h, _, _ := procOpenProcess.Call(processTerminate, 0, uintptr(pid))
		if h == 0 {
			continue
		}
		r, _, _ := procTerminateProcess.Call(h, 1)
		procCloseHandle.Call(h)
		if r != 0 {
			affected = append(affected, pid)
		}
	}
	return affected
}

// IsProcessSuspended checks Windows SYSTEM_PROCESS_INFORMATION thread states for PID.
func IsProcessSuspended(pid int32) bool {
	if unsafe.Sizeof(uintptr(0)) != 8 {
		return false
	}
	const systemProcessInformation = 5
	bufSize := uint32(256 * 1024)
	var buf []byte
	for attempt := 0; attempt < 4; attempt++ {
		buf = make([]byte, bufSize)
		var retLen uint32
		st, _, _ := procNtQuerySystemInfo.Call(systemProcessInformation, uintptr(unsafe.Pointer(&buf[0])), uintptr(bufSize), uintptr(unsafe.Pointer(&retLen)))
		if st == 0 {
			break
		}
		if st == 0xC0000004 { // STATUS_INFO_LENGTH_MISMATCH
			if retLen > bufSize {
				bufSize = retLen + 32768
			} else {
				bufSize *= 2
			}
			continue
		}
		return false
	}
	offset := 0
	for offset+256 <= len(buf) {
		nextEntryOffset := int(binary.LittleEndian.Uint32(buf[offset : offset+4]))
		numThreads := int(binary.LittleEndian.Uint32(buf[offset+4 : offset+8]))
		uniquePID := int32(binary.LittleEndian.Uint64(buf[offset+0x50 : offset+0x58]))
		if uniquePID == pid && numThreads > 0 {
			// SYSTEM_PROCESS_INFORMATION size on 64-bit is 256 (0x100) bytes; SYSTEM_THREAD_INFORMATION is 80 (0x50) bytes.
			// ThreadState at +0x44, WaitReason at +0x48 inside SYSTEM_THREAD_INFORMATION.
			allSuspended := true
			for t := 0; t < numThreads; t++ {
				thOff := offset + 256 + t*80
				if thOff+80 > len(buf) {
					break
				}
				threadState := binary.LittleEndian.Uint32(buf[thOff+0x44 : thOff+0x48])
				waitReason := binary.LittleEndian.Uint32(buf[thOff+0x48 : thOff+0x4C])
				// Waiting (5) with Suspended (5)
				if !(threadState == 5 && waitReason == 5) {
					allSuspended = false
					break
				}
			}
			return allSuspended
		}
		if nextEntryOffset == 0 {
			break
		}
		offset += nextEntryOffset
	}
	return false
}

func CheckFirewall() FirewallInfo {
	profiles := []struct {
		name string
		path string
	}{
		{"专用网络", `SYSTEM\CurrentControlSet\Services\SharedAccess\Parameters\FirewallPolicy\StandardProfile`},
		{"公用网络", `SYSTEM\CurrentControlSet\Services\SharedAccess\Parameters\FirewallPolicy\PublicProfile`},
		{"域网络", `SYSTEM\CurrentControlSet\Services\SharedAccess\Parameters\FirewallPolicy\DomainProfile`},
	}

	enabledCount := 0
	knownCount := 0
	for _, p := range profiles {
		var hKey uintptr
		sub, _ := syscall.UTF16PtrFromString(p.path)
		ret, _, _ := procRegOpenKeyExW.Call(hkeyLocalMachine, uintptr(unsafe.Pointer(sub)), 0, keyRead, uintptr(unsafe.Pointer(&hKey)))
		if ret != 0 {
			continue
		}
		val, ok := regQueryDWORD(hKey, "EnableFirewall")
		procRegCloseKey.Call(hKey)
		if ok {
			knownCount++
			if val != 0 {
				enabledCount++
			}
		}
	}
	if knownCount == 0 {
		return FirewallInfo{Known: false, Enabled: false, Detail: "无法读取 Windows 防火墙策略"}
	}
	if enabledCount == knownCount {
		return FirewallInfo{Known: true, Enabled: true, Detail: "Windows Defender 防火墙已开启，阻止局域网蹭用本地代理端口"}
	}
	return FirewallInfo{
		Known:   true,
		Enabled: false,
		Detail:  fmt.Sprintf("Windows 防火墙部分配置文件未启用（%d/%d 已开启）", enabledCount, knownCount),
	}
}

func ScanInstalledApplications() []models.InstalledAppInfo {
	var dirs []string
	if localAppData := os.Getenv("LOCALAPPDATA"); localAppData != "" {
		dirs = append(dirs, filepath.Join(localAppData, "Programs"), localAppData)
	}
	if pf := os.Getenv("ProgramFiles"); pf != "" {
		dirs = append(dirs, pf)
	}
	if pf86 := os.Getenv("ProgramFiles(x86)"); pf86 != "" {
		dirs = append(dirs, pf86)
	}

	seen := map[string]bool{}
	var results []models.InstalledAppInfo
	skipSubdirs := map[string]bool{
		"windowsapps": true, "common files": true, "internet explorer": true,
		"windows defender": true, "windows mail": true, "windows media player": true,
		"temp": true, "cache": true,
	}

	addExe := func(fullPath string) {
		lower := strings.ToLower(fullPath)
		if seen[lower] {
			return
		}
		base := strings.TrimSuffix(filepath.Base(fullPath), filepath.Ext(fullPath))
		lowBase := strings.ToLower(base)
		if strings.Contains(lowBase, "unins") || strings.Contains(lowBase, "setup") ||
			strings.Contains(lowBase, "updater") || strings.Contains(lowBase, "crash") ||
			lowBase == "ai-netguard" {
			return
		}
		seen[lower] = true
		results = append(results, models.InstalledAppInfo{
			Name:       base,
			BundlePath: fullPath,
		})
	}

	for _, root := range dirs {
		entries, err := os.ReadDir(root)
		if err != nil {
			continue
		}
		for _, e := range entries {
			if e.IsDir() {
				if skipSubdirs[strings.ToLower(e.Name())] {
					continue
				}
				subDir := filepath.Join(root, e.Name())
				subEntries, err := os.ReadDir(subDir)
				if err != nil {
					continue
				}
				for _, se := range subEntries {
					if !se.IsDir() && strings.EqualFold(filepath.Ext(se.Name()), ".exe") {
						addExe(filepath.Join(subDir, se.Name()))
					}
				}
			} else if strings.EqualFold(filepath.Ext(e.Name()), ".exe") {
				addExe(filepath.Join(root, e.Name()))
			}
		}
	}

	sort.Slice(results, func(i, j int) bool {
		return strings.ToLower(results[i].Name) < strings.ToLower(results[j].Name)
	})
	return results
}

func ResolveProxyAppPath(name string) (string, bool) {
	candidatesByKey := map[string][]string{
		"Clash Verge":   {"Clash Verge\\clash-verge.exe", "Clash Verge\\Clash Verge.exe"},
		"Clash Nyanpasu": {"Clash Nyanpasu\\clash-nyanpasu.exe", "Clash Nyanpasu\\Clash Nyanpasu.exe"},
		"FlClash":       {"FlClash\\FlClash.exe"},
		"Mihomo Party":  {"Mihomo Party\\Mihomo Party.exe"},
		"Clash":         {"Clash Verge\\clash-verge.exe", "Clash Nyanpasu\\clash-nyanpasu.exe", "FlClash\\FlClash.exe", "Mihomo Party\\Mihomo Party.exe"},
		"v2rayN":        {"v2rayN\\v2rayN.exe"},
		"Hiddify":       {"Hiddify\\Hiddify.exe"},
		"NekoBox":       {"nekoray\\nekobox.exe", "NekoBox\\nekobox.exe"},
		"sing-box":      {"sing-box\\sing-box.exe"},
		"Surflare":      {"Surflare\\Surflare.exe"},
		"Crown":         {"Crown\\Crown.exe", "Crown\\crown.exe"},
	}
	rels := candidatesByKey[name]
	var roots []string
	if la := os.Getenv("LOCALAPPDATA"); la != "" {
		roots = append(roots, filepath.Join(la, "Programs"), la)
	}
	if pf := os.Getenv("ProgramFiles"); pf != "" {
		roots = append(roots, pf)
	}
	if pf86 := os.Getenv("ProgramFiles(x86)"); pf86 != "" {
		roots = append(roots, pf86)
	}
	for _, root := range roots {
		for _, rel := range rels {
			p := filepath.Join(root, rel)
			if _, err := os.Stat(p); err == nil {
				return p, true
			}
		}
	}
	return "", false
}

func DetectedAnyProxyApp() (name string, path string, ok bool) {
	if name, p, found := FindRunningProxyGUI(CollectProcesses(), func(candidate string) bool {
		_, err := os.Stat(candidate)
		return err == nil
	}); found {
		return name, p, true
	}
	keys := []string{"Clash Verge", "Clash Nyanpasu", "FlClash", "Mihomo Party", "v2rayN", "Hiddify", "NekoBox", "sing-box", "Surflare", "Crown"}
	for _, k := range keys {
		if p, found := ResolveProxyAppPath(k); found {
			return k, p, true
		}
	}
	return "", "", false
}

func IsLaunchAtLoginEnabled() bool {
	var hKey uintptr
	sub, _ := syscall.UTF16PtrFromString(`Software\Microsoft\Windows\CurrentVersion\Run`)
	ret, _, _ := procRegOpenKeyExW.Call(hkeyCurrentUser, uintptr(unsafe.Pointer(sub)), 0, keyRead, uintptr(unsafe.Pointer(&hKey)))
	if ret != 0 {
		return false
	}
	defer procRegCloseKey.Call(hKey)
	val, ok := regQueryString(hKey, "AINetGuard")
	return ok && strings.TrimSpace(val) != ""
}

func SetLaunchAtLogin(enabled bool) error {
	var hKey uintptr
	sub, _ := syscall.UTF16PtrFromString(`Software\Microsoft\Windows\CurrentVersion\Run`)
	ret, _, _ := procRegCreateKeyExW.Call(hkeyCurrentUser, uintptr(unsafe.Pointer(sub)), 0, 0, 0, keyWrite, 0, uintptr(unsafe.Pointer(&hKey)), 0)
	if ret != 0 {
		return fmt.Errorf("打开开机启动注册表失败 (code=%d)", ret)
	}
	defer procRegCloseKey.Call(hKey)

	valName, _ := syscall.UTF16PtrFromString("AINetGuard")
	if !enabled {
		_, _, _ = procRegDeleteValueW.Call(hKey, uintptr(unsafe.Pointer(valName)))
		return nil
	}
	exe, err := os.Executable()
	if err != nil {
		return err
	}
	cmdUTF16, _ := syscall.UTF16FromString(fmt.Sprintf(`"%s" --minimized`, exe))
	ret2, _, _ := procRegSetValueExW.Call(hKey, uintptr(unsafe.Pointer(valName)), 0, regSZ, uintptr(unsafe.Pointer(&cmdUTF16[0])), uintptr(len(cmdUTF16)*2))
	if ret2 != 0 {
		return fmt.Errorf("写入开机启动注册表失败 (code=%d)", ret2)
	}
	return nil
}

func SafeLaunchApp(exePath, proxyHost string, proxyPort int) error {
	return SafeLaunchAppWithScheme(exePath, "socks5", proxyHost, proxyPort)
}

func SafeLaunchAppWithScheme(exePath, scheme, proxyHost string, proxyPort int) error {
	if strings.TrimSpace(exePath) == "" {
		return fmt.Errorf("未设置应用可执行文件路径")
	}
	if strings.TrimSpace(scheme) == "" {
		scheme = "socks5"
	}
	base := strings.ToLower(filepath.Base(exePath))
	procs := CollectProcesses()
	var toKill []int32
	for pid, entry := range procs {
		if entry.ExecutableBasename == base || strings.EqualFold(entry.ExecutablePath, exePath) {
			toKill = append(toKill, pid)
		}
	}
	if len(toKill) > 0 {
		TerminateProcesses(toKill)
	}
	cmd := exec.Command(
		exePath,
		fmt.Sprintf("--proxy-server=%s://%s:%d", scheme, proxyHost, proxyPort),
		fmt.Sprintf("--host-resolver-rules=MAP * ~NOTFOUND , EXCLUDE %s", proxyHost),
	)
	return cmd.Start()
}

func OpenBrowser(url string) {
	_ = exec.Command("rundll32", "url.dll,FileProtocolHandler", url).Start()
}

func StarGitHubRepo(owner, repo string) bool {
	ghPath, err := exec.LookPath("gh")
	if err != nil || strings.TrimSpace(ghPath) == "" {
		return false
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, ghPath, "api", "-X", "PUT", fmt.Sprintf("/user/starred/%s/%s", owner, repo))
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true}
	return cmd.Run() == nil
}

// OpenAppWindowOrBrowser 当 WebView2 不可用时，优先用 Edge/Chrome --app 模式打开无地址栏窗口，否则回退默认浏览器。
func OpenAppWindowOrBrowser(url string) {
	candidates := []string{
		filepath.Join(os.Getenv("ProgramFiles(x86)"), "Microsoft", "Edge", "Application", "msedge.exe"),
		filepath.Join(os.Getenv("ProgramFiles"), "Microsoft", "Edge", "Application", "msedge.exe"),
		filepath.Join(os.Getenv("ProgramFiles"), "Google", "Chrome", "Application", "chrome.exe"),
		filepath.Join(os.Getenv("ProgramFiles(x86)"), "Google", "Chrome", "Application", "chrome.exe"),
		filepath.Join(os.Getenv("LOCALAPPDATA"), "Google", "Chrome", "Application", "chrome.exe"),
	}
	for _, p := range candidates {
		if p != "" {
			if _, err := os.Stat(p); err == nil {
				if err := exec.Command(p, "--app="+url, "--window-size=1180,780").Start(); err == nil {
					return
				}
			}
		}
	}
	OpenBrowser(url)
}

func OpenSystemProxySettings() {
	_ = exec.Command("cmd", "/C", "start", "", "ms-settings:network-proxy").Start()
}

func OpenSystemNetworkSettings() {
	_ = exec.Command("cmd", "/C", "start", "", "ms-settings:network").Start()
}

func OpenSystemDateTimeSettings() {
	_ = exec.Command("cmd", "/C", "start", "", "ms-settings:dateandtime").Start()
}

func OpenFirewallSettings() {
	_ = exec.Command("cmd", "/C", "start", "", "windowsdefender://network").Start()
}

func LaunchPath(p string) error {
	if strings.TrimSpace(p) == "" {
		return fmt.Errorf("应用路径为空")
	}
	cmd := exec.Command(p)
	cmd.Dir = filepath.Dir(p)
	return cmd.Start()
}

func regQueryDWORD(hKey uintptr, name string) (uint32, bool) {
	valName, _ := syscall.UTF16PtrFromString(name)
	var typ uint32
	var data uint32
	dataLen := uint32(4)
	ret, _, _ := procRegQueryValueExW.Call(hKey, uintptr(unsafe.Pointer(valName)), 0, uintptr(unsafe.Pointer(&typ)), uintptr(unsafe.Pointer(&data)), uintptr(unsafe.Pointer(&dataLen)))
	if ret != 0 || typ != regDWORD {
		return 0, false
	}
	return data, true
}

func regQueryString(hKey uintptr, name string) (string, bool) {
	valName, _ := syscall.UTF16PtrFromString(name)
	var typ uint32
	var dataLen uint32
	ret, _, _ := procRegQueryValueExW.Call(hKey, uintptr(unsafe.Pointer(valName)), 0, uintptr(unsafe.Pointer(&typ)), 0, uintptr(unsafe.Pointer(&dataLen)))
	if ret != 0 || dataLen == 0 {
		return "", false
	}
	buf := make([]uint16, dataLen/2+2)
	ret2, _, _ := procRegQueryValueExW.Call(hKey, uintptr(unsafe.Pointer(valName)), 0, uintptr(unsafe.Pointer(&typ)), uintptr(unsafe.Pointer(&buf[0])), uintptr(unsafe.Pointer(&dataLen)))
	if ret2 != 0 {
		return "", false
	}
	return syscall.UTF16ToString(buf), true
}
