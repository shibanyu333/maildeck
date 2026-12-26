package transfer

import (
	"encoding/json"
	"fmt"
	"os"
	"strings"
	"time"

	"github.com/shibanyu333/maildeck/internal/models"
	"github.com/shibanyu333/maildeck/internal/store"
)

type ExportedAccount struct {
	ID           string                `json:"id,omitempty"`
	Email        string                `json:"email"`
	DisplayName  string                `json:"displayName,omitempty"`
	Provider     models.ProviderPreset `json:"provider,omitempty"`
	IMAPHost     string                `json:"imapHost,omitempty"`
	IMAPPort     int                   `json:"imapPort,omitempty"`
	IMAPSecurity models.SecurityMode   `json:"imapSecurity,omitempty"`
	SMTPHost     string                `json:"smtpHost,omitempty"`
	SMTPPort     int                   `json:"smtpPort,omitempty"`
	SMTPSecurity models.SecurityMode   `json:"smtpSecurity,omitempty"`
	Username     string                `json:"username,omitempty"`
	Password     string                `json:"password,omitempty"`
}

type Bundle struct {
	Version    int               `json:"version"`
	ExportedAt string            `json:"exportedAt"`
	Settings   *models.Settings  `json:"settings,omitempty"`
	Accounts   []ExportedAccount `json:"accounts"`
}

type ImportSummary struct {
	Added           int  `json:"added"`
	Updated         int  `json:"updated"`
	Skipped         int  `json:"skipped"`
	AppliedSettings bool `json:"appliedSettings"`
}

func (s ImportSummary) String() string {
	var parts []string
	if s.Added > 0 {
		parts = append(parts, fmt.Sprintf("新增 %d 个", s.Added))
	}
	if s.Updated > 0 {
		parts = append(parts, fmt.Sprintf("更新 %d 个", s.Updated))
	}
	if s.Skipped > 0 {
		parts = append(parts, fmt.Sprintf("跳过 %d 条无效项", s.Skipped))
	}
	if s.AppliedSettings {
		parts = append(parts, "已同步偏好设置")
	}
	if len(parts) == 0 {
		return "未发现可导入的账号。"
	}
	return "导入完成：" + strings.Join(parts, "，")
}

func Export(st *store.Store, includePasswords, includeSettings bool) ([]byte, int, error) {
	accounts, err := st.LoadAccounts()
	if err != nil {
		return nil, 0, err
	}
	creds, err := st.LoadCredentials()
	if err != nil {
		return nil, 0, err
	}
	exported := make([]ExportedAccount, 0, len(accounts))
	for _, a := range accounts {
		pw := ""
		if includePasswords {
			pw = creds[a.ID]
		}
		exported = append(exported, ExportedAccount{
			ID:           a.ID,
			Email:        a.Email,
			DisplayName:  a.DisplayName,
			Provider:     a.Provider,
			IMAPHost:     a.IMAPHost,
			IMAPPort:     a.IMAPPort,
			IMAPSecurity: a.IMAPSecurity,
			SMTPHost:     a.SMTPHost,
			SMTPPort:     a.SMTPPort,
			SMTPSecurity: a.SMTPSecurity,
			Username:     a.Username,
			Password:     pw,
		})
	}
	var settingsPtr *models.Settings
	if includeSettings {
		s := st.LoadSettings()
		if !includePasswords {
			s.TranslateAPIKey = ""
		}
		settingsPtr = &s
	}
	b := Bundle{
		Version:    1,
		ExportedAt: time.Now().Format(time.RFC3339),
		Settings:   settingsPtr,
		Accounts:   exported,
	}
	data, err := json.MarshalIndent(b, "", "  ")
	return data, len(exported), err
}

func WriteSecureFile(path string, data []byte) error {
	if err := os.WriteFile(path, data, 0o600); err != nil {
		return err
	}
	return os.Chmod(path, 0o600)
}

func ImportBytes(st *store.Store, data []byte) (ImportSummary, error) {
	var parsed []ExportedAccount
	var settings *models.Settings

	var bundle Bundle
	if err := json.Unmarshal(data, &bundle); err == nil && (len(bundle.Accounts) > 0 || bundle.Settings != nil) {
		parsed = bundle.Accounts
		settings = bundle.Settings
	} else {
		var arr []ExportedAccount
		if err := json.Unmarshal(data, &arr); err == nil && len(arr) > 0 {
			parsed = arr
		} else {
			parsed = parseDelimited(string(data))
		}
	}

	if len(parsed) == 0 && settings == nil {
		return ImportSummary{}, fmt.Errorf("无法识别配置文件格式，请使用 JSON、账号数组 JSON 或「邮箱,授权码」CSV/TXT 文件")
	}

	existing, err := st.LoadAccounts()
	if err != nil {
		return ImportSummary{}, err
	}
	var summary ImportSummary
	for _, item := range parsed {
		email := strings.TrimSpace(item.Email)
		if !strings.Contains(email, "@") {
			summary.Skipped++
			continue
		}
		preset := item.Provider
		if preset == "" {
			preset = models.InferPresetForEmail(email)
		}
		info := models.LookupPreset(preset)
		displayName := strings.TrimSpace(item.DisplayName)
		if displayName == "" {
			if preset == models.ProviderCustom {
				displayName = email
			} else {
				displayName = info.DisplayName
			}
		}
		imapHost := firstNonEmpty(item.IMAPHost, info.IMAPHost)
		imapPort := item.IMAPPort
		if imapPort <= 0 {
			imapPort = info.IMAPPort
		}
		imapSec := item.IMAPSecurity
		if imapSec == "" {
			imapSec = info.IMAPSecurity
		}
		smtpHost := firstNonEmpty(item.SMTPHost, info.SMTPHost)
		smtpPort := item.SMTPPort
		if smtpPort <= 0 {
			smtpPort = info.SMTPPort
		}
		smtpSec := item.SMTPSecurity
		if smtpSec == "" {
			smtpSec = info.SMTPSecurity
		}

		idx := -1
		for i, a := range existing {
			if strings.EqualFold(a.Email, email) {
				idx = i
				break
			}
		}
		if idx >= 0 {
			acc := models.Account{
				ID:           existing[idx].ID,
				Email:        email,
				DisplayName:  displayName,
				Provider:     preset,
				IMAPHost:     imapHost,
				IMAPPort:     imapPort,
				IMAPSecurity: imapSec,
				SMTPHost:     smtpHost,
				SMTPPort:     smtpPort,
				SMTPSecurity: smtpSec,
				Username:     strings.TrimSpace(item.Username),
			}
			existing[idx] = acc
			if item.Password != "" {
				if err := st.SetPassword(acc.ID, item.Password); err != nil {
					return summary, err
				}
			}
			summary.Updated++
		} else {
			id := strings.TrimSpace(item.ID)
			if id == "" {
				id = store.NewID()
			}
			acc := models.Account{
				ID:           id,
				Email:        email,
				DisplayName:  displayName,
				Provider:     preset,
				IMAPHost:     imapHost,
				IMAPPort:     imapPort,
				IMAPSecurity: imapSec,
				SMTPHost:     smtpHost,
				SMTPPort:     smtpPort,
				SMTPSecurity: smtpSec,
				Username:     strings.TrimSpace(item.Username),
			}
			existing = append(existing, acc)
			if item.Password != "" {
				if err := st.SetPassword(acc.ID, item.Password); err != nil {
					return summary, err
				}
			}
			summary.Added++
		}
	}
	if err := st.SaveAccounts(existing); err != nil {
		return summary, err
	}
	if settings != nil {
		if err := st.SaveSettings(*settings); err != nil {
			return summary, err
		}
		summary.AppliedSettings = true
	}
	return summary, nil
}

func parseDelimited(text string) []ExportedAccount {
	var out []ExportedAccount
	normalized := strings.ReplaceAll(text, "\r\n", "\n")
	for _, raw := range strings.Split(normalized, "\n") {
		line := strings.TrimSpace(raw)
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		var parts []string
		switch {
		case strings.Contains(line, ","):
			for _, p := range strings.Split(line, ",") {
				parts = append(parts, strings.Trim(strings.TrimSpace(p), `"'`))
			}
		case strings.Contains(line, "\t"):
			for _, p := range strings.Split(line, "\t") {
				parts = append(parts, strings.TrimSpace(p))
			}
		case strings.Contains(line, "----"):
			for _, p := range strings.Split(line, "----") {
				parts = append(parts, strings.TrimSpace(p))
			}
		case strings.Contains(line, ":"):
			idx := strings.IndexByte(line, ':')
			parts = []string{strings.TrimSpace(line[:idx]), strings.TrimSpace(line[idx+1:])}
		default:
			parts = []string{line}
		}
		if len(parts) == 0 || !strings.Contains(parts[0], "@") {
			continue
		}
		ea := ExportedAccount{Email: parts[0]}
		if len(parts) >= 3 {
			ea.DisplayName = parts[1]
			ea.Password = parts[2]
		} else if len(parts) == 2 {
			ea.Password = parts[1]
		}
		out = append(out, ea)
	}
	return out
}

func firstNonEmpty(a, b string) string {
	if t := strings.TrimSpace(a); t != "" {
		return t
	}
	return strings.TrimSpace(b)
}
