package privacy

import (
	"strings"
	"testing"
)

func TestSanitizeBlocksPixelsScriptsAndCleansLinks(t *testing.T) {
	input := `<div>
		<script>alert(1)</script>
		<iframe src="https://evil.example"></iframe>
		<img src="https://track.example/open?id=1" width="1" height="1">
		<img src="https://cdn.example/banner.png" alt="banner">
		<div style="background-image:url('https://track.example/bg.png')">hi</div>
		<a href="https://example.com/page?utm_source=mail&fbclid=abc&keep=1">Read</a>
	</div>`

	res := SanitizeHTML(input, true)
	if res.StrippedDangerousTags != 2 {
		t.Fatalf("expected 2 stripped tags, got %d", res.StrippedDangerousTags)
	}
	if res.SuspectedPixels != 1 {
		t.Fatalf("expected 1 suspected pixel, got %d", res.SuspectedPixels)
	}
	if res.BlockedRemoteImages != 3 {
		t.Fatalf("expected 3 blocked remote images (pixel + banner + css url), got %d", res.BlockedRemoteImages)
	}
	if strings.Contains(res.SanitizedHTML, "<script") || strings.Contains(res.SanitizedHTML, "<iframe") {
		t.Fatalf("dangerous tags were not stripped: %s", res.SanitizedHTML)
	}
	if strings.Contains(res.SanitizedHTML, "utm_source") || strings.Contains(res.SanitizedHTML, "fbclid") {
		t.Fatalf("tracking params were not stripped from link: %s", res.SanitizedHTML)
	}
	if !strings.Contains(res.SanitizedHTML, "keep=1") || !strings.Contains(res.SanitizedHTML, `rel="noopener noreferrer"`) {
		t.Fatalf("expected cleaned link with rel=noopener noreferrer, got: %s", res.SanitizedHTML)
	}
}

func TestCleanTrackingURL(t *testing.T) {
	in := "https://example.com/a?utm_medium=email&gclid=123&mc_eid=xyz&id=42"
	got := CleanTrackingURL(in)
	if strings.Contains(got, "utm_") || strings.Contains(got, "gclid") || strings.Contains(got, "mc_eid") {
		t.Fatalf("tracking params leaked: %s", got)
	}
	if !strings.Contains(got, "id=42") {
		t.Fatalf("legitimate query param lost: %s", got)
	}
}
