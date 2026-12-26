package web

import (
	"context"
	"crypto/rand"
	"embed"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"os/exec"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/shibanyu333/maildeck/internal/extract"
	"github.com/shibanyu333/maildeck/internal/imap"
	"github.com/shibanyu333/maildeck/internal/mimeutil"
	"github.com/shibanyu333/maildeck/internal/models"
	"github.com/shibanyu333/maildeck/internal/notify"
	"github.com/shibanyu333/maildeck/internal/privacy"
	"github.com/shibanyu333/maildeck/internal/smtp"
	"github.com/shibanyu333/maildeck/internal/store"
	"github.com/shibanyu333/maildeck/internal/transfer"
	"github.com/shibanyu333/maildeck/internal/translate"
)

//go:embed static/index.html
var staticFS embed.FS

type sseEvent struct {
	Type string `json:"type"`
	Data any    `json:"data,omitempty"`
}

type Server struct {
	store        *store.Store
	cache        *store.Cache
	pool         *imap.Pool
	translator   *translate.Translator
	token        string
	uidMu        sync.Mutex
	lastUID      map[string]int
	settingsWake chan struct{}

	idleMu      sync.Mutex
	idleCancels map[string]context.CancelFunc

	sseMu      sync.Mutex
	sseClients map[chan []byte]struct{}
}

func Serve(st *store.Store, addr string, openBrowser bool) error {
	var tb [24]byte
	_, _ = rand.Read(tb[:])
	token := hex.EncodeToString(tb[:])

	s := &Server{
		store:        st,
		cache:        store.NewCache(st.Dir()),
		pool:         imap.NewPool(),
		translator:   translate.New(),
		token:        token,
		lastUID:      map[string]int{},
		settingsWake: make(chan struct{}, 1),
		idleCancels:  map[string]context.CancelFunc{},
		sseClients:   map[chan []byte]struct{}{},
	}
	s.backfillRemindersFromCache()
	s.syncIDLEWatchers()
	go s.runReminderPoller()
	ln, err := net.Listen("tcp", addr)
	if err != nil {
		return fmt.Errorf("监听 %s 失败：%w", addr, err)
	}
	url := "http://" + ln.Addr().String() + "/?token=" + token
	fmt.Printf("MailDeck 已启动：%s\n数据目录：%s\n按 Ctrl+C 退出。\n", url, st.Dir())
	if openBrowser {
		_ = launchBrowser(url)
	}
	return http.Serve(ln, s.routes())
}

func launchBrowser(url string) error {
	switch runtime.GOOS {
	case "darwin":
		return exec.Command("open", url).Start()
	case "windows":
		return exec.Command("rundll32", "url.dll,FileProtocolHandler", url).Start()
	default:
		return exec.Command("xdg-open", url).Start()
	}
}

func (s *Server) routes() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("/", s.handleIndex)
	mux.HandleFunc("/api/bootstrap", s.auth(s.handleBootstrap))
	mux.HandleFunc("/api/events", s.auth(s.handleEvents))
	mux.HandleFunc("/api/accounts", s.auth(s.handleAccounts))
	mux.HandleFunc("/api/accounts/test", s.auth(s.handleTestAccount))
	mux.HandleFunc("/api/accounts/delete", s.auth(s.handleDeleteAccount))
	mux.HandleFunc("/api/folders", s.auth(s.handleFolders))
	mux.HandleFunc("/api/messages", s.auth(s.handleMessages))
	mux.HandleFunc("/api/message", s.auth(s.handleMessageBody))
	mux.HandleFunc("/api/translate", s.auth(s.handleTranslate))
	mux.HandleFunc("/api/reminders", s.auth(s.handleReminders))
	mux.HandleFunc("/api/reminders/update", s.auth(s.handleUpdateReminder))
	mux.HandleFunc("/api/reminders/scan", s.auth(s.handleScanReminders))
	mux.HandleFunc("/api/send", s.auth(s.handleSend))
	mux.HandleFunc("/api/settings", s.auth(s.handleSettings))
	mux.HandleFunc("/api/notify/test", s.auth(s.handleTestNotify))
	mux.HandleFunc("/api/export", s.auth(s.handleExport))
	mux.HandleFunc("/api/import", s.auth(s.handleImport))
	return mux
}

func (s *Server) auth(next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if !isLocalHost(r.Host) {
			writeErr(w, http.StatusForbidden, "禁止的 Host")
			return
		}
		got := r.Header.Get("X-MailDeck-Token")
		if got == "" {
			got = r.URL.Query().Get("token")
		}
		if got != s.token {
			writeErr(w, http.StatusUnauthorized, "未授权请求")
			return
		}
		next(w, r)
	}
}

func isLocalHost(hostport string) bool {
	host := hostport
	if h, _, err := net.SplitHostPort(hostport); err == nil {
		host = h
	}
	host = strings.Trim(strings.ToLower(host), "[]")
	return host == "127.0.0.1" || host == "localhost" || host == "::1"
}

func (s *Server) broadcast(ev sseEvent) {
	raw, err := json.Marshal(ev)
	if err != nil {
		return
	}
	msg := append([]byte("data: "), raw...)
	msg = append(msg, '\n', '\n')

	s.sseMu.Lock()
	for ch := range s.sseClients {
		select {
		case ch <- msg:
		default:
		}
	}
	s.sseMu.Unlock()
}

func (s *Server) handleEvents(w http.ResponseWriter, r *http.Request) {
	flusher, ok := w.(http.Flusher)
	if !ok {
		http.Error(w, "streaming unsupported", http.StatusInternalServerError)
		return
	}
	w.Header().Set("Content-Type", "text/event-stream")
	w.Header().Set("Cache-Control", "no-cache")
	w.Header().Set("Connection", "keep-alive")

	ch := make(chan []byte, 16)
	s.sseMu.Lock()
	s.sseClients[ch] = struct{}{}
	s.sseMu.Unlock()
	defer func() {
		s.sseMu.Lock()
		delete(s.sseClients, ch)
		s.sseMu.Unlock()
	}()

	_, _ = w.Write([]byte(": connected\n\n"))
	flusher.Flush()

	ticker := time.NewTicker(25 * time.Second)
	defer ticker.Stop()
	for {
		select {
		case <-r.Context().Done():
			return
		case data := <-ch:
			_, _ = w.Write(data)
			flusher.Flush()
		case <-ticker.C:
			_, _ = w.Write([]byte(": ping\n\n"))
			flusher.Flush()
		}
	}
}

func (s *Server) handleIndex(w http.ResponseWriter, r *http.Request) {
	if r.URL.Path != "/" {
		http.NotFound(w, r)
		return
	}
	raw, err := staticFS.ReadFile("static/index.html")
	if err != nil {
		http.Error(w, "missing ui", 500)
		return
	}
	page := strings.ReplaceAll(string(raw), "__MAILDECK_TOKEN__", s.token)
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("Referrer-Policy", "no-referrer")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	_, _ = w.Write([]byte(page))
}

func (s *Server) handleBootstrap(w http.ResponseWriter, r *http.Request) {
	accounts, _ := s.store.LoadAccounts()
	creds, _ := s.store.LoadCredentials()
	type accountView struct {
		models.Account
		HasPassword bool `json:"hasPassword"`
	}
	views := make([]accountView, 0, len(accounts))
	for _, a := range accounts {
		views = append(views, accountView{Account: a, HasPassword: creds[a.ID] != ""})
	}
	writeJSON(w, map[string]any{
		"accounts":  views,
		"presets":   models.AllPresets,
		"settings":  s.store.LoadSettings(),
		"reminders": s.cache.ListReminders(),
	})
}

func (s *Server) handleAccounts(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeErr(w, 405, "仅支持 POST")
		return
	}
	var req struct {
		Account  models.Account `json:"account"`
		Password string         `json:"password"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeErr(w, 400, err.Error())
		return
	}
	acc := req.Account
	acc.Email = strings.TrimSpace(acc.Email)
	if !strings.Contains(acc.Email, "@") {
		writeErr(w, 400, "邮箱地址无效")
		return
	}
	if acc.ID == "" {
		acc.ID = store.NewID()
	}
	accounts, err := s.store.LoadAccounts()
	if err != nil {
		writeErr(w, 500, err.Error())
		return
	}
	replaced := false
	for i, existing := range accounts {
		if existing.ID == acc.ID {
			accounts[i] = acc
			replaced = true
			break
		}
	}
	if !replaced {
		accounts = append(accounts, acc)
	}
	if err := s.store.SaveAccounts(accounts); err != nil {
		writeErr(w, 500, err.Error())
		return
	}
	if strings.TrimSpace(req.Password) != "" {
		if err := s.store.SetPassword(acc.ID, req.Password); err != nil {
			writeErr(w, 500, err.Error())
			return
		}
	}
	s.pool.Drop(acc.ID)
	s.restartIDLEWatcher(acc.ID)
	s.wakePoller()
	writeJSON(w, map[string]any{"ok": true, "account": acc})
}

func (s *Server) handleDeleteAccount(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeErr(w, 405, "仅支持 POST")
		return
	}
	var req struct {
		ID string `json:"id"`
	}
	if err := json.NewDecoder(io.LimitReader(r.Body, 64<<10)).Decode(&req); err != nil {
		writeErr(w, 400, err.Error())
		return
	}
	accounts, _ := s.store.LoadAccounts()
	out := make([]models.Account, 0, len(accounts))
	for _, a := range accounts {
		if a.ID != req.ID {
			out = append(out, a)
		}
	}
	_ = s.store.SaveAccounts(out)
	_ = s.store.DeletePassword(req.ID)
	s.pool.Drop(req.ID)
	s.stopIDLEWatcher(req.ID)
	s.uidMu.Lock()
	delete(s.lastUID, req.ID)
	s.uidMu.Unlock()
	s.cache.DropAccount(req.ID)
	s.broadcast(sseEvent{Type: "reminders", Data: s.cache.ListReminders()})
	writeJSON(w, map[string]any{"ok": true})
}

func (s *Server) handleTestAccount(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeErr(w, 405, "仅支持 POST")
		return
	}
	var req struct {
		Account  models.Account `json:"account"`
		Password string         `json:"password"`
	}
	if err := json.NewDecoder(io.LimitReader(r.Body, 64<<10)).Decode(&req); err != nil {
		writeErr(w, 400, err.Error())
		return
	}
	pw := req.Password
	if pw == "" && req.Account.ID != "" {
		pw, _ = s.store.Password(req.Account.ID)
	}
	if pw == "" {
		writeErr(w, 400, "请先填写授权码或密码")
		return
	}
	var notes []string
	imapOK, smtpOK := false, false
	if c, err := imap.ConnectAndLogin(req.Account, pw); err != nil {
		notes = append(notes, "IMAP 失败："+err.Error())
	} else {
		c.Logout()
		imapOK = true
		notes = append(notes, "IMAP 登录成功")
	}
	if err := smtp.TestLogin(req.Account, pw); err != nil {
		notes = append(notes, "SMTP 失败："+err.Error())
	} else {
		smtpOK = true
		notes = append(notes, "SMTP 认证成功")
	}
	writeJSON(w, map[string]any{
		"ok":      imapOK && smtpOK,
		"message": strings.Join(notes, "\n"),
	})
}

func (s *Server) handleFolders(w http.ResponseWriter, r *http.Request) {
	accID := r.URL.Query().Get("accountId")
	if r.URL.Query().Get("cacheOnly") == "1" {
		if folders, ok := s.cache.GetFolders(accID); ok {
			writeJSON(w, map[string]any{"folders": folders, "cached": true})
			return
		}
		writeJSON(w, map[string]any{"folders": []models.Folder{{Name: "INBOX", DisplayName: "收件箱"}}, "cached": true})
		return
	}
	acc, pw, err := s.accountByID(accID)
	if err != nil {
		writeErr(w, 400, err.Error())
		return
	}
	var folders []models.Folder
	err = s.pool.WithClient(acc, pw, func(c *imap.Client) error {
		var e error
		folders, e = c.ListFolders()
		return e
	})
	if err != nil {
		if cached, ok := s.cache.GetFolders(acc.ID); ok {
			writeJSON(w, map[string]any{"folders": cached, "cached": true, "warning": err.Error()})
			return
		}
		writeErr(w, 502, err.Error())
		return
	}
	s.cache.SetFolders(acc.ID, folders)
	writeJSON(w, map[string]any{"folders": folders, "cached": false})
}

func (s *Server) handleMessages(w http.ResponseWriter, r *http.Request) {
	accID := r.URL.Query().Get("accountId")
	folder := r.URL.Query().Get("folder")
	if folder == "" {
		folder = "INBOX"
	}
	query := strings.TrimSpace(r.URL.Query().Get("q"))
	if query == "" && r.URL.Query().Get("cacheOnly") == "1" {
		if msgs, total, ok := s.cache.GetMessages(accID, folder); ok {
			s.attachCodesToSummaries(accID, folder, msgs)
			writeJSON(w, map[string]any{"messages": msgs, "total": total, "query": "", "cached": true})
			return
		}
		writeJSON(w, map[string]any{"messages": []models.MessageSummary{}, "total": 0, "query": "", "cached": true})
		return
	}

	acc, pw, err := s.accountByID(accID)
	if err != nil {
		writeErr(w, 400, err.Error())
		return
	}
	limit := s.store.LoadSettings().FetchLimit
	if v, err := strconv.Atoi(r.URL.Query().Get("limit")); err == nil && v > 0 {
		limit = v
	}

	var msgs []models.MessageSummary
	var total int
	err = s.pool.WithClient(acc, pw, func(c *imap.Client) error {
		var e error
		if query != "" {
			msgs, total, e = c.Search(acc, folder, query, limit)
		} else {
			msgs, total, e = c.FetchRecent(acc, folder, limit)
		}
		return e
	})
	if err != nil {
		writeErr(w, 502, err.Error())
		return
	}
	if query == "" {
		s.attachCodesToSummaries(acc.ID, folder, msgs)
		s.cache.SetMessages(acc.ID, folder, msgs, total)
		if strings.EqualFold(folder, "INBOX") {
			if s.recordSubjectCodes(acc, msgs) {
				s.broadcast(sseEvent{Type: "reminders", Data: s.cache.ListReminders()})
			}
			maxUID := 0
			for _, m := range msgs {
				if u, err := strconv.Atoi(m.UID); err == nil && u > maxUID {
					maxUID = u
				}
			}
			if maxUID > 0 {
				s.uidMu.Lock()
				if maxUID > s.lastUID[acc.ID] {
					s.lastUID[acc.ID] = maxUID
				}
				s.uidMu.Unlock()
			}
		}
		// Prioritize fetching OTP-looking emails FIRST on background slot so Quick-OTP appears immediately.
		go s.prefetchRecentBodies(acc, pw, folder, msgs, 4)
	} else {
		s.attachCodesToSummaries(acc.ID, folder, msgs)
	}
	writeJSON(w, map[string]any{"messages": msgs, "total": total, "query": query, "cached": false})
}

func (s *Server) attachCodesToSummaries(accountID, folder string, msgs []models.MessageSummary) {
	for i := range msgs {
		if msgs[i].Code != "" {
			continue
		}
		// Fast path 1: extract directly from Subject (0ms, no body needed).
		if items := extract.Extract(msgs[i].Subject, ""); len(items) > 0 && items[0].Kind == extract.KindCode {
			msgs[i].Code = items[0].Value
			continue
		}
		// Fast path 2: pull code from cached body highlights if already downloaded.
		if cb, ok := s.cache.GetBody(accountID, folder, msgs[i].UID); ok {
			for _, h := range cb.Highlights {
				if h.Kind == string(extract.KindCode) && h.Value != "" {
					msgs[i].Code = h.Value
					break
				}
			}
		}
	}
}

func (s *Server) recordSubjectCodes(acc models.Account, msgs []models.MessageSummary) bool {
	st := s.store.LoadSettings()
	if !st.AutoExtractReminders {
		return false
	}
	changed := false
	for i := 0; i < len(msgs) && i < 15; i++ {
		m := msgs[i]
		if items := extract.Extract(m.Subject, ""); len(items) > 0 && items[0].Kind == extract.KindCode {
			if s.recordReminders(acc, m, toHighlights(items)) {
				changed = true
			}
		}
	}
	return changed
}

func (s *Server) prefetchRecentBodies(acc models.Account, pw, folder string, msgs []models.MessageSummary, count int) {
	st := s.store.LoadSettings()
	// Prioritize OTP-looking subjects in the top 10 before regular emails so codes surface immediately.
	var ordered []models.MessageSummary
	seen := map[string]bool{}
	for i := 0; i < len(msgs) && i < 10; i++ {
		if msgs[i].Code == "" && extract.LooksLikeCodeSubject(msgs[i].Subject) {
			ordered = append(ordered, msgs[i])
			seen[msgs[i].UID] = true
		}
	}
	for i := 0; i < len(msgs) && i < 10; i++ {
		if !seen[msgs[i].UID] {
			ordered = append(ordered, msgs[i])
		}
	}

	fetched := 0
	codeUpdated := false
	for _, m := range ordered {
		if fetched >= count {
			break
		}
		if _, ok := s.cache.GetBody(acc.ID, folder, m.UID); ok {
			continue
		}
		var plain, rawHTML string
		// Use dedicated background IMAP slot so user clicks are never blocked!
		err := s.pool.WithBackgroundClient(acc, pw, func(c *imap.Client) error {
			var e error
			plain, rawHTML, e = c.FetchBody(folder, m.UID)
			return e
		})
		if err != nil {
			return
		}
		hl := extractHighlights(m.Subject, plain, rawHTML)
		s.cache.SetBody(acc.ID, folder, m.UID, store.CachedBody{
			Plain:      plain,
			HTML:       rawHTML,
			Highlights: hl,
		})
		for _, h := range hl {
			if h.Kind == string(extract.KindCode) && h.Value != "" {
				codeUpdated = true
				break
			}
		}
		if st.AutoExtractReminders && len(hl) > 0 {
			if s.recordReminders(acc, m, hl) {
				s.broadcast(sseEvent{Type: "reminders", Data: s.cache.ListReminders()})
			}
		}
		fetched++
	}
	if codeUpdated {
		if latest, total, ok := s.cache.GetMessages(acc.ID, folder); ok {
			s.attachCodesToSummaries(acc.ID, folder, latest)
			s.cache.SetMessages(acc.ID, folder, latest, total)
			s.broadcast(sseEvent{Type: "new_mail", Data: map[string]any{
				"accountId": acc.ID,
				"folder":    folder,
				"messages":  latest,
				"total":     total,
			}})
		}
	}
}

func (s *Server) handleMessageBody(w http.ResponseWriter, r *http.Request) {
	acc, pw, err := s.accountByID(r.URL.Query().Get("accountId"))
	if err != nil {
		writeErr(w, 400, err.Error())
		return
	}
	folder := r.URL.Query().Get("folder")
	if folder == "" {
		folder = "INBOX"
	}
	uid := r.URL.Query().Get("uid")
	if uid == "" {
		writeErr(w, 400, "缺少 uid")
		return
	}
	allowRemote := r.URL.Query().Get("allowRemote") == "1"
	forceRefresh := r.URL.Query().Get("refresh") == "1"

	var plain, rawHTML string
	var highlights []models.Highlight
	fromCache := false

	if !forceRefresh {
		if cb, ok := s.cache.GetBody(acc.ID, folder, uid); ok {
			plain = cb.Plain
			rawHTML = cb.HTML
			highlights = cb.Highlights
			fromCache = true
		}
	}

	if !fromCache {
		err = s.pool.WithClient(acc, pw, func(c *imap.Client) error {
			var e error
			plain, rawHTML, e = c.FetchBody(folder, uid)
			return e
		})
		if err != nil {
			writeErr(w, 502, err.Error())
			return
		}
		subj := s.lookupMessageSubject(acc.ID, folder, uid)
		highlights = extractHighlights(subj, plain, rawHTML)
		s.cache.SetBody(acc.ID, folder, uid, store.CachedBody{
			Plain:      plain,
			HTML:       rawHTML,
			Highlights: highlights,
		})
	} else {
		// Always ensure highlights reflect the latest extractor rules even when re-entering cached mail (<0.1ms).
		subj := s.lookupMessageSubject(acc.ID, folder, uid)
		freshHL := extractHighlights(subj, plain, rawHTML)
		highlights = freshHL
	}

	// Mark read asynchronously on background slot so opening the message returns immediately with zero contention.
	if !allowRemote {
		s.cache.MarkMessageRead(acc.ID, folder, uid)
		go func(a models.Account, pass, fld, u string) {
			_ = s.pool.WithBackgroundClient(a, pass, func(c *imap.Client) error {
				return c.MarkRead(fld, u)
			})
		}(acc, pw, folder, uid)
	}

	if st := s.store.LoadSettings(); st.AutoExtractReminders && len(highlights) > 0 {
		if msg, ok := s.lookupMessageSummary(acc.ID, folder, uid); ok {
			if s.recordReminders(acc, msg, highlights) {
				s.broadcast(sseEvent{Type: "reminders", Data: s.cache.ListReminders()})
			}
		}
	}

	san := privacy.SanitizeHTML(rawHTML, !allowRemote)
	doc := ""
	if rawHTML != "" {
		doc = privacy.WrapDocument(san.SanitizedHTML, !allowRemote)
	}
	writeJSON(w, models.MessageBody{
		AccountID:             acc.ID,
		AccountEmail:          acc.Email,
		Folder:                folder,
		UID:                   uid,
		Plain:                 plain,
		HTML:                  rawHTML,
		SanitizedHTML:         doc,
		BlockedRemoteImages:   san.BlockedRemoteImages,
		SuspectedPixels:       san.SuspectedPixels,
		StrippedDangerousTags: san.StrippedDangerousTags,
		Highlights:            highlights,
		Cached:                fromCache,
	})
}

func (s *Server) handleTranslate(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeErr(w, 405, "仅支持 POST")
		return
	}
	var req struct {
		Subject    string `json:"subject"`
		Text       string `json:"text"`
		TargetLang string `json:"targetLang"`
	}
	if err := json.NewDecoder(io.LimitReader(r.Body, 1<<20)).Decode(&req); err != nil {
		writeErr(w, 400, err.Error())
		return
	}
	// Cap huge email bodies to keep translation latency fast and bounded.
	if runes := []rune(req.Text); len(runes) > 12000 {
		req.Text = string(runes[:12000]) + "\n\n...(正文过长，已截断翻译前 12000 字)"
	}
	st := s.store.LoadSettings()
	target := strings.TrimSpace(req.TargetLang)
	if target == "" {
		target = st.TranslateTargetLang
	}
	opts := translate.Options{
		TargetLang: target,
		APIBaseURL: st.TranslateAPIBase,
		APIKey:     st.TranslateAPIKey,
		Model:      st.TranslateModel,
	}

	var subRes, bodyRes translate.Result
	var subjErr, bodyErr error
	var wg sync.WaitGroup
	if strings.TrimSpace(req.Subject) != "" {
		wg.Add(1)
		go func() {
			defer wg.Done()
			subRes, subjErr = s.translator.Translate(r.Context(), req.Subject, opts)
		}()
	}
	if strings.TrimSpace(req.Text) != "" {
		wg.Add(1)
		go func() {
			defer wg.Done()
			bodyRes, bodyErr = s.translator.Translate(r.Context(), req.Text, opts)
		}()
	}
	wg.Wait()
	if subjErr != nil {
		writeErr(w, 502, subjErr.Error())
		return
	}
	if bodyErr != nil {
		writeErr(w, 502, bodyErr.Error())
		return
	}
	detected := bodyRes.DetectedLang
	if detected == "" {
		detected = subRes.DetectedLang
	}
	provider := bodyRes.Provider
	if provider == "" {
		provider = subRes.Provider
	}
	translatedSubj := subRes.TranslatedText
	translatedText := bodyRes.TranslatedText
	writeJSON(w, map[string]any{
		"translatedSubject": translatedSubj,
		"translatedText":    translatedText,
		"detectedLang":      detected,
		"targetLang":        translate.NormalizeTargetLang(target),
		"provider":          provider,
	})
}

func (s *Server) handleReminders(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, map[string]any{"reminders": s.cache.ListReminders()})
}

func (s *Server) handleUpdateReminder(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeErr(w, 405, "仅支持 POST")
		return
	}
	var req struct {
		ID        string `json:"id"`
		Done      *bool  `json:"done"`
		Delete    bool   `json:"delete"`
		ClearDone bool   `json:"clearDone"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeErr(w, 400, err.Error())
		return
	}
	var list []models.Reminder
	if req.ClearDone {
		list = s.cache.ClearDoneReminders()
	} else {
		list = s.cache.UpdateReminder(req.ID, req.Done, req.Delete)
	}
	s.broadcast(sseEvent{Type: "reminders", Data: list})
	writeJSON(w, map[string]any{"reminders": list})
}

func (s *Server) handleScanReminders(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeErr(w, 405, "仅支持 POST")
		return
	}
	accID := r.URL.Query().Get("accountId")
	folder := r.URL.Query().Get("folder")
	if folder == "" {
		folder = "INBOX"
	}
	acc, pw, err := s.accountByID(accID)
	if err != nil {
		writeErr(w, 400, err.Error())
		return
	}
	msgs, _, ok := s.cache.GetMessages(acc.ID, folder)
	if !ok || len(msgs) == 0 {
		err = s.pool.WithBackgroundClient(acc, pw, func(c *imap.Client) error {
			var e error
			msgs, _, e = c.FetchRecent(acc, folder, 15)
			return e
		})
		if err != nil {
			writeErr(w, 502, err.Error())
			return
		}
	}
	limit := 10
	if len(msgs) < limit {
		limit = len(msgs)
	}
	foundCount := 0
	for i := 0; i < limit; i++ {
		m := msgs[i]
		var plain, rawHTML string
		if cb, ok := s.cache.GetBody(acc.ID, folder, m.UID); ok {
			plain, rawHTML = cb.Plain, cb.HTML
		} else {
			err := s.pool.WithBackgroundClient(acc, pw, func(c *imap.Client) error {
				var e error
				plain, rawHTML, e = c.FetchBody(folder, m.UID)
				return e
			})
			if err != nil {
				continue
			}
			hl := extractHighlights(m.Subject, plain, rawHTML)
			s.cache.SetBody(acc.ID, folder, m.UID, store.CachedBody{Plain: plain, HTML: rawHTML, Highlights: hl})
		}
		hl := extractHighlights(m.Subject, plain, rawHTML)
		if len(hl) > 0 {
			if s.recordReminders(acc, m, hl) {
				foundCount += len(hl)
			}
		}
	}
	list := s.cache.ListReminders()
	s.broadcast(sseEvent{Type: "reminders", Data: list})
	writeJSON(w, map[string]any{"reminders": list, "added": foundCount})
}

func (s *Server) handleSend(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeErr(w, 405, "仅支持 POST")
		return
	}
	var req struct {
		AccountID string `json:"accountId"`
		To        string `json:"to"`
		Cc        string `json:"cc"`
		Subject   string `json:"subject"`
		Body      string `json:"body"`
	}
	if err := json.NewDecoder(io.LimitReader(r.Body, 2<<20)).Decode(&req); err != nil {
		writeErr(w, 400, err.Error())
		return
	}
	acc, pw, err := s.accountByID(req.AccountID)
	if err != nil {
		writeErr(w, 400, err.Error())
		return
	}
	if err := smtp.Send(acc, pw, models.SplitAddresses(req.To), models.SplitAddresses(req.Cc), req.Subject, req.Body); err != nil {
		writeErr(w, 502, err.Error())
		return
	}
	writeJSON(w, map[string]any{"ok": true})
}

func (s *Server) handleSettings(w http.ResponseWriter, r *http.Request) {
	if r.Method == http.MethodGet {
		writeJSON(w, s.store.LoadSettings())
		return
	}
	var st models.Settings
	if err := json.NewDecoder(r.Body).Decode(&st); err != nil {
		writeErr(w, 400, err.Error())
		return
	}
	if err := s.store.SaveSettings(st); err != nil {
		writeErr(w, 500, err.Error())
		return
	}
	s.wakePoller()
	writeJSON(w, st)
}

func (s *Server) handleTestNotify(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeErr(w, 405, "仅支持 POST")
		return
	}
	st := s.store.LoadSettings()
	title := "[验证码 482910] MailDeck 测试提醒"
	body := "验证码：482910（有效期 10 分钟） · 主题：自动提取重要信息已开启"
	if !st.AutoExtractReminders {
		title = "MailDeck 新邮件提醒"
		body = "桌面通知已启用，收到新邮件时会在这里提醒你。"
	}
	if err := notify.Send(title, body, st.NotificationSound); err != nil {
		writeErr(w, 500, "发送测试通知失败："+err.Error())
		return
	}
	writeJSON(w, map[string]any{"ok": true})
}

func (s *Server) wakePoller() {
	select {
	case s.settingsWake <- struct{}{}:
	default:
	}
}

func (s *Server) backfillRemindersFromCache() {
	st := s.store.LoadSettings()
	if !st.AutoExtractReminders {
		return
	}
	accounts, err := s.store.LoadAccounts()
	if err != nil {
		return
	}
	for _, acc := range accounts {
		msgs, _, ok := s.cache.GetMessages(acc.ID, "INBOX")
		if !ok {
			continue
		}
		for _, m := range msgs {
			cb, ok := s.cache.GetBody(acc.ID, "INBOX", m.UID)
			if !ok {
				continue
			}
			hl := extractHighlights(m.Subject, cb.Plain, cb.HTML)
			if len(hl) > 0 {
				if len(cb.Highlights) != len(hl) {
					cb.Highlights = hl
					s.cache.SetBody(acc.ID, "INBOX", m.UID, cb)
				}
				_ = s.recordReminders(acc, m, hl)
			}
		}
	}
}

func (s *Server) syncIDLEWatchers() {
	accounts, err := s.store.LoadAccounts()
	if err != nil {
		return
	}
	active := map[string]bool{}
	for _, acc := range accounts {
		active[acc.ID] = true
		s.ensureIDLEWatcher(acc.ID)
	}
	s.idleMu.Lock()
	for id, cancel := range s.idleCancels {
		if !active[id] {
			cancel()
			delete(s.idleCancels, id)
		}
	}
	s.idleMu.Unlock()
}

func (s *Server) ensureIDLEWatcher(accountID string) {
	s.idleMu.Lock()
	if _, exists := s.idleCancels[accountID]; exists {
		s.idleMu.Unlock()
		return
	}
	ctx, cancel := context.WithCancel(context.Background())
	s.idleCancels[accountID] = cancel
	s.idleMu.Unlock()
	go s.watchAccountIDLE(ctx, accountID)
}

func (s *Server) stopIDLEWatcher(accountID string) {
	s.idleMu.Lock()
	if cancel, ok := s.idleCancels[accountID]; ok {
		cancel()
		delete(s.idleCancels, accountID)
	}
	s.idleMu.Unlock()
}

func (s *Server) restartIDLEWatcher(accountID string) {
	s.stopIDLEWatcher(accountID)
	s.ensureIDLEWatcher(accountID)
}

// watchAccountIDLE maintains a dedicated RFC 2177 IMAP IDLE push socket for instant (<1s)
// new-mail arrival, SSE UI update, important-info extraction, and desktop notifications.
func (s *Server) watchAccountIDLE(ctx context.Context, accountID string) {
	backoff := 2 * time.Second
	for {
		if ctx.Err() != nil {
			return
		}
		acc, pw, err := s.accountByID(accountID)
		if err != nil {
			select {
			case <-ctx.Done():
				return
			case <-time.After(15 * time.Second):
				continue
			}
		}

		c, err := imap.ConnectAndLogin(acc, pw)
		if err != nil {
			select {
			case <-ctx.Done():
				return
			case <-time.After(backoff):
			}
			if backoff < 30*time.Second {
				backoff *= 2
			}
			continue
		}
		backoff = 2 * time.Second

		// Prime baseline UID on connect so we detect every new message immediately.
		if msgs, total, err := c.FetchRecent(acc, "INBOX", s.store.LoadSettings().FetchLimit); err == nil {
			s.processSyncedInbox(acc, pw, c, msgs, total)
		}

		if !c.SupportsIDLE() {
			c.Logout()
			// Server doesn't advertise IDLE; rely on fallback poller and re-check later.
			select {
			case <-ctx.Done():
				return
			case <-time.After(5 * time.Minute):
				continue
			}
		}

		for ctx.Err() == nil {
			// Recycle IDLE every 2 minutes so waking from sleep recovers dead NAT sockets quickly.
			gotEvent, _, idleErr := c.IdleOnce(ctx, "INBOX", 2*time.Minute)
			if idleErr != nil {
				_ = c.Close()
				break
			}
			if gotEvent {
				limit := s.store.LoadSettings().FetchLimit
				if msgs, total, err := c.FetchRecent(acc, "INBOX", limit); err == nil {
					s.processSyncedInbox(acc, pw, c, msgs, total)
				} else {
					_ = c.Close()
					break
				}
			}
		}
	}
}

func (s *Server) processSyncedInbox(acc models.Account, pw string, c *imap.Client, msgs []models.MessageSummary, total int) {
	if len(msgs) == 0 {
		return
	}
	maxUID := 0
	for _, m := range msgs {
		if u, err := strconv.Atoi(m.UID); err == nil && u > maxUID {
			maxUID = u
		}
	}
	if maxUID == 0 {
		return
	}
	s.uidMu.Lock()
	prev := s.lastUID[acc.ID]
	if maxUID > prev {
		s.lastUID[acc.ID] = maxUID
	}
	s.uidMu.Unlock()

	// Always update cache on fresh sync; broadcast immediately whenever new mail arrived.
	s.attachCodesToSummaries(acc.ID, "INBOX", msgs)
	s.cache.SetMessages(acc.ID, "INBOX", msgs, total)
	if prev == 0 || maxUID <= prev {
		return
	}

	st := s.store.LoadSettings()
	sent := 0
	remChanged := false
	for i := range msgs {
		m := &msgs[i]
		u, err := strconv.Atoi(m.UID)
		if err != nil || u <= prev || m.IsRead {
			continue
		}
		title, body := m.SenderName, m.Subject
		if st.AutoExtractReminders {
			var plain, rawHTML string
			if cb, ok := s.cache.GetBody(acc.ID, "INBOX", m.UID); ok {
				plain, rawHTML = cb.Plain, cb.HTML
			} else if c != nil {
				plain, rawHTML, _ = c.FetchBody("INBOX", m.UID)
			} else {
				_ = s.pool.WithBackgroundClient(acc, pw, func(bc *imap.Client) error {
					var e error
					plain, rawHTML, e = bc.FetchBody("INBOX", m.UID)
					return e
				})
			}
			items := extractItems(m.Subject, plain, rawHTML)
			hl := toHighlights(items)
			if plain != "" || rawHTML != "" {
				s.cache.SetBody(acc.ID, "INBOX", m.UID, store.CachedBody{
					Plain:      plain,
					HTML:       rawHTML,
					Highlights: hl,
				})
			}
			if len(items) > 0 {
				if items[0].Kind == extract.KindCode {
					m.Code = items[0].Value
				}
				title, body = extract.NotificationText(m.SenderName, m.Subject, items)
				if s.recordReminders(acc, *m, hl) {
					remChanged = true
				}
			}
		}
		if st.NotificationsEnabled {
			_ = notify.Send(title, body, st.NotificationSound)
		}
		sent++
		if sent >= 3 {
			break
		}
	}
	// Save & broadcast AFTER extracting codes so row #1 arrives with m.Code already populated!
	s.cache.SetMessages(acc.ID, "INBOX", msgs, total)
	s.broadcast(sseEvent{Type: "new_mail", Data: map[string]any{
		"accountId": acc.ID,
		"folder":    "INBOX",
		"messages":  msgs,
		"total":     total,
	}})
	if remChanged {
		s.broadcast(sseEvent{Type: "reminders", Data: s.cache.ListReminders()})
	}
}

func (s *Server) runReminderPoller() {
	for {
		st := s.store.LoadSettings()
		secs := st.EffectiveCheckSeconds()
		if secs <= 0 {
			secs = 30
		}
		if secs < 15 {
			secs = 15
		}
		select {
		case <-time.After(time.Duration(secs) * time.Second):
			s.checkNewMailOnce(st)
		case <-s.settingsWake:
			s.syncIDLEWatchers()
		}
	}
}

func (s *Server) checkNewMailOnce(st models.Settings) {
	accounts, err := s.store.LoadAccounts()
	if err != nil {
		return
	}
	for _, acc := range accounts {
		pw, err := s.store.Password(acc.ID)
		if err != nil || pw == "" {
			continue
		}
		var msgs []models.MessageSummary
		var total int
		err = s.pool.WithBackgroundClient(acc, pw, func(c *imap.Client) error {
			var e error
			msgs, total, e = c.FetchRecent(acc, "INBOX", st.FetchLimit)
			return e
		})
		if err != nil || len(msgs) == 0 {
			continue
		}
		s.processSyncedInbox(acc, pw, nil, msgs, total)
	}
}

func extractItems(subject, plain, rawHTML string) []extract.Item {
	body := strings.TrimSpace(plain)
	items := extract.Extract(subject, body)
	// If plain text didn't yield a verification code, also check stripped HTML (handles HTML-only OTP cards).
	hasCode := false
	for _, it := range items {
		if it.Kind == extract.KindCode {
			hasCode = true
			break
		}
	}
	if !hasCode && rawHTML != "" {
		htmlItems := extract.Extract(subject, mimeutil.StripHTML(rawHTML))
		if len(htmlItems) > len(items) {
			return htmlItems
		}
		for _, it := range htmlItems {
			if it.Kind == extract.KindCode {
				return htmlItems
			}
		}
	}
	return items
}

func toHighlights(items []extract.Item) []models.Highlight {
	if len(items) == 0 {
		return nil
	}
	out := make([]models.Highlight, 0, len(items))
	for _, it := range items {
		out = append(out, models.Highlight{
			Kind:     string(it.Kind),
			Label:    it.Label,
			Value:    it.Value,
			Detail:   it.Detail,
			Priority: it.Priority,
		})
	}
	return out
}

func extractHighlights(subject, plain, rawHTML string) []models.Highlight {
	return toHighlights(extractItems(subject, plain, rawHTML))
}

func (s *Server) recordReminders(acc models.Account, msg models.MessageSummary, hl []models.Highlight) bool {
	if len(hl) == 0 {
		return false
	}
	created := msg.UnixDate
	if created <= 0 {
		created = time.Now().Unix()
	}
	var rems []models.Reminder
	for _, h := range hl {
		rems = append(rems, models.Reminder{
			ID:          fmt.Sprintf("%s|%s|%s|%s|%s", acc.ID, msg.Folder, msg.UID, h.Kind, h.Value),
			AccountID:   acc.ID,
			AccountMail: acc.Email,
			Folder:      msg.Folder,
			UID:         msg.UID,
			SenderName:  msg.SenderName,
			Subject:     msg.Subject,
			Kind:        h.Kind,
			Label:       h.Label,
			Value:       h.Value,
			Detail:      h.Detail,
			Priority:    h.Priority,
			CreatedAt:   created,
			Done:        false,
		})
	}
	return s.cache.UpsertReminders(rems)
}

func (s *Server) lookupMessageSummary(accountID, folder, uid string) (models.MessageSummary, bool) {
	if msgs, _, ok := s.cache.GetMessages(accountID, folder); ok {
		for _, m := range msgs {
			if m.UID == uid {
				return m, true
			}
		}
	}
	return models.MessageSummary{}, false
}

func (s *Server) lookupMessageSubject(accountID, folder, uid string) string {
	if m, ok := s.lookupMessageSummary(accountID, folder, uid); ok {
		return m.Subject
	}
	return ""
}

func (s *Server) handleExport(w http.ResponseWriter, r *http.Request) {
	incPW := r.URL.Query().Get("passwords") != "0"
	incSettings := r.URL.Query().Get("settings") != "0"
	data, _, err := transfer.Export(s.store, incPW, incSettings)
	if err != nil {
		writeErr(w, 500, err.Error())
		return
	}
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.Header().Set("Content-Disposition", `attachment; filename="MailDeck-config.json"`)
	_, _ = w.Write(data)
}

func (s *Server) handleImport(w http.ResponseWriter, r *http.Request) {
	data, err := io.ReadAll(io.LimitReader(r.Body, 5<<20))
	if err != nil {
		writeErr(w, 400, err.Error())
		return
	}
	summary, err := transfer.ImportBytes(s.store, data)
	if err != nil {
		writeErr(w, 400, err.Error())
		return
	}
	s.syncIDLEWatchers()
	s.wakePoller()
	writeJSON(w, map[string]any{"ok": true, "summary": summary, "message": summary.String()})
}

func (s *Server) accountByID(id string) (models.Account, string, error) {
	accounts, err := s.store.LoadAccounts()
	if err != nil {
		return models.Account{}, "", err
	}
	for _, a := range accounts {
		if a.ID == id {
			pw, err := s.store.Password(a.ID)
			if err != nil {
				return models.Account{}, "", err
			}
			if pw == "" {
				return models.Account{}, "", fmt.Errorf("账号 %s 缺少授权码或密码", a.Email)
			}
			return a, pw, nil
		}
	}
	return models.Account{}, "", fmt.Errorf("未找到指定账号")
}

func writeJSON(w http.ResponseWriter, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	_ = json.NewEncoder(w).Encode(v)
}

func writeErr(w http.ResponseWriter, code int, msg string) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(map[string]any{"error": msg})
}
