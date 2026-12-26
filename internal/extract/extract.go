package extract

import (
	"fmt"
	"regexp"
	"strings"
)

type Kind string

const (
	KindCode     Kind = "code"
	KindAmount   Kind = "amount"
	KindDeadline Kind = "deadline"
	KindOrder    Kind = "order"
	KindAlert    Kind = "alert"
)

type Item struct {
	Kind     Kind   `json:"kind"`
	Label    string `json:"label"`
	Value    string `json:"value"`
	Detail   string `json:"detail,omitempty"`
	Priority int    `json:"priority"` // higher = more urgent
}

var (
	// Verification codes (Simplified CN + Traditional CN + EN), including standalone-line & subject-prefix OTPs
	reCNCodeNear    = regexp.MustCompile(`(?i)(?:验证码|驗證碼|校验码|校驗碼|动态码|動態碼|安全码|安全碼|登录码|登入碼|登录代码|登入代碼|验证代码|驗證代碼|安全代码|安全代碼|确认码|確認碼|激活码|认证码|認證碼|短信码|提取码|取件码|一次性密码|一次性密碼)[\s:：为為是()（）\[\]【】"“”'‘’\-—]*([A-Za-z0-9]{4,8})\b`)
	reCNCodeBack    = regexp.MustCompile(`(?i)\b([0-9]{4,8})\b[\s()（）\[\]【】"“”'‘’\-—]*(?:是您?的|为您?的|為您?的|是你?的)?[\s\p{Han}A-Za-z0-9]{0,12}(?:验证码|驗證碼|校验码|校驗碼|动态码|動態碼|安全码|安全碼|登录码|登入碼|登录代码|登入代碼|验证代码|驗證代碼|确认码|確認碼)`)
	reENCodeNear    = regexp.MustCompile(`(?i)(?:verification\s+code|security\s+code|login\s+code|sign[- ]in\s+code|access\s+code|passcode|one[- ]time\s+(?:password|code)|otp|2fa\s+code|auth(?:entication)?\s+code|confirm(?:ation)?\s+code)\s*(?:is|:|：|-|—|to\s+continue\s*[:：]?)?\s*[\[\("'*]*([0-9]{4,8}|[0-9]{3}[- ][0-9]{3}|[A-Z0-9]{6,8})[\]\)"'*]*`)
	reENCodeBack    = regexp.MustCompile(`(?i)\b([0-9]{4,8})\b\s*(?:[-–—:]\s*your\s+|is\s+your\s+)(?:[a-z]+\s+){0,3}(?:code|otp|passcode|pin)`)
	reCodeContext   = regexp.MustCompile(`(?i)(?:验证码|驗證碼|校验码|校驗碼|动态码|動態碼|安全码|安全碼|登录码|登入碼|登录代码|登入代碼|验证代码|驗證代碼|一次性密码|一次性密碼|verification\s+code|login\s+code|sign[- ]in\s+code|security\s+code|access\s+code|passcode|one[- ]time\s+(?:password|code)|\botp\b|2fa)`)
	reStandaloneOTP = regexp.MustCompile(`^\s*([0-9]{4,8}|[0-9]{3}[- ][0-9]{3})\s*$`)
	reCodeValid     = regexp.MustCompile(`(?i)(?:(?:有效期|有效|expires?\s+in|valid\s+for)\s*[:：为為]?\s*(\d+\s*(?:分钟|分鐘|小时|小時|秒|min(?:ute)?s?|hours?|hrs?))|(\d+\s*(?:分钟|分鐘|小时|小時|秒))\s*内有效|(\d+\s*(?:分钟|分鐘|小时|小時|秒))\s*內有效)`)

	// Marketing/promo filter (Simplified + Traditional + EN)
	rePromoNoise = regexp.MustCompile(`(?i)(?:first\s+month\s+for|offer\s+ends|limited[- ]time\s+offer|promo\s+code|discount|%\s*off|hours?\s+left|save\s+\$|black\s+friday|holiday\s+sale|special\s+offer|首月仅|首月僅|限时优惠|限時優惠|最後優惠|最后优惠|優惠機會|优惠机会|立减|立減|折扣|特惠|特惠|促销|促銷|秒杀|秒殺)`)

	// Strict Amounts & bills (real invoices / receipts / charges / renewals)
	reAmountKeyword = regexp.MustCompile(`(?i)(?:账单|帳單|发票|發票|扣费|扣費|扣款|实付|實付|应付|應付|已支付|付款成功|续费成功|續費成功|扣款成功|退款|收据|收據|invoice|receipt|billed|charged|amount\s+due|total\s+due|payment\s+received|payment\s+confirmation|statement\s+balance)`)
	reAmountValue   = regexp.MustCompile(`(?i)((?:¥|￥|RMB\s*|CNY\s*|USD\s*|US\$|\$|HK\$|NT\$|TWD\s*|EUR\s*|€|GBP\s*|£)\s*\d{1,3}(?:,\d{3})*(?:\.\d{1,2})?|\d{1,3}(?:,\d{3})*(?:\.\d{1,2})?\s*(?:元|人民币|人民幣|美元|港币|港幣|新台币|新台幣|台币|台幣|USD|CNY|RMB|HKD|TWD|EUR|GBP))`)

	// Strict Deadlines / meetings / schedules (must contain an actual calendar date/time)
	reDeadlineLine = regexp.MustCompile(`(?i)(?:截止|到期|最后期限|最後期限|缴费截止|繳費截止|付款截止|会议时间|會議時間|面试时间|面試時間|预约时间|預約時間|开始时间|開始時間|航班|起飞|起飛|出发时间|出發時間|due\s*(?:date|by|on)|deadline|expires?\s+(?:on|at|by)|valid\s+until|meeting\s*(?:time|at|on)?|interview\s*(?:time|at|on)?|scheduled\s+for|appointment)[\s:：为為]*([^\n。；;]{4,56})`)
	reDatePattern  = regexp.MustCompile(`(?i)(?:20\d{2}[-/.年]\d{1,2}[-/.月]\d{1,2}日?(?:\s+\d{1,2}:\d{2})?|\d{1,2}月\d{1,2}日(?:\s+\d{1,2}:\d{2})?|(?:今天|明天|后天|後天|本周[一二三四五六日天]|下周[一二三四五六日天])\s*\d{1,2}:\d{2}|(?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)[a-z]*\.?\s+\d{1,2}(?:st|nd|rd|th)?,?\s+20\d{2}(?:\s+(?:at\s+)?\d{1,2}(?::\d{2})?\s*(?:am|pm)?)?)`)

	// Order / Tracking / Invoice numbers
	reOrderNear = regexp.MustCompile(`(?i)(?:订单号|訂單號|订单编号|訂單編號|运单号|運單號|快递单号|快遞單號|物流单号|物流單號|提货码|提貨碼|取件码|取件碼|预约号|預約號|order\s*(?:number|no\.?|id|#)|tracking\s*(?:number|no\.?|#)|booking\s*(?:ref|code|id)|confirmation\s*(?:#|number)|invoice\s*(?:#|number|no\.?))[\s:：#为為]*([A-Za-z0-9][A-Za-z0-9\-]{5,26})`)

	// Security / New Login / Unusual Activity / Urgent alerts (CN + TW + EN)
	reAlertPattern = regexp.MustCompile(`(?i)(异地登录|異地登入|异常登录|異常登入|異常登入活動|异常登录活动|新设备登录|新裝置登入|新登录|新登入|登录提醒|登入提醒|密码重置|密碼重設|账号异常|帳號異常|帳戶異常|账号已被|帳號已被|余额不足|餘額不足|即将到期|即將到期|已逾期|欠费|欠費|服务暂停|服務暫停|证书即将过期|憑證即將過期|域名即将到期|域名即將到期|待审批|待審批|紧急通知|緊急通知|安全提醒|安全警告|new\s+sign[- ]?in|new\s+log[- ]?in|new\s+device(?:\s+is\s+using|\s+signed\s+in)?|unusual\s+(?:sign[- ]?in\s+)?activity|suspicious\s+sign[- ]?in|unauthorized|password\s+reset|account\s+suspended|payment\s+failed|past\s+due|overdue|action\s+required|urgent|expiring\s+soon|certificate\s+expir)`)
	reDeviceLine   = regexp.MustCompile(`(?i)(?:Device|App|设备|設備|裝置|应用|應用)\s*[:：]\s*([^\n]{2,50})`)
	reLocLine      = regexp.MustCompile(`(?i)(?:Approximate\s+location|Location|地点|地點|位置|国家/地区|國家/地區)\s*[:：]\s*([^\n]{2,50})`)

	reYearOnly  = regexp.MustCompile(`^(?:19|20)\d{2}$`)
	reOnlyAlpha = regexp.MustCompile(`^[A-Za-z]+$`)
	reSpaces    = regexp.MustCompile(`\s+`)
)

// LooksLikeCodeSubject returns true when a message subject likely carries or announces a verification code.
func LooksLikeCodeSubject(subject string) bool {
	return reCodeContext.MatchString(subject)
}

// Extract analyzes subject + plain body locally and returns deduplicated important items sorted by priority.
func Extract(subject, plainBody string) []Item {
	subj := cleanText(subject)
	body := cleanText(plainBody)
	combined := subj
	if body != "" {
		if len(body) > 8000 {
			body = body[:8000]
		}
		combined = subj + "\n" + body
	}
	if strings.TrimSpace(combined) == "" {
		return nil
	}

	var items []Item
	seen := map[string]bool{}
	add := func(it Item) {
		it.Value = strings.TrimSpace(it.Value)
		if it.Value == "" {
			return
		}
		key := string(it.Kind) + "|" + strings.ToLower(it.Value)
		if seen[key] {
			return
		}
		seen[key] = true
		items = append(items, it)
	}

	// 1. Verification codes (highest priority)
	hasCode := false
	if code := findVerificationCode(combined); code != "" {
		hasCode = true
		detail := ""
		if m := reCodeValid.FindStringSubmatch(combined); len(m) >= 4 {
			for _, idx := range []int{1, 2, 3} {
				if dur := strings.TrimSpace(m[idx]); dur != "" {
					detail = "有效期 " + dur
					break
				}
			}
		}
		add(Item{
			Kind:     KindCode,
			Label:    "验证码",
			Value:    code,
			Detail:   detail,
			Priority: 100,
		})
	}

	isPromo := rePromoNoise.MatchString(combined)

	// 2. Security / new login / urgent alerts
	if !hasCode && !isPromo {
		if m := reAlertPattern.FindStringSubmatch(combined); len(m) >= 2 {
			val := normalizeAlertLabel(strings.TrimSpace(m[1]))
			detail := extractAlertDetail(combined, subj)
			add(Item{
				Kind:     KindAlert,
				Label:    "安全/重要提醒",
				Value:    val,
				Detail:   detail,
				Priority: 90,
			})
		}
	}

	// 3. Amounts / bills (only real billing/invoice emails, never marketing promos)
	if !isPromo && reAmountKeyword.MatchString(combined) {
		if m := reAmountValue.FindStringSubmatch(combined); len(m) >= 2 {
			val := reSpaces.ReplaceAllString(strings.TrimSpace(m[1]), " ")
			add(Item{
				Kind:     KindAmount,
				Label:    "账单金额",
				Value:    val,
				Detail:   truncateRunes(subj, 48),
				Priority: 80,
			})
		}
	}

	// 4. Deadlines / meetings / expiry dates (must be a real calendar date/time)
	if !isPromo && !hasCode {
		if deadline := findDeadline(combined); deadline != "" {
			add(Item{
				Kind:     KindDeadline,
				Label:    "关键时间",
				Value:    deadline,
				Detail:   truncateRunes(subj, 48),
				Priority: 75,
			})
		}
	}

	// 5. Order / tracking / invoice numbers
	if !isPromo {
		if m := reOrderNear.FindStringSubmatch(combined); len(m) >= 2 {
			val := strings.Trim(strings.TrimSpace(m[1]), ".,;:()[]")
			if isLikelyOrderCode(val) {
				add(Item{
					Kind:     KindOrder,
					Label:    "单号/订单",
					Value:    val,
					Detail:   truncateRunes(subj, 48),
					Priority: 65,
				})
			}
		}
	}

	return items
}

func findVerificationCode(text string) string {
	for _, re := range []*regexp.Regexp{reCNCodeNear, reENCodeNear, reCNCodeBack, reENCodeBack} {
		matches := re.FindAllStringSubmatch(text, 5)
		for _, m := range matches {
			if len(m) < 2 {
				continue
			}
			cand := strings.TrimSpace(m[1])
			if isLikelyCode(cand) {
				return cand
			}
		}
	}
	if reCodeContext.MatchString(text) {
		lines := strings.Split(text, "\n")
		for _, line := range lines {
			if m := reStandaloneOTP.FindStringSubmatch(line); len(m) >= 2 {
				cand := strings.TrimSpace(m[1])
				if isLikelyCode(cand) {
					return cand
				}
			}
		}
	}
	return ""
}

func extractAlertDetail(combined, subj string) string {
	var parts []string
	if m := reDeviceLine.FindStringSubmatch(combined); len(m) >= 2 {
		parts = append(parts, strings.TrimSpace(m[1]))
	}
	if m := reLocLine.FindStringSubmatch(combined); len(m) >= 2 {
		parts = append(parts, strings.TrimSpace(m[1]))
	}
	if len(parts) > 0 {
		return truncateRunes(strings.Join(parts, " · "), 64)
	}
	return truncateRunes(subj, 48)
}

func isLikelyCode(s string) bool {
	compact := strings.NewReplacer(" ", "", "-", "").Replace(s)
	if len(compact) < 4 || len(compact) > 8 {
		return false
	}
	if reYearOnly.MatchString(compact) {
		return false
	}
	if reOnlyAlpha.MatchString(compact) {
		return false
	}
	hasDigit := false
	for _, r := range compact {
		if r >= '0' && r <= '9' {
			hasDigit = true
			break
		}
	}
	return hasDigit
}

func isLikelyOrderCode(s string) bool {
	if len(s) < 6 || len(s) > 26 {
		return false
	}
	if reOnlyAlpha.MatchString(s) {
		return false
	}
	hasDigit := false
	for _, r := range s {
		if r >= '0' && r <= '9' {
			hasDigit = true
			break
		}
	}
	return hasDigit
}

func findDeadline(text string) string {
	matches := reDeadlineLine.FindAllStringSubmatch(text, 4)
	for _, m := range matches {
		if len(m) < 2 {
			continue
		}
		seg := strings.TrimSpace(m[1])
		if dm := reDatePattern.FindString(seg); dm != "" {
			return strings.TrimSpace(dm)
		}
	}
	return ""
}

func normalizeAlertLabel(raw string) string {
	l := strings.ToLower(strings.TrimSpace(raw))
	switch {
	case strings.Contains(l, "new sign") || strings.Contains(l, "new log"):
		return "新设备/新登录提醒"
	case strings.Contains(l, "new device"):
		return "新设备登录提醒"
	case strings.Contains(l, "suspicious") || strings.Contains(l, "unusual") || strings.Contains(l, "unauthorized") || strings.Contains(l, "異常登入") || strings.Contains(l, "异常登录"):
		return "异常登录/安全警告"
	case strings.Contains(l, "password"):
		return "密码重置提醒"
	case strings.Contains(l, "suspend"):
		return "账号受限/暂停"
	case strings.Contains(l, "payment failed"):
		return "付款失败"
	case strings.Contains(l, "past due") || strings.Contains(l, "overdue"):
		return "账单逾期"
	case strings.Contains(l, "action required"):
		return "需要处理"
	case strings.Contains(l, "expir"):
		return "即将到期"
	case strings.Contains(l, "urgent"):
		return "紧急邮件"
	default:
		return raw
	}
}

func cleanText(s string) string {
	s = strings.ReplaceAll(s, "\r\n", "\n")
	s = strings.ReplaceAll(s, "\u00a0", " ")
	return strings.TrimSpace(s)
}

func truncateRunes(s string, max int) string {
	r := []rune(strings.TrimSpace(s))
	if len(r) <= max {
		return string(r)
	}
	return string(r[:max]) + "…"
}

// NotificationText formats OS notification title and body enriched with extracted highlights.
func NotificationText(sender, subject string, items []Item) (title, body string) {
	sender = strings.TrimSpace(sender)
	if sender == "" {
		sender = "新邮件"
	}
	subject = strings.TrimSpace(subject)
	if subject == "" {
		subject = "(无主题)"
	}
	if len(items) == 0 {
		return sender, subject
	}
	top := items[0]
	title = fmt.Sprintf("[%s %s] %s", top.Label, top.Value, sender)
	var parts []string
	for i, it := range items {
		if i >= 2 {
			break
		}
		if it.Detail != "" && (it.Kind == KindCode || it.Kind == KindAlert) {
			parts = append(parts, fmt.Sprintf("%s：%s（%s）", it.Label, it.Value, it.Detail))
		} else {
			parts = append(parts, fmt.Sprintf("%s：%s", it.Label, it.Value))
		}
	}
	parts = append(parts, "主题："+truncateRunes(subject, 52))
	body = strings.Join(parts, " · ")
	return title, body
}
