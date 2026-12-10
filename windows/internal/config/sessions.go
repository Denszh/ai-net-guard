package config

import (
	"bufio"
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/Denszh/ai-net-guard/windows/internal/models"
)

// Session logs are append-only journals. The old scanner read every recent
// .jsonl whole on every 15 s poll; this one keeps a per-file offset and
// fingerprint so:
//   - an unchanged file costs one stat and zero reads;
//   - an append-only file is read from its saved offset;
//   - a truncated/rewritten file falls back to a full parse.
const (
	sessionParserVersion   = 1
	sessionIndexSchema     = 1
	sessionMaxFiles        = 200
	sessionMaxBytesPerScan = int64(128 << 20)
	sessionMaxFullRead     = int64(256 << 20)
	sessionMaxTailRead     = int64(64 << 20)
	sessionHeadBytes       = 256
	sessionSampleBytes     = 4096
	sessionSamplePoints    = 5
	sessionMaxPending      = 8 << 20
	sessionPathCacheTTL    = 60 * time.Second
	sessionPersistInterval = 60 * time.Second
	AISessionScanInterval  = 60 * time.Second
)

var (
	sessionUsageNeedle     = []byte(`"usage"`)
	sessionLastUsageNeedle = []byte("last_token_usage")
)

type sessionDayUsage struct {
	Turns  int `json:"turns"`
	Input  int `json:"input"`
	Output int `json:"output"`
	Cache  int `json:"cache"`
}

type sessionFileState struct {
	Size          int64
	MtimeNs       int64
	HeadHash      uint64
	SampleHashes  []uint64
	Offset        int64
	Pending       []byte
	Days          map[string]sessionDayUsage
	LastModel     string
	LastModelAt   time.Time
	ParserVersion int
	Complete      bool
	LastSeen      time.Time
}

// SessionScanDebug is the per-scan accounting surfaced by benchmarks/tests.
type SessionScanDebug struct {
	Files       int
	Skipped     int
	ReadFiles   int
	BytesRead   int64
	ParsedLines int
	Elapsed     time.Duration
	BudgetHit   bool
}

type sessionLogIndex struct {
	mu          sync.Mutex
	scanning    bool
	loaded      bool
	files       map[string]*sessionFileState
	lastSummary models.AISessionSummary
	debug       SessionScanDebug

	cachedPaths   []string
	cachedRoots   string
	cachedPathsAt time.Time
	lastPersistAt time.Time
	cursor        int
}

var sessionIndex = &sessionLogIndex{files: map[string]*sessionFileState{}}

// ScanAISessions returns the Claude Code / Codex usage summary for the last
// seven days.
func ScanAISessions() models.AISessionSummary {
	return sessionIndex.scan(defaultSessionRoots(), time.Now(), false, true, true)
}

// LastSessionScanDebug exposes the latest scan's accounting.
func LastSessionScanDebug() SessionScanDebug {
	sessionIndex.mu.Lock()
	defer sessionIndex.mu.Unlock()
	return sessionIndex.debug
}

// ResetSessionIndexForTests drops all cached state.
func ResetSessionIndexForTests() {
	sessionIndex.reset()
}

func defaultSessionRoots() []string {
	home, err := os.UserHomeDir()
	if err != nil || home == "" {
		return nil
	}
	return []string{
		filepath.Join(home, ".claude", "projects"),
		filepath.Join(home, ".codex", "sessions"),
	}
}

func (idx *sessionLogIndex) scan(roots []string, now time.Time, forceFull, useCache, persist bool) models.AISessionSummary {
	idx.mu.Lock()
	if idx.scanning {
		summary := idx.lastSummary
		idx.mu.Unlock()
		return summary
	}
	idx.scanning = true
	idx.mu.Unlock()

	defer func() {
		idx.mu.Lock()
		idx.scanning = false
		idx.mu.Unlock()
	}()

	if persist && !idx.loaded {
		idx.loadIndex()
		idx.loaded = true
	}

	started := time.Now()
	localNow := now.In(time.Local)
	startOfToday := time.Date(localNow.Year(), localNow.Month(), localNow.Day(), 0, 0, 0, 0, time.Local)
	sevenDaysAgo := startOfToday.AddDate(0, 0, -6)
	todayKey := startOfToday.Format("2006-01-02")
	weekStartKey := sevenDaysAgo.Format("2006-01-02")

	listed := idx.listFiles(roots, sevenDaysAgo, forceFull)
	debug := SessionScanDebug{Files: len(listed)}
	budget := sessionMaxBytesPerScan

	startIndex := 0
	if len(listed) > 0 {
		startIndex = idx.cursor % len(listed)
	}
	for offset := 0; offset < len(listed); offset++ {
		index := (startIndex + offset) % len(listed)
		entry := listed[index]
		state := idx.files[entry.Path]
		if state == nil || state.ParserVersion != sessionParserVersion {
			state = &sessionFileState{
				Days:          map[string]sessionDayUsage{},
				ParserVersion: sessionParserVersion,
			}
			idx.files[entry.Path] = state
		}
		state.LastSeen = now

		if useCache && !forceFull && state.Complete &&
			state.Size == entry.Size && state.MtimeNs == entry.MtimeNs {
			debug.Skipped++
			continue
		}

		mode := readMode(state, entry, useCache && !forceFull)
		outcome := readSessionFile(entry, state, mode, now, startOfToday, sevenDaysAgo, &budget)
		debug.BytesRead += outcome.BytesRead
		debug.ParsedLines += outcome.ParsedLines
		debug.ReadFiles++
		if outcome.BudgetHit {
			debug.BudgetHit = true
			idx.cursor = (index + 1) % len(listed)
			break
		}
	}
	if !debug.BudgetHit {
		idx.cursor = 0
	}

	idx.prune(now, weekStartKey, listed)
	summary := summarizeSessions(idx.files, listed, todayKey, weekStartKey)
	debug.Elapsed = time.Since(started)

	idx.mu.Lock()
	idx.lastSummary = summary
	idx.debug = debug
	idx.mu.Unlock()

	if persist && (forceFull || time.Since(idx.lastPersistAt) >= sessionPersistInterval) {
		idx.saveIndex()
		idx.lastPersistAt = time.Now()
	}
	return summary
}

type sessionListedFile struct {
	Path    string
	Size    int64
	MtimeNs int64
	Mtime   time.Time
}

func (idx *sessionLogIndex) listFiles(roots []string, sevenDaysAgo time.Time, forceReload bool) []sessionListedFile {
	rootsKey := strings.Join(roots, "|")
	var paths []string
	if !forceReload && idx.cachedRoots == rootsKey && time.Since(idx.cachedPathsAt) < sessionPathCacheTTL {
		paths = idx.cachedPaths
	} else {
		paths = enumerateSessionFiles(roots)
		idx.cachedPaths = paths
		idx.cachedRoots = rootsKey
		idx.cachedPathsAt = time.Now()
	}

	result := make([]sessionListedFile, 0, min(len(paths), sessionMaxFiles))
	for _, path := range paths {
		info, err := os.Stat(path)
		if err != nil || !info.Mode().IsRegular() {
			continue
		}
		if info.ModTime().Before(sevenDaysAgo) {
			continue
		}
		result = append(result, sessionListedFile{
			Path:    path,
			Size:    info.Size(),
			MtimeNs: info.ModTime().UnixNano(),
			Mtime:   info.ModTime(),
		})
	}
	sort.Slice(result, func(i, j int) bool { return result[i].Mtime.After(result[j].Mtime) })
	if len(result) > sessionMaxFiles {
		result = result[:sessionMaxFiles]
	}
	return result
}

func enumerateSessionFiles(roots []string) []string {
	var out []string
	for _, root := range roots {
		if info, err := os.Stat(root); err != nil || !info.IsDir() {
			continue
		}
		_ = filepath.WalkDir(root, func(path string, d os.DirEntry, err error) error {
			if err != nil || d.IsDir() {
				return nil
			}
			if strings.HasSuffix(strings.ToLower(d.Name()), ".jsonl") {
				out = append(out, path)
			}
			return nil
		})
	}
	return out
}

type sessionReadMode int

const (
	readUnchanged sessionReadMode = iota
	readTail
	readFull
	readTailOfLarge
)

func readMode(state *sessionFileState, entry sessionListedFile, useCache bool) sessionReadMode {
	if !useCache {
		return readFull
	}
	if state.Size <= 0 {
		if entry.Size > sessionMaxFullRead {
			return readTailOfLarge
		}
		return readFull
	}
	if entry.Size < state.Size || state.Offset > entry.Size || state.Offset < 0 {
		return readFull
	}
	if !state.Complete {
		if state.Offset > 0 && fingerprintMatches(entry.Path, state) {
			return readTail
		}
		if entry.Size > sessionMaxFullRead {
			return readTailOfLarge
		}
		return readFull
	}
	if entry.Size == state.Size {
		if entry.MtimeNs == state.MtimeNs {
			return readUnchanged
		}
		if fingerprintMatches(entry.Path, state) {
			return readUnchanged
		}
		return readFull
	}
	if fingerprintMatches(entry.Path, state) {
		return readTail
	}
	return readFull
}

type sessionReadOutcome struct {
	BytesRead   int64
	ParsedLines int
	BudgetHit   bool
	Completed   bool
}

func readSessionFile(
	entry sessionListedFile,
	state *sessionFileState,
	mode sessionReadMode,
	now time.Time,
	startOfToday time.Time,
	weekStart time.Time,
	budget *int64,
) sessionReadOutcome {
	var outcome sessionReadOutcome
	if mode == readUnchanged {
		outcome.Completed = true
		return outcome
	}

	var start int64
	skipPartial := false
	switch mode {
	case readFull:
		start = 0
		state.Days = map[string]sessionDayUsage{}
		state.LastModel = ""
		state.LastModelAt = time.Time{}
		state.Pending = nil
		state.Offset = 0
		state.Complete = false
	case readTail:
		start = state.Offset
	case readTailOfLarge:
		start = entry.Size - sessionMaxTailRead
		if start < 0 {
			start = 0
		}
		skipPartial = start > 0
		state.Days = map[string]sessionDayUsage{}
		state.LastModel = ""
		state.LastModelAt = time.Time{}
		state.Pending = nil
		state.Offset = start
		state.Complete = false
	default:
		return outcome
	}

	f, err := os.Open(entry.Path)
	if err != nil {
		state.Complete = false
		return outcome
	}
	defer f.Close()
	if _, err := f.Seek(start, io.SeekStart); err != nil {
		state.Complete = false
		return outcome
	}

	reader := bufio.NewReaderSize(f, 64*1024)
	consumed := int64(0)

	if skipPartial {
		for {
			line, err := reader.ReadBytes('\n')
			consumed += int64(len(line))
			*budget -= int64(len(line))
			outcome.BytesRead += int64(len(line))
			if err == nil {
				start += consumed
				consumed = 0
				break
			}
			if errors.Is(err, io.EOF) {
				return finishSessionRead(entry, state, start+consumed, nil, &outcome)
			}
		}
	}

	var pending []byte
	for {
		line, err := reader.ReadBytes('\n')
		consumed += int64(len(line))
		*budget -= int64(len(line))
		outcome.BytesRead += int64(len(line))

		if len(line) > 0 {
			if line[len(line)-1] == '\n' {
				if len(line) <= sessionMaxPending+1 {
					pending = append(pending, line[:len(line)-1]...)
					if processSessionLine(pending, state, entry.Mtime, startOfToday, weekStart) {
						outcome.ParsedLines++
					}
				}
				pending = pending[:0]
			} else if len(line) <= sessionMaxPending {
				pending = append(pending, line...)
			}
		}

		if err != nil {
			if errors.Is(err, io.EOF) {
				break
			}
			state.Complete = false
			return outcome
		}
		if *budget <= 0 {
			outcome.BudgetHit = true
			state.Offset = start + consumed - int64(len(pending))
			state.Pending = append([]byte(nil), pending...)
			state.Size = entry.Size
			state.MtimeNs = entry.MtimeNs
			state.Complete = false
			state.updateFingerprint(entry.Path)
			return outcome
		}
	}

	// A file may end without a newline. Consume it once when it is valid JSON.
	if len(pending) > 0 && len(pending) <= sessionMaxPending && json.Valid(pending) {
		if processSessionLine(pending, state, entry.Mtime, startOfToday, weekStart) {
			outcome.ParsedLines++
		}
		pending = nil
	}

	state.Offset = start + consumed - int64(len(pending))
	state.Size = entry.Size
	state.MtimeNs = entry.MtimeNs
	state.Complete = true
	state.Pending = append([]byte(nil), pending...)
	state.updateFingerprint(entry.Path)
	outcome.Completed = true
	return outcome
}

func finishSessionRead(entry sessionListedFile, state *sessionFileState, offset int64, pending []byte, outcome *sessionReadOutcome) sessionReadOutcome {
	state.Offset = offset
	state.Size = entry.Size
	state.MtimeNs = entry.MtimeNs
	state.Complete = true
	state.Pending = pending
	state.updateFingerprint(entry.Path)
	outcome.Completed = true
	return *outcome
}

type sessionTokenUsage struct {
	Input      int `json:"input_tokens"`
	Output     int `json:"output_tokens"`
	CacheRead  int `json:"cache_read_input_tokens"`
	CacheWrite int `json:"cache_creation_input_tokens"`
	Cached     int `json:"cached_input_tokens"`
}

type sessionLine struct {
	Timestamp string `json:"timestamp"`
	Message   *struct {
		Model string             `json:"model"`
		Usage *sessionTokenUsage `json:"usage"`
	} `json:"message"`
	Payload *struct {
		Info *struct {
			LastTokenUsage *sessionTokenUsage `json:"last_token_usage"`
		} `json:"info"`
	} `json:"payload"`
}

func processSessionLine(line []byte, state *sessionFileState, fallback time.Time, startOfToday, weekStart time.Time) bool {
	line = bytes.TrimSuffix(line, []byte{'\r'})
	if len(line) == 0 || len(line) > sessionMaxPending {
		return false
	}
	if !bytes.Contains(line, sessionUsageNeedle) && !bytes.Contains(line, sessionLastUsageNeedle) {
		return false
	}
	var obj sessionLine
	if err := json.Unmarshal(line, &obj); err != nil {
		return false
	}

	msgDate := fallback
	if obj.Timestamp != "" {
		if parsed, err := time.Parse(time.RFC3339Nano, obj.Timestamp); err == nil {
			msgDate = parsed
		} else if parsed, err := time.Parse(time.RFC3339, obj.Timestamp); err == nil {
			msgDate = parsed
		}
	}
	if msgDate.Before(weekStart) {
		return false
	}

	var usage *sessionTokenUsage
	model := ""
	if obj.Message != nil {
		usage = obj.Message.Usage
		model = obj.Message.Model
	} else if obj.Payload != nil && obj.Payload.Info != nil {
		usage = obj.Payload.Info.LastTokenUsage
	}
	if usage == nil {
		return false
	}

	inTok := usage.Input
	outTok := usage.Output
	cacheTok := usage.CacheRead + usage.CacheWrite + usage.Cached
	totalTok := inTok + outTok + cacheTok
	if totalTok <= 0 {
		return false
	}

	key := msgDate.In(time.Local).Format("2006-01-02")
	day := state.Days[key]
	day.Turns++
	day.Input += inTok
	day.Output += outTok
	day.Cache += cacheTok
	state.Days[key] = day

	if model != "" && !msgDate.Before(state.LastModelAt) {
		state.LastModel = model
		state.LastModelAt = msgDate
	}
	return true
}

func summarizeSessions(files map[string]*sessionFileState, listed []sessionListedFile, todayKey, weekStartKey string) models.AISessionSummary {
	var summary models.AISessionSummary
	summary.ScannedFiles = len(listed)
	var latestModelAt time.Time

	for _, entry := range listed {
		state := files[entry.Path]
		if state == nil {
			continue
		}
		fileHasWeek := false
		fileHasToday := false
		for key, day := range state.Days {
			if key < weekStartKey || day.Turns <= 0 {
				continue
			}
			fileHasWeek = true
			summary.WeekTurns += day.Turns
			summary.WeekTotalTokens += day.Input + day.Output + day.Cache
			if key >= todayKey {
				fileHasToday = true
				summary.TodayTurns += day.Turns
				summary.TodayInputTokens += day.Input
				summary.TodayOutputTokens += day.Output
				summary.TodayCacheReadTokens += day.Cache
			}
		}
		if fileHasWeek {
			summary.WeekSessions++
		}
		if fileHasToday {
			summary.TodaySessions++
		}
		if state.LastModel != "" && state.LastModelAt.After(latestModelAt) {
			latestModelAt = state.LastModelAt
			summary.LastActiveModel = state.LastModel
		}
	}
	return summary
}

// MARK: - Fingerprint

func fingerprintMatches(path string, state *sessionFileState) bool {
	if state.Size <= 0 || len(state.SampleHashes) == 0 {
		return false
	}
	head, samples, ok := sessionFingerprint(path, state.Size)
	if !ok {
		return false
	}
	if head != state.HeadHash || len(samples) != len(state.SampleHashes) {
		return false
	}
	for i := range samples {
		if samples[i] != state.SampleHashes[i] {
			return false
		}
	}
	return true
}

func (state *sessionFileState) updateFingerprint(path string) {
	head, samples, ok := sessionFingerprint(path, state.Size)
	if !ok {
		state.HeadHash = 0
		state.SampleHashes = nil
		return
	}
	state.HeadHash = head
	state.SampleHashes = samples
}

func sessionFingerprint(path string, size int64) (uint64, []uint64, bool) {
	if size <= 0 {
		return 0, nil, true
	}
	f, err := os.Open(path)
	if err != nil {
		return 0, nil, false
	}
	defer f.Close()

	sampleLen := int64(sessionSampleBytes)
	if size < sampleLen {
		sampleLen = size
	}
	if sampleLen <= 0 {
		return 0, nil, true
	}

	maxOffset := size - sampleLen
	offsets := []int64{0}
	if maxOffset > 0 {
		offsets = []int64{0, maxOffset / 4, maxOffset / 2, maxOffset * 3 / 4, maxOffset}
	}
	seen := map[int64]bool{}
	unique := offsets[:0]
	for _, off := range offsets {
		if !seen[off] {
			seen[off] = true
			unique = append(unique, off)
		}
	}
	if len(unique) > sessionSamplePoints {
		unique = unique[:sessionSamplePoints]
	}

	buf := make([]byte, sampleLen)
	var head uint64
	var samples []uint64
	for _, off := range unique {
		n, err := f.ReadAt(buf, off)
		if err != nil && !errors.Is(err, io.EOF) {
			continue
		}
		if n <= 0 {
			continue
		}
		hash := fnv1a(buf[:n])
		if off == 0 {
			headLen := n
			if headLen > sessionHeadBytes {
				headLen = sessionHeadBytes
			}
			head = fnv1a(buf[:headLen])
		}
		samples = append(samples, hash)
	}
	if len(samples) == 0 {
		return 0, nil, false
	}
	return head, samples, true
}

func fnv1a(data []byte) uint64 {
	var hash uint64 = 0xcbf29ce484222325
	for _, b := range data {
		hash ^= uint64(b)
		hash *= 0x100000001b3
	}
	return hash
}

// MARK: - Prune & persistence

func (idx *sessionLogIndex) prune(now time.Time, weekStartKey string, listed []sessionListedFile) {
	live := make(map[string]bool, len(listed))
	for _, entry := range listed {
		live[entry.Path] = true
	}
	for path, state := range idx.files {
		for key := range state.Days {
			if key < weekStartKey {
				delete(state.Days, key)
			}
		}
		if !live[path] && now.Sub(state.LastSeen) > 7*24*time.Hour {
			delete(idx.files, path)
		}
	}
}

type persistedSessionIndex struct {
	Version       int                                  `json:"version"`
	ParserVersion int                                  `json:"parserVersion"`
	Files         map[string]persistedSessionFileState `json:"files"`
}

type persistedSessionFileState struct {
	Size         int64                      `json:"size"`
	MtimeNs      int64                      `json:"mtimeNs"`
	HeadHash     uint64                     `json:"headHash"`
	SampleHashes []uint64                   `json:"sampleHashes"`
	Offset       int64                      `json:"offset"`
	Pending      []byte                     `json:"pending,omitempty"`
	Days         map[string]sessionDayUsage `json:"days"`
	LastModel    string                     `json:"lastModel,omitempty"`
	LastModelAt  int64                      `json:"lastModelAt,omitempty"`
	LastSeen     int64                      `json:"lastSeen"`
	Complete     bool                       `json:"complete"`
}

func sessionIndexPath() string {
	return filepath.Join(AppSupportDir(), "session-index-v1.json")
}

func (idx *sessionLogIndex) loadIndex() {
	info, err := os.Stat(sessionIndexPath())
	if err != nil || info.Size() > 8<<20 {
		return
	}
	data, err := os.ReadFile(sessionIndexPath())
	if err != nil {
		return
	}
	var decoded persistedSessionIndex
	if err := json.Unmarshal(data, &decoded); err != nil {
		return
	}
	if decoded.Version != sessionIndexSchema || decoded.ParserVersion != sessionParserVersion {
		return
	}
	restored := make(map[string]*sessionFileState, len(decoded.Files))
	for path, p := range decoded.Files {
		state := &sessionFileState{
			Size:          p.Size,
			MtimeNs:       p.MtimeNs,
			HeadHash:      p.HeadHash,
			SampleHashes:  p.SampleHashes,
			Offset:        p.Offset,
			Pending:       p.Pending,
			Days:          p.Days,
			LastModel:     p.LastModel,
			ParserVersion: decoded.ParserVersion,
			Complete:      p.Complete,
			LastSeen:      time.Unix(0, p.LastSeen),
		}
		if state.Days == nil {
			state.Days = map[string]sessionDayUsage{}
		}
		if p.LastModelAt > 0 {
			state.LastModelAt = time.Unix(0, p.LastModelAt)
		}
		restored[path] = state
	}
	idx.files = restored
}

func (idx *sessionLogIndex) saveIndex() {
	persisted := make(map[string]persistedSessionFileState, len(idx.files))
	for path, state := range idx.files {
		persisted[path] = persistedSessionFileState{
			Size:         state.Size,
			MtimeNs:      state.MtimeNs,
			HeadHash:     state.HeadHash,
			SampleHashes: state.SampleHashes,
			Offset:       state.Offset,
			Pending:      state.Pending,
			Days:         state.Days,
			LastModel:    state.LastModel,
			LastModelAt:  state.LastModelAt.UnixNano(),
			LastSeen:     state.LastSeen.UnixNano(),
			Complete:     state.Complete,
		}
	}
	payload := persistedSessionIndex{
		Version:       sessionIndexSchema,
		ParserVersion: sessionParserVersion,
		Files:         persisted,
	}
	data, err := json.Marshal(payload)
	if err != nil || len(data) > 8<<20 {
		return
	}
	if err := os.MkdirAll(AppSupportDir(), 0o755); err != nil {
		return
	}
	_ = WriteFileAtomic(sessionIndexPath(), data)
}

func (idx *sessionLogIndex) reset() {
	idx.mu.Lock()
	idx.files = map[string]*sessionFileState{}
	idx.loaded = true
	idx.lastSummary = models.AISessionSummary{}
	idx.debug = SessionScanDebug{}
	idx.cachedPaths = nil
	idx.cachedRoots = ""
	idx.cachedPathsAt = time.Time{}
	idx.lastPersistAt = time.Time{}
	idx.cursor = 0
	idx.mu.Unlock()
}
