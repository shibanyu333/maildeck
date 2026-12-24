package web

import (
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

	"github.com/shibanyu333/maildeck/internal/imap"
	"github.com/shibanyu333/maildeck/internal/models"
	"github.com/shibanyu333/maildeck/internal/notify"
	"github.com/shibanyu333/maildeck/internal/privacy"
	"github.com/shibanyu333/maildeck/internal/smtp"
	"github.com/shibanyu333/maildeck/internal/store"
	"github.com/shibanyu333/maildeck/internal/transfer"
)

//go:embed static/index.html
var staticFS embed.FS

type Server struct {
	store   *store.Store
	token   string
	uidMu   sync.Mutex
	lastUID map[string]int
}

func Serve(st *store.Store, addr string, openBrowser bool) error {
	var tb [24]byte
	_, _ = rand.Read(tb[:])
	token := hex.EncodeToString(tb[:])

	s := &Server{
		store:   st,
		token:   token,
		lastUID: map[string]int{},
	}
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
	mux.HandleFunc("/api/accounts", s.auth(s.handleAccounts))
	mux.HandleFunc("/api/accounts/test", s.auth(s.handleTestAccount))
	mux.HandleFunc("/api/accounts/delete", s.auth(s.handleDeleteAccount))
	mux.HandleFunc("/api/folders", s.auth(s.handleFolders))
	mux.HandleFunc("/api/messages", s.auth(s.handleMessages))
	mux.HandleFunc("/api/message", s.auth(s.handleMessageBody))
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
		"accounts": views,
		"presets":  models.AllPresets,
		"settings": s.store.LoadSettings(),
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
	writeJSON(w, map[string]any{"ok": true, "account": acc})
}

func (s *Server) handleDeleteAccount(w http.ResponseWriter, r *http.Request) {
	var req struct {
		ID string `json:"id"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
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
	writeJSON(w, map[string]any{"ok": true})
}

func (s *Server) handleTestAccount(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Account  models.Account `json:"account"`
		Password string         `json:"password"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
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
	acc, pw, err := s.accountByID(r.URL.Query().Get("accountId"))
	if err != nil {
		writeErr(w, 400, err.Error())
		return
	}
	c, err := imap.ConnectAndLogin(acc, pw)
	if err != nil {
		writeErr(w, 502, err.Error())
		return
	}
	defer c.Logout()
	folders, err := c.ListFolders()
	if err != nil {
		writeErr(w, 502, err.Error())
		return
	}
	writeJSON(w, map[string]any{"folders": folders})
}

func (s *Server) handleMessages(w http.ResponseWriter, r *http.Request) {
	acc, pw, err := s.accountByID(r.URL.Query().Get("accountId"))
	if err != nil {
		writeErr(w, 400, err.Error())
		return
	}
	folder := r.URL.Query().Get("folder")
	if folder == "" {
		folder = "INBOX"
	}
	limit := s.store.LoadSettings().FetchLimit
	if v, err := strconv.Atoi(r.URL.Query().Get("limit")); err == nil && v > 0 {
		limit = v
	}
	query := strings.TrimSpace(r.URL.Query().Get("q"))

	c, err := imap.ConnectAndLogin(acc, pw)
	if err != nil {
		writeErr(w, 502, err.Error())
		return
	}
	defer c.Logout()

	var msgs []models.MessageSummary
	var total int
	if query != "" {
		msgs, total, err = c.Search(acc, folder, query, limit)
	} else {
		msgs, total, err = c.FetchRecent(acc, folder, limit)
	}
	if err != nil {
		writeErr(w, 502, err.Error())
		return
	}
	writeJSON(w, map[string]any{"messages": msgs, "total": total, "query": query})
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

	c, err := imap.ConnectAndLogin(acc, pw)
	if err != nil {
		writeErr(w, 502, err.Error())
		return
	}
	defer c.Logout()

	plain, rawHTML, err := c.FetchBody(folder, uid)
	if err != nil {
		writeErr(w, 502, err.Error())
		return
	}
	if !allowRemote {
		_ = c.MarkRead(folder, uid)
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
	})
}

func (s *Server) handleSend(w http.ResponseWriter, r *http.Request) {
	var req struct {
		AccountID string `json:"accountId"`
		To        string `json:"to"`
		Cc        string `json:"cc"`
		Subject   string `json:"subject"`
		Body      string `json:"body"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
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
	writeJSON(w, st)
}

func (s *Server) handleTestNotify(w http.ResponseWriter, r *http.Request) {
	st := s.store.LoadSettings()
	if err := notify.Send("MailDeck 新邮件提醒", "桌面通知已启用，收到新邮件时会在这里提醒你。", st.NotificationSound); err != nil {
		writeErr(w, 500, "发送测试通知失败："+err.Error())
		return
	}
	writeJSON(w, map[string]any{"ok": true})
}

func (s *Server) runReminderPoller() {
	for {
		st := s.store.LoadSettings()
		interval := st.CheckIntervalMinutes
		if !st.NotificationsEnabled || interval <= 0 {
			time.Sleep(15 * time.Second)
			continue
		}
		s.checkNewMailOnce(st)
		time.Sleep(time.Duration(interval) * time.Minute)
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
		c, err := imap.ConnectAndLogin(acc, pw)
		if err != nil {
			continue
		}
		msgs, _, err := c.FetchRecent(acc, "INBOX", 15)
		c.Logout()
		if err != nil || len(msgs) == 0 {
			continue
		}
		maxUID := 0
		for _, m := range msgs {
			if u, err := strconv.Atoi(m.UID); err == nil && u > maxUID {
				maxUID = u
			}
		}
		if maxUID == 0 {
			continue
		}
		s.uidMu.Lock()
		prev := s.lastUID[acc.ID]
		s.lastUID[acc.ID] = maxUID
		s.uidMu.Unlock()
		if prev == 0 || maxUID <= prev {
			continue
		}
		sent := 0
		for _, m := range msgs {
			u, err := strconv.Atoi(m.UID)
			if err != nil || u <= prev || m.IsRead {
				continue
			}
			_ = notify.Send(m.SenderName, m.Subject, st.NotificationSound)
			sent++
			if sent >= 3 {
				break
			}
		}
	}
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
