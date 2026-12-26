package extract

import "testing"

func TestExtractVerificationCode(t *testing.T) {
	items := Extract("您的登录验证码", "您好，您本次登录的验证码为 482910，10分钟内有效，请勿泄露。")
	if len(items) == 0 {
		t.Fatalf("expected items, got none")
	}
	if items[0].Kind != KindCode || items[0].Value != "482910" {
		t.Fatalf("expected code 482910, got %+v", items[0])
	}
	if items[0].Detail == "" {
		t.Fatalf("expected validity detail, got empty")
	}

	itemsEN := Extract("Verify your login", "Your verification code is 938271. It expires in 15 minutes.")
	if len(itemsEN) == 0 || itemsEN[0].Kind != KindCode || itemsEN[0].Value != "938271" {
		t.Fatalf("expected EN code 938271, got %+v", itemsEN)
	}
}

func TestExtractBillAndDeadlineAndOrder(t *testing.T) {
	subj := "OpenAI Invoice Ready - Action Required"
	body := "Your invoice amount due is $20.00. Payment due date: 2026-12-31. Order #ORD-99887766."
	items := Extract(subj, body)
	found := map[Kind]string{}
	for _, it := range items {
		found[it.Kind] = it.Value
	}
	if found[KindAmount] != "$20.00" {
		t.Fatalf("expected $20.00, got %+v", found)
	}
	if found[KindDeadline] != "2026-12-31" {
		t.Fatalf("expected 2026-12-31, got %+v", found)
	}
	if found[KindOrder] != "ORD-99887766" {
		t.Fatalf("expected ORD-99887766, got %+v", found)
	}
	if found[KindAlert] == "" {
		t.Fatalf("expected alert item, got %+v", found)
	}
}

func TestIgnoreYearsAsCodes(t *testing.T) {
	items := Extract("Newsletter 2026", "Welcome to our 2026 annual report.")
	for _, it := range items {
		if it.Kind == KindCode {
			t.Fatalf("should not extract year as code: %+v", it)
		}
	}
}

func TestNotificationTextFormatting(t *testing.T) {
	items := Extract("登录验证", "验证码：731904，有效期5分钟")
	title, body := NotificationText("GitHub", "Please verify your device", items)
	if title != "[验证码 731904] GitHub" {
		t.Fatalf("unexpected title: %s", title)
	}
	if body == "" {
		t.Fatalf("unexpected empty body")
	}
}

func TestExtractStandaloneOTPAndNewSignIn(t *testing.T) {
	items := Extract("Your temporary ChatGPT verification code", "Enter this temporary verification code to continue:\n\n842915\n\nPlease ignore this email if this wasn't you.")
	if len(items) == 0 || items[0].Kind != KindCode || items[0].Value != "842915" {
		t.Fatalf("expected standalone code 842915, got %+v", items)
	}

	alertItems := Extract("New sign-in to your OpenAI account", "We noticed a new sign-in to your OpenAI account.\nApp: ChatGPT Web\nDevice: Chrome on Mac OS X\nApproximate location: Powder Springs, US")
	if len(alertItems) == 0 || alertItems[0].Kind != KindAlert {
		t.Fatalf("expected alert for new sign-in, got %+v", alertItems)
	}
	if alertItems[0].Detail == "" {
		t.Fatalf("expected device/location detail in alert, got %+v", alertItems[0])
	}
}

func TestIgnoreMarketingPromoNoise(t *testing.T) {
	items := Extract("6 hours left: your first month for $1", "Just a quick reminder: your first month for $1 ends in 6 hours. The offer ends on December 25.")
	if len(items) != 0 {
		t.Fatalf("expected promo email to yield 0 reminders, got %+v", items)
	}
	twPromo := Extract("把握最後優惠機會", "限時優惠到期日 2026-12-31")
	if len(twPromo) != 0 {
		t.Fatalf("expected TW promo to yield 0 reminders, got %+v", twPromo)
	}
}

func TestExtractSubjectPrefixAndTWAlerts(t *testing.T) {
	sp := Extract("743599 - Your Spotify login code", "")
	if len(sp) == 0 || sp[0].Kind != KindCode || sp[0].Value != "743599" {
		t.Fatalf("expected Spotify subject code 743599, got %+v", sp)
	}
	fb := Extract("50002 是你的 Facebook 验证码", "")
	if len(fb) == 0 || fb[0].Kind != KindCode || fb[0].Value != "50002" {
		t.Fatalf("expected Facebook subject code 50002, got %+v", fb)
	}
	ms := Extract("Microsoft account unusual sign-in activity", "We detected unusual sign-in activity on your account.")
	if len(ms) == 0 || ms[0].Kind != KindAlert {
		t.Fatalf("expected Microsoft alert, got %+v", ms)
	}
	msTW := Extract("Microsoft 帳戶異常登入活動", "我們偵測到您的帳戶有異常登入活動。")
	if len(msTW) == 0 || msTW[0].Kind != KindAlert {
		t.Fatalf("expected Microsoft TW alert, got %+v", msTW)
	}
}
