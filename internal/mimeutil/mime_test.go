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
