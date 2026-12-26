package store

import (
	"encoding/json"
	"os"
	"path/filepath"
	"sort"
	"sync"
	"time"

	"github.com/shibanyu333/maildeck/internal/models"
)

type CachedBody struct {
	Plain      string             `json:"plain"`
	HTML       string             `json:"html,omitempty"`
	Highlights []models.Highlight `json:"highlights,omitempty"`
	CachedAt   int64              `json:"cachedAt"`
}

const cacheSchemaVersion = 2

type MailCacheSnapshot struct {
	Version  int                                `json:"version"`
	Folders  map[string][]models.Folder         `json:"folders"`
	Messages map[string][]models.MessageSummary `json:"messages"`
	Totals   map[string]int                     `json:"totals"`
	Bodies   map[string]CachedBody              `json:"bodies"`
}

type reminderFile struct {
	Reminders []models.Reminder `json:"reminders"`
	Dismissed []string          `json:"dismissed,omitempty"`
}

type Cache struct {
	mu        sync.RWMutex
	fileMu    sync.Mutex // serializes atomic tmp+rename writes to disk
	path      string
	remPath   string
	snap      MailCacheSnapshot
	reminders []models.Reminder
	dismissed map[string]bool
	dirty     bool
}

func NewCache(dir string) *Cache {
	c := &Cache{
		path:    filepath.Join(dir, "mail-cache.json"),
		remPath: filepath.Join(dir, "reminders.json"),
		snap: MailCacheSnapshot{
			Version:  cacheSchemaVersion,
			Folders:  map[string][]models.Folder{},
			Messages: map[string][]models.MessageSummary{},
			Totals:   map[string]int{},
			Bodies:   map[string]CachedBody{},
		},
		dismissed: map[string]bool{},
	}
	c.load()
	return c
}

func (c *Cache) load() {
	if raw, err := os.ReadFile(c.path); err == nil {
		var s MailCacheSnapshot
		if json.Unmarshal(raw, &s) == nil {
			if s.Folders == nil {
				s.Folders = map[string][]models.Folder{}
			}
			if s.Messages == nil {
				s.Messages = map[string][]models.MessageSummary{}
			}
			if s.Totals == nil {
				s.Totals = map[string]int{}
			}
			// Drop stale cached bodies from older schema versions so cleaned plain text & charset fixes take effect immediately.
			if s.Version < cacheSchemaVersion || s.Bodies == nil {
				s.Bodies = map[string]CachedBody{}
			}
			s.Version = cacheSchemaVersion
			c.snap = s
		}
	}
	if raw, err := os.ReadFile(c.remPath); err == nil {
		// Support both new {reminders, dismissed} format and legacy []Reminder array format.
		var rf reminderFile
		if json.Unmarshal(raw, &rf) == nil && (rf.Reminders != nil || rf.Dismissed != nil) {
			c.reminders = rf.Reminders
			for _, id := range rf.Dismissed {
				c.dismissed[id] = true
			}
		} else {
			var legacy []models.Reminder
			if json.Unmarshal(raw, &legacy) == nil {
				c.reminders = legacy
			}
		}
	}
}

func msgListKey(accountID, folder string) string {
	return accountID + "|" + folder
}

func msgBodyKey(accountID, folder, uid string) string {
	return accountID + "|" + folder + "|" + uid
}

func (c *Cache) GetFolders(accountID string) ([]models.Folder, bool) {
	c.mu.RLock()
	defer c.mu.RUnlock()
	f, ok := c.snap.Folders[accountID]
	if !ok || len(f) == 0 {
		return nil, false
	}
	out := make([]models.Folder, len(f))
	copy(out, f)
	return out, true
}

func (c *Cache) SetFolders(accountID string, folders []models.Folder) {
	cp := make([]models.Folder, len(folders))
	copy(cp, folders)
	c.mu.Lock()
	c.snap.Folders[accountID] = cp
	c.mu.Unlock()
	c.persistCacheAsync()
}

func (c *Cache) GetMessages(accountID, folder string) ([]models.MessageSummary, int, bool) {
	c.mu.RLock()
	defer c.mu.RUnlock()
	k := msgListKey(accountID, folder)
	msgs, ok := c.snap.Messages[k]
	if !ok {
		return nil, 0, false
	}
	out := make([]models.MessageSummary, len(msgs))
	copy(out, msgs)
	return out, c.snap.Totals[k], true
}

func (c *Cache) SetMessages(accountID, folder string, msgs []models.MessageSummary, total int) {
	cp := make([]models.MessageSummary, len(msgs))
	copy(cp, msgs)
	c.mu.Lock()
	k := msgListKey(accountID, folder)
	c.snap.Messages[k] = cp
	c.snap.Totals[k] = total
	c.mu.Unlock()
	c.persistCacheAsync()
}

func (c *Cache) MarkMessageRead(accountID, folder, uid string) {
	c.mu.Lock()
	k := msgListKey(accountID, folder)
	if list, ok := c.snap.Messages[k]; ok {
		cp := make([]models.MessageSummary, len(list))
		copy(cp, list)
		for i := range cp {
			if cp[i].UID == uid {
				cp[i].IsRead = true
				break
			}
		}
		c.snap.Messages[k] = cp
	}
	c.mu.Unlock()
}

func (c *Cache) GetBody(accountID, folder, uid string) (CachedBody, bool) {
	c.mu.RLock()
	defer c.mu.RUnlock()
	b, ok := c.snap.Bodies[msgBodyKey(accountID, folder, uid)]
	if !ok {
		return CachedBody{}, false
	}
	if len(b.Highlights) > 0 {
		hl := make([]models.Highlight, len(b.Highlights))
		copy(hl, b.Highlights)
		b.Highlights = hl
	}
	return b, true
}

func (c *Cache) SetBody(accountID, folder, uid string, b CachedBody) {
	if len(b.Highlights) > 0 {
		hl := make([]models.Highlight, len(b.Highlights))
		copy(hl, b.Highlights)
		b.Highlights = hl
	}
	c.mu.Lock()
	b.CachedAt = time.Now().Unix()
	c.snap.Bodies[msgBodyKey(accountID, folder, uid)] = b
	// Cap cached bodies to 120 most recent entries to keep disk cache compact.
	if len(c.snap.Bodies) > 120 {
		type kv struct {
			k string
			t int64
		}
		items := make([]kv, 0, len(c.snap.Bodies))
		for k, v := range c.snap.Bodies {
			items = append(items, kv{k, v.CachedAt})
		}
		sort.Slice(items, func(i, j int) bool { return items[i].t < items[j].t })
		for i := 0; i < len(items)-100; i++ {
			delete(c.snap.Bodies, items[i].k)
		}
	}
	c.mu.Unlock()
	c.persistCacheAsync()
}

func (c *Cache) DropAccount(accountID string) {
	c.mu.Lock()
	delete(c.snap.Folders, accountID)
	prefix := accountID + "|"
	for k := range c.snap.Messages {
		if len(k) >= len(prefix) && k[:len(prefix)] == prefix {
			delete(c.snap.Messages, k)
			delete(c.snap.Totals, k)
		}
	}
	for k := range c.snap.Bodies {
		if len(k) >= len(prefix) && k[:len(prefix)] == prefix {
			delete(c.snap.Bodies, k)
		}
	}
	kept := make([]models.Reminder, 0, len(c.reminders))
	for _, r := range c.reminders {
		if r.AccountID != accountID {
			kept = append(kept, r)
		}
	}
	c.reminders = kept
	for id := range c.dismissed {
		if len(id) >= len(prefix) && id[:len(prefix)] == prefix {
			delete(c.dismissed, id)
		}
	}
	c.mu.Unlock()
	c.persistCacheAsync()
	c.persistReminders()
}

func (c *Cache) ListReminders() []models.Reminder {
	c.mu.RLock()
	defer c.mu.RUnlock()
	out := make([]models.Reminder, len(c.reminders))
	copy(out, c.reminders)
	sort.Slice(out, func(i, j int) bool {
		if out[i].Done != out[j].Done {
			return !out[i].Done
		}
		if out[i].CreatedAt != out[j].CreatedAt {
			return out[i].CreatedAt > out[j].CreatedAt
		}
		return out[i].Priority > out[j].Priority
	})
	return out
}

func (c *Cache) UpsertReminders(items []models.Reminder) bool {
	if len(items) == 0 {
		return false
	}
	c.mu.Lock()
	changed := false
	existing := map[string]bool{}
	for _, r := range c.reminders {
		existing[r.ID] = true
	}
	for _, item := range items {
		if existing[item.ID] || c.dismissed[item.ID] {
			continue
		}
		c.reminders = append(c.reminders, item)
		existing[item.ID] = true
		changed = true
	}
	if len(c.reminders) > 200 {
		sort.Slice(c.reminders, func(i, j int) bool {
			return c.reminders[i].CreatedAt > c.reminders[j].CreatedAt
		})
		c.reminders = c.reminders[:200]
	}
	c.mu.Unlock()
	if changed {
		c.persistReminders()
	}
	return changed
}

func (c *Cache) UpdateReminder(id string, done *bool, remove bool) []models.Reminder {
	c.mu.Lock()
	if remove {
		c.dismissed[id] = true
		out := make([]models.Reminder, 0, len(c.reminders))
		for _, r := range c.reminders {
			if r.ID != id {
				out = append(out, r)
			}
		}
		c.reminders = out
		c.trimDismissedLocked()
	} else if done != nil {
		for i := range c.reminders {
			if c.reminders[i].ID == id {
				c.reminders[i].Done = *done
				break
			}
		}
	}
	c.mu.Unlock()
	c.persistReminders()
	return c.ListReminders()
}

func (c *Cache) ClearDoneReminders() []models.Reminder {
	c.mu.Lock()
	out := make([]models.Reminder, 0, len(c.reminders))
	for _, r := range c.reminders {
		if r.Done {
			c.dismissed[r.ID] = true
		} else {
			out = append(out, r)
		}
	}
	c.reminders = out
	c.trimDismissedLocked()
	c.mu.Unlock()
	c.persistReminders()
	return c.ListReminders()
}

func (c *Cache) trimDismissedLocked() {
	if len(c.dismissed) <= 500 {
		return
	}
	// Keep dismissed set bounded on long-lived installations.
	keep := make(map[string]bool, 400)
	i := 0
	for k := range c.dismissed {
		if i < 400 {
			keep[k] = true
		}
		i++
	}
	c.dismissed = keep
}

func (c *Cache) persistCacheAsync() {
	c.mu.Lock()
	if c.dirty {
		c.mu.Unlock()
		return
	}
	c.dirty = true
	c.mu.Unlock()

	go func() {
		time.Sleep(400 * time.Millisecond)
		c.mu.Lock()
		c.dirty = false
		data, err := json.Marshal(c.snap)
		c.mu.Unlock()
		if err == nil {
			c.fileMu.Lock()
			_ = writeSecure(c.path, data)
			c.fileMu.Unlock()
		}
	}()
}

func (c *Cache) persistReminders() {
	c.mu.RLock()
	dismissed := make([]string, 0, len(c.dismissed))
	for k := range c.dismissed {
		dismissed = append(dismissed, k)
	}
	sort.Strings(dismissed)
	payload := reminderFile{
		Reminders: c.reminders,
		Dismissed: dismissed,
	}
	data, err := json.MarshalIndent(payload, "", "  ")
	c.mu.RUnlock()
	if err == nil {
		c.fileMu.Lock()
		_ = writeSecure(c.remPath, data)
		c.fileMu.Unlock()
	}
}
