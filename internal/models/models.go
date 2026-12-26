package models

import (
	"fmt"
	"strings"
	"time"
)

type SecurityMode string

const (
	SecuritySSL      SecurityMode = "ssl"
	SecuritySTARTTLS SecurityMode = "starttls"
)

type ProviderPreset string

const (
	ProviderQQ         ProviderPreset = "qq"
	ProviderQQExmail   ProviderPreset = "qqExmail"
	ProviderNetease163 ProviderPreset = "netease163"
	ProviderNetease126 ProviderPreset = "netease126"
	ProviderGmail      ProviderPreset = "gmail"
	ProviderOutlook    ProviderPreset = "outlook"
	ProviderICloud     ProviderPreset = "icloud"
	ProviderAliyun     ProviderPreset = "aliyun"
	ProviderFeishu     ProviderPreset = "feishu"
	ProviderCustom     ProviderPreset = "custom"
)

type PresetInfo struct {
	ID           ProviderPreset `json:"id"`
	DisplayName  string         `json:"displayName"`
	SMTPHost     string         `json:"smtpHost"`
	SMTPPort     int            `json:"smtpPort"`
	SMTPSecurity SecurityMode   `json:"smtpSecurity"`
	IMAPHost     string         `json:"imapHost"`
	IMAPPort     int            `json:"imapPort"`
	IMAPSecurity SecurityMode   `json:"imapSecurity"`
	AuthHint     string         `json:"authHint"`
}

var AllPresets = []PresetInfo{
	{ProviderQQ, "QQ 邮箱", "smtp.qq.com", 465, SecuritySSL, "imap.qq.com", 993, SecuritySSL, "请填写 QQ 邮箱 16 位授权码（非登录密码），并在网页端开启 IMAP/SMTP 服务。"},
	{ProviderQQExmail, "QQ 企业邮", "smtp.exmail.qq.com", 465, SecuritySSL, "imap.exmail.qq.com", 993, SecuritySSL, "请填写客户端授权密码或专用密码。"},
	{ProviderNetease163, "163 邮箱", "smtp.163.com", 465, SecuritySSL, "imap.163.com", 993, SecuritySSL, "请填写网易邮箱客户端授权密码。"},
	{ProviderNetease126, "126 邮箱", "smtp.126.com", 465, SecuritySSL, "imap.126.com", 993, SecuritySSL, "请填写网易邮箱客户端授权密码。"},
	{ProviderGmail, "Gmail", "smtp.gmail.com", 465, SecuritySSL, "imap.gmail.com", 993, SecuritySSL, "需开启两步验证后生成「应用专用密码」。"},
	{ProviderOutlook, "Outlook", "smtp.office365.com", 587, SecuritySTARTTLS, "outlook.office365.com", 993, SecuritySSL, "如开启安全限制，需应用密码或相应客户端授权。"},
	{ProviderICloud, "iCloud", "smtp.mail.me.com", 587, SecuritySTARTTLS, "imap.mail.me.com", 993, SecuritySSL, "请在 appleid.apple.com 生成「App 专用密码」。"},
	{ProviderAliyun, "阿里企业邮", "smtp.qiye.aliyun.com", 465, SecuritySSL, "imap.qiye.aliyun.com", 993, SecuritySSL, "如企业启用了客户端专用密码，请填入专用密码。"},
	{ProviderFeishu, "飞书邮箱", "smtp.feishu.cn", 465, SecuritySSL, "imap.feishu.cn", 993, SecuritySSL, "如企业启用了客户端专用密码，请填入专用密码。"},
	{ProviderCustom, "自定义", "", 465, SecuritySSL, "", 993, SecuritySSL, "填写服务器要求的密码或授权码。"},
}

func LookupPreset(p ProviderPreset) PresetInfo {
	for _, info := range AllPresets {
		if info.ID == p {
			return info
		}
	}
	return AllPresets[len(AllPresets)-1]
}

func InferPresetForEmail(email string) ProviderPreset {
	lower := strings.ToLower(strings.TrimSpace(email))
	switch {
	case strings.HasSuffix(lower, "@qq.com"), strings.HasSuffix(lower, "@foxmail.com"):
		return ProviderQQ
	case strings.HasSuffix(lower, "@163.com"):
		return ProviderNetease163
	case strings.HasSuffix(lower, "@126.com"):
		return ProviderNetease126
	case strings.HasSuffix(lower, "@gmail.com"), strings.HasSuffix(lower, "@googlemail.com"):
		return ProviderGmail
	case strings.HasSuffix(lower, "@outlook.com"), strings.HasSuffix(lower, "@hotmail.com"), strings.HasSuffix(lower, "@live.com"):
		return ProviderOutlook
	case strings.HasSuffix(lower, "@icloud.com"), strings.HasSuffix(lower, "@me.com"), strings.HasSuffix(lower, "@mac.com"):
		return ProviderICloud
	case strings.Contains(lower, "feishu"):
		return ProviderFeishu
	case strings.Contains(lower, "aliyun"):
		return ProviderAliyun
	default:
		return ProviderCustom
	}
}

type Account struct {
	ID           string         `json:"id"`
	Email        string         `json:"email"`
	DisplayName  string         `json:"displayName"`
	Provider     ProviderPreset `json:"provider"`
	IMAPHost     string         `json:"imapHost"`
	IMAPPort     int            `json:"imapPort"`
	IMAPSecurity SecurityMode   `json:"imapSecurity"`
	SMTPHost     string         `json:"smtpHost"`
	SMTPPort     int            `json:"smtpPort"`
	SMTPSecurity SecurityMode   `json:"smtpSecurity"`
	Username     string         `json:"username,omitempty"`
}

func (a Account) EffectiveUsername() string {
	u := strings.TrimSpace(a.Username)
	if u != "" {
		return u
	}
	return strings.TrimSpace(a.Email)
}

func (a Account) EffectiveDisplayName() string {
	d := strings.TrimSpace(a.DisplayName)
	if d != "" {
		return d
	}
	return strings.TrimSpace(a.Email)
}

func (a Account) ProviderName() string {
	return LookupPreset(a.Provider).DisplayName
}

type Folder struct {
	Name        string `json:"name"`
	DisplayName string `json:"displayName"`
}

type MessageSummary struct {
	AccountID      string `json:"accountId"`
	Folder         string `json:"folder"`
	UID            string `json:"uid"`
	SequenceNumber int    `json:"sequenceNumber"`
	Subject        string `json:"subject"`
	From           string `json:"from"`
	SenderName     string `json:"senderName"`
	SenderEmail    string `json:"senderEmail"`
	To             string `json:"to"`
	Cc             string `json:"cc"`
	RawDate        string `json:"rawDate"`
	FormattedDate  string `json:"formattedDate"`
	UnixDate       int64  `json:"unixDate"`
	IsRead         bool   `json:"isRead"`
	Code           string `json:"code,omitempty"`
}

type Highlight struct {
	Kind     string `json:"kind"`
	Label    string `json:"label"`
	Value    string `json:"value"`
	Detail   string `json:"detail,omitempty"`
	Priority int    `json:"priority"`
}

type Reminder struct {
	ID          string `json:"id"`
	AccountID   string `json:"accountId"`
	AccountMail string `json:"accountEmail,omitempty"`
	Folder      string `json:"folder"`
	UID         string `json:"uid"`
	SenderName  string `json:"senderName"`
	Subject     string `json:"subject"`
	Kind        string `json:"kind"`
	Label       string `json:"label"`
	Value       string `json:"value"`
	Detail      string `json:"detail,omitempty"`
	Priority    int    `json:"priority"`
	CreatedAt   int64  `json:"createdAt"`
	Done        bool   `json:"done"`
}

type MessageBody struct {
	AccountID             string      `json:"accountId"`
	AccountEmail          string      `json:"accountEmail"`
	Folder                string      `json:"folder"`
	UID                   string      `json:"uid"`
	Plain                 string      `json:"plain"`
	HTML                  string      `json:"html,omitempty"`
	SanitizedHTML         string      `json:"sanitizedHtml,omitempty"`
	BlockedRemoteImages   int         `json:"blockedRemoteImages"`
	SuspectedPixels       int         `json:"suspectedPixels"`
	StrippedDangerousTags int         `json:"strippedDangerousTags"`
	Highlights            []Highlight `json:"highlights,omitempty"`
	Cached                bool        `json:"cached,omitempty"`
}

type Settings struct {
	DefaultPlainText     bool   `json:"defaultPlainText"`
	FetchLimit           int    `json:"fetchLimit"`
	NotificationsEnabled bool   `json:"notificationsEnabled"`
	NotificationSound    bool   `json:"notificationSound"`
	CheckIntervalMinutes int    `json:"checkIntervalMinutes"`
	CheckIntervalSeconds int    `json:"checkIntervalSeconds"`
	AutoExtractReminders bool   `json:"autoExtractReminders"`
	TranslateTargetLang  string `json:"translateTargetLang"`
	TranslateAPIBase     string `json:"translateApiBase,omitempty"`
	TranslateAPIKey      string `json:"translateApiKey,omitempty"`
	TranslateModel       string `json:"translateModel,omitempty"`
}

func DefaultSettings() Settings {
	return Settings{
		DefaultPlainText:     true,
		FetchLimit:           35,
		NotificationsEnabled: true,
		NotificationSound:    true,
		CheckIntervalMinutes: 1,
		CheckIntervalSeconds: 15,
		AutoExtractReminders: true,
		TranslateTargetLang:  "zh-CN",
	}
}

func (s Settings) EffectiveCheckSeconds() int {
	if s.CheckIntervalSeconds > 0 {
		return s.CheckIntervalSeconds
	}
	if s.CheckIntervalMinutes > 0 {
		return s.CheckIntervalMinutes * 60
	}
	return 0
}

func FormatDisplayDate(t time.Time, raw string) string {
	if t.IsZero() {
		return raw
	}
	now := time.Now()
	tLocal := t.In(now.Location())
	y1, m1, d1 := tLocal.Date()
	y2, m2, d2 := now.Date()
	if y1 == y2 && m1 == m2 && d1 == d2 {
		return tLocal.Format("15:04")
	}
	yesterday := now.AddDate(0, 0, -1)
	yy, ym, yd := yesterday.Date()
	if y1 == yy && m1 == ym && d1 == yd {
		return "昨天 " + tLocal.Format("15:04")
	}
	if y1 == y2 {
		return tLocal.Format("01/02 15:04")
	}
	return tLocal.Format("2006/01/02")
}

func ParseSender(from string) (name, email string) {
	trimmed := strings.TrimSpace(from)
	if start := strings.Index(trimmed, "<"); start >= 0 {
		if end := strings.Index(trimmed[start:], ">"); end > 0 {
			email = strings.TrimSpace(trimmed[start+1 : start+end])
			name = strings.Trim(strings.TrimSpace(trimmed[:start]), `"'`)
			if name == "" {
				name = email
			}
			return name, email
		}
	}
	if trimmed == "" {
		return "未知发件人", ""
	}
	return trimmed, trimmed
}

func SplitAddresses(raw string) []string {
	replacer := strings.NewReplacer(";", ",", "，", ",", "；", ",")
	parts := strings.Split(replacer.Replace(raw), ",")
	out := make([]string, 0, len(parts))
	for _, p := range parts {
		t := strings.TrimSpace(p)
		if t != "" {
			out = append(out, t)
		}
	}
	return out
}

func JoinAddr(host string, port int) string {
	return fmt.Sprintf("%s:%d", strings.TrimSpace(host), port)
}
