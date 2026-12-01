package config

import (
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"
)

const MaxRetainedBackups = 20

type BackupFileEntry struct {
	OriginalPath   string `json:"originalPath"`
	BackupFilename string `json:"backupFilename"`
	ExistedBefore  bool   `json:"existedBefore"`
}

type BackupRecord struct {
	ID        string            `json:"id"`
	CreatedAt time.Time         `json:"createdAt"`
	Reason    string            `json:"reason"`
	Files     []BackupFileEntry `json:"files"`
}

func DefaultBackupDir() string {
	return filepath.Join(AppSupportDir(), "backups")
}

func journalPath(baseDir string) string {
	return filepath.Join(baseDir, "journal.json")
}

func randomHex3() string {
	b := make([]byte, 3)
	_, _ = rand.Read(b)
	return hex.EncodeToString(b)
}

func Snapshot(reason string, paths []string, baseDir string) (*BackupRecord, error) {
	if baseDir == "" {
		baseDir = DefaultBackupDir()
	}
	seen := map[string]bool{}
	var unique []string
	for _, p := range paths {
		if p == "" {
			continue
		}
		abs, err := filepath.Abs(p)
		if err != nil {
			abs = p
		}
		if !seen[abs] {
			seen[abs] = true
			unique = append(unique, abs)
		}
	}
	if len(unique) == 0 {
		return nil, nil
	}

	id := fmt.Sprintf("%d-%s", time.Now().UnixMilli(), randomHex3())
	recordDir := filepath.Join(baseDir, id)
	if err := os.MkdirAll(recordDir, 0o755); err != nil {
		return nil, err
	}

	var entries []BackupFileEntry
	for idx, p := range unique {
		backupName := fmt.Sprintf("%02d-%s", idx, filepath.Base(p))
		data, err := os.ReadFile(p)
		existed := err == nil
		if existed {
			if err := WriteFileAtomic(filepath.Join(recordDir, backupName), data); err != nil {
				return nil, err
			}
		}
		entries = append(entries, BackupFileEntry{
			OriginalPath:   p,
			BackupFilename: backupName,
			ExistedBefore:  existed,
		})
	}

	rec := BackupRecord{
		ID:        id,
		CreatedAt: time.Now(),
		Reason:    reason,
		Files:     entries,
	}

	history := loadJournal(baseDir)
	history = append(history, rec)
	if len(history) > MaxRetainedBackups {
		dropped := history[:len(history)-MaxRetainedBackups]
		for _, old := range dropped {
			_ = os.RemoveAll(filepath.Join(baseDir, old.ID))
		}
		history = history[len(history)-MaxRetainedBackups:]
	}
	if err := saveJournal(history, baseDir); err != nil {
		return nil, err
	}
	return &rec, nil
}

func ListBackups(baseDir string) []BackupRecord {
	if baseDir == "" {
		baseDir = DefaultBackupDir()
	}
	history := loadJournal(baseDir)
	out := make([]BackupRecord, 0, len(history))
	for i := len(history) - 1; i >= 0; i-- {
		out = append(out, history[i])
	}
	return out
}

func UndoLast(baseDir string) (string, error) {
	if baseDir == "" {
		baseDir = DefaultBackupDir()
	}
	history := loadJournal(baseDir)
	if len(history) == 0 {
		return "", errors.New("暂无可回滚的配置变更记录")
	}
	latest := history[len(history)-1]
	history = history[:len(history)-1]
	recordDir := filepath.Join(baseDir, latest.ID)

	var restored []string
	for _, entry := range latest.Files {
		disp := ShortenHome(entry.OriginalPath)
		if entry.ExistedBefore {
			data, err := os.ReadFile(filepath.Join(recordDir, entry.BackupFilename))
			if err != nil {
				return "", err
			}
			if err := WriteFileAtomic(entry.OriginalPath, data); err != nil {
				return "", err
			}
			restored = append(restored, "已还原 "+disp)
		} else {
			if _, err := os.Stat(entry.OriginalPath); err == nil {
				if err := os.Remove(entry.OriginalPath); err != nil {
					return "", err
				}
			}
			restored = append(restored, "已移除新建文件 "+disp)
		}
	}

	_ = os.RemoveAll(recordDir)
	if err := saveJournal(history, baseDir); err != nil {
		return "", err
	}
	return fmt.Sprintf("已撤销「%s」：%s", latest.Reason, strings.Join(restored, "、")), nil
}

func ShortenHome(path string) string {
	home, err := os.UserHomeDir()
	if err != nil || home == "" {
		return path
	}
	if strings.HasPrefix(path, home) {
		return "~" + path[len(home):]
	}
	return path
}

func loadJournal(baseDir string) []BackupRecord {
	raw, err := os.ReadFile(journalPath(baseDir))
	if err != nil {
		return nil
	}
	var records []BackupRecord
	if err := json.Unmarshal(raw, &records); err != nil {
		return nil
	}
	return records
}

func saveJournal(records []BackupRecord, baseDir string) error {
	if err := os.MkdirAll(baseDir, 0o755); err != nil {
		return err
	}
	data, err := json.MarshalIndent(records, "", "  ")
	if err != nil {
		return err
	}
	return WriteFileAtomic(journalPath(baseDir), data)
}
