package store

import (
	"sync"
	"testing"

	"github.com/shibanyu333/maildeck/internal/models"
)

func TestCacheDismissedReminderDoesNotResurrect(t *testing.T) {
	dir := t.TempDir()
	c := NewCache(dir)
	rem := models.Reminder{
		ID:        "acc1|INBOX|100|code|123456",
		AccountID: "acc1",
		Folder:    "INBOX",
		UID:       "100",
		Kind:      "code",
		Label:     "验证码",
		Value:     "123456",
	}
	if !c.UpsertReminders([]models.Reminder{rem}) {
		t.Fatalf("expected first upsert to report changed")
	}
	list := c.UpdateReminder(rem.ID, nil, true)
	if len(list) != 0 {
		t.Fatalf("expected 0 reminders after delete, got %d", len(list))
	}
	// Re-upserting the same reminder (e.g. re-opening mail or restart backfill) must NOT resurrect it.
	if c.UpsertReminders([]models.Reminder{rem}) {
		t.Fatalf("dismissed reminder should not resurrect")
	}

	// Reload from disk and verify dismissed state persisted.
	c2 := NewCache(dir)
	if c2.UpsertReminders([]models.Reminder{rem}) {
		t.Fatalf("dismissed reminder should remain suppressed after restart")
	}
}

func TestCacheConcurrentMessageAccessRaceFree(t *testing.T) {
	c := NewCache(t.TempDir())
	c.SetMessages("acc1", "INBOX", []models.MessageSummary{
		{AccountID: "acc1", Folder: "INBOX", UID: "1", IsRead: false},
		{AccountID: "acc1", Folder: "INBOX", UID: "2", IsRead: false},
	}, 2)

	var wg sync.WaitGroup
	for i := 0; i < 20; i++ {
		wg.Add(2)
		go func() {
			defer wg.Done()
			msgs, _, ok := c.GetMessages("acc1", "INBOX")
			if ok && len(msgs) > 0 {
				_ = msgs[0].IsRead
			}
		}()
		go func() {
			defer wg.Done()
			c.MarkMessageRead("acc1", "INBOX", "1")
		}()
	}
	wg.Wait()
}
