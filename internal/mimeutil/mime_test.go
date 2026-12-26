package mimeutil

import (
	"encoding/base64"
	"strings"
	"testing"
)

func TestDecodeHeaderUTF8Base64(t *testing.T) {
	encoded := "=?UTF-8?B?" + base64.StdEncoding.EncodeToString([]byte("测试主题")) + "?="
	got := DecodeHeader(encoded)
	if got != "测试主题" {
		t.Fatalf("expected 测试主题, got %q", got)
	}
}

func TestExtractBodyMultipart(t *testing.T) {
	raw := strings.Join([]string{
		"Content-Type: multipart/alternative; boundary=\"bnd\"",
		"",
		"--bnd",
		"Content-Type: text/plain; charset=utf-8",
		"",
		"Hello plain",
		"--bnd",
		"Content-Type: text/html; charset=utf-8",
		"",
		"<p>Hello <b>HTML</b></p>",
		"--bnd--",
	}, "\r\n")

	plain, html := ExtractBody(raw)
	if plain != "Hello plain" {
		t.Fatalf("unexpected plain body: %q", plain)
	}
	if !strings.Contains(html, "<b>HTML</b>") {
		t.Fatalf("unexpected html body: %q", html)
	}
}

func TestStripHTMLCleansMSOStyleEntitiesAndZeroWidth(t *testing.T) {
	rawHTML := `<html><head><title>Hidden</title><style>.rte-list { mso-special-format: bullet; }</style><!--[if gte mso 9]><xml><o:PixelsPerInch>96</o:PixelsPerInch></xml><![endif]--></head>
<body>
  <div>Hello&rsquo;s world &amp; &#39;team&#39;</div>
  <div>&zwnj;&zwnj;&zwnj;   </div>
  <div>        </div>
  <div>        </div>
  <p>Your code: <b>482910</b></p>
</body></html>`
	got := StripHTML(rawHTML)
	if strings.Contains(got, "96") || strings.Contains(got, "mso-special-format") || strings.Contains(got, "Hidden") {
		t.Fatalf("leaked MSO/style/head into plain text: %q", got)
	}
	if strings.Contains(got, "\u200c") || strings.Contains(got, "&rsquo;") || strings.Contains(got, "&#39;") {
		t.Fatalf("failed to decode entities or strip zero-width chars: %q", got)
	}
	if !strings.Contains(got, "Hello’s world & 'team'") || !strings.Contains(got, "Your code: 482910") {
		t.Fatalf("unexpected cleaned text: %q", got)
	}
}

func TestDecodeCharsetFallbackAvoidsReplacementChar(t *testing.T) {
	// ISO-8859-1 / Windows-1252 ©2026 with empty charset declaration
	raw := []byte{0xa9, '2', '0', '2', '6', ' ', 'T', 'e', 's', 't'}
	got := decodeCharset(raw, "")
	if got != "©2026 Test" {
		t.Fatalf("expected ©2026 Test, got %q", got)
	}
}
