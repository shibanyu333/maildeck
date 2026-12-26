package mimeutil

import (
	"bytes"
	"encoding/base64"
	stdhtml "html"
	"io"
	"mime"
	"mime/quotedprintable"
	"net/mail"
	"regexp"
	"strings"
	"time"
	"unicode/utf8"

	"golang.org/x/text/encoding/charmap"
	"golang.org/x/text/encoding/simplifiedchinese"
	"golang.org/x/text/encoding/traditionalchinese"
	"golang.org/x/text/transform"
)

var (
	reEncodedWord   = regexp.MustCompile(`=\?([^?]+)\?([BbQq])\?([^?]*)\?=`)
	reHTMLComment   = regexp.MustCompile(`(?s)<!--.*?-->`)
	reDropBlock     = regexp.MustCompile(`(?is)<(script|style|head|title|xml|noscript|svg|object)\b[^>]*>.*?</(script|style|head|title|xml|noscript|svg|object)>`)
	reBR            = regexp.MustCompile(`(?i)<br\s*/?>`)
	reHR            = regexp.MustCompile(`(?i)<hr\b[^>]*>`)
	reLIStart       = regexp.MustCompile(`(?i)<li\b[^>]*>`)
	reCellEnd       = regexp.MustCompile(`(?i)</t[dh]>`)
	reBlockEnd      = regexp.MustCompile(`(?i)</(p|div|tr|li|h[1-6]|blockquote|section|article|header|footer|table)>`)
	reHTMLTag       = regexp.MustCompile(`<[^>]+>`)
	reLeakedCSS     = regexp.MustCompile(`(?m)^[\t ]*(?:@media[^{]*\{[^{}]*\}|[.#][A-Za-z0-9_.\-,\s:>+~]+\{[^}]*\})[\t ]*$`)
	reInlineSpaces  = regexp.MustCompile(`[ \t]{2,}`)
	reMultiNL       = regexp.MustCompile(`\n{3,}`)
	reTZComment     = regexp.MustCompile(`\s*\([^)]*\)\s*$`)
	reParam         = func(name string) *regexp.Regexp {
		return regexp.MustCompile(`(?i)` + name + `\s*=\s*(?:"([^"]+)"|([^;\s]+))`)
	}
)

var (
	reBoundary = reParam("boundary")
	reCharset  = reParam("charset")
)

var invisibleReplacer = strings.NewReplacer(
	"\u00a0", " ",
	"\u200b", "",
	"\u200c", "",
	"\u200d", "",
	"\u200e", "",
	"\u200f", "",
	"\u034f", "",
	"\ufeff", "",
	"\u00ad", "",
	"\u2800", " ",
	"\u180e", "",
	"\u2060", "",
)

func DecodeHeader(input string) string {
	unfolded := strings.NewReplacer("\r\n", " ", "\n", " ", "\t", " ").Replace(input)
	matches := reEncodedWord.FindAllStringSubmatchIndex(unfolded, -1)
	if len(matches) == 0 {
		return strings.TrimSpace(unfolded)
	}

	var b strings.Builder
	lastEnd := 0
	for i, m := range matches {
		between := unfolded[lastEnd:m[0]]
		if i == 0 || strings.TrimSpace(between) != "" {
			b.WriteString(between)
		}
		charset := unfolded[m[2]:m[3]]
		encoding := strings.ToUpper(unfolded[m[4]:m[5]])
		encoded := unfolded[m[6]:m[7]]
		var raw []byte
		var err error
		if encoding == "B" {
			raw, err = base64.StdEncoding.DecodeString(strings.ReplaceAll(encoded, " ", ""))
		} else {
			q := strings.ReplaceAll(encoded, "_", " ")
			raw, err = io.ReadAll(quotedprintable.NewReader(strings.NewReader(q)))
		}
		if err != nil {
			b.WriteString(unfolded[m[0]:m[1]])
		} else {
			b.WriteString(decodeCharset(raw, charset))
		}
		lastEnd = m[1]
	}
	if lastEnd < len(unfolded) {
		b.WriteString(unfolded[lastEnd:])
	}
	return strings.TrimSpace(b.String())
}

func EncodeRFC2047(text string) string {
	return mime.BEncoding.Encode("UTF-8", text)
}

func ParseHeaders(raw string) map[string]string {
	out := make(map[string]string)
	normalized := strings.ReplaceAll(raw, "\r\n", "\n")
	var currentKey string
	for _, line := range strings.Split(normalized, "\n") {
		if (strings.HasPrefix(line, " ") || strings.HasPrefix(line, "\t")) && currentKey != "" {
			out[currentKey] += " " + strings.TrimSpace(line)
			continue
		}
		if idx := strings.IndexByte(line, ':'); idx > 0 {
			key := strings.ToLower(strings.TrimSpace(line[:idx]))
			val := strings.TrimSpace(line[idx+1:])
			if existing := out[key]; existing != "" {
				out[key] = existing + ", " + val
			} else {
				out[key] = val
			}
			currentKey = key
		}
	}
	return out
}

func ExtractBody(raw string) (plain string, html string) {
	normalized := strings.ReplaceAll(raw, "\r\n", "\n")
	hdrText, body := splitHeaderBody(normalized)
	headers := ParseHeaders(hdrText)

	var plainParts, htmlParts []string
	collectParts(headers, body, &plainParts, &htmlParts)

	html = strings.TrimSpace(strings.Join(htmlParts, "\n"))
	if len(plainParts) > 0 {
		plain = CleanPlainText(strings.Join(plainParts, "\n"))
	} else if html != "" {
		plain = StripHTML(html)
	} else {
		plain = CleanPlainText(body)
	}
	return plain, html
}

func splitHeaderBody(text string) (string, string) {
	if idx := strings.Index(text, "\n\n"); idx >= 0 {
		return text[:idx], text[idx+2:]
	}
	return text, ""
}

func extractParam(re *regexp.Regexp, headerValue string) string {
	m := re.FindStringSubmatch(headerValue)
	if len(m) < 3 {
		return ""
	}
	if m[1] != "" {
		return m[1]
	}
	return m[2]
}

func collectParts(headers map[string]string, body string, plainParts, htmlParts *[]string) {
	ct := headers["content-type"]
	if ct == "" {
		ct = "text/plain; charset=utf-8"
	}
	lowerCT := strings.ToLower(ct)
	cte := strings.ToLower(strings.TrimSpace(headers["content-transfer-encoding"]))
	disp := strings.ToLower(headers["content-disposition"])

	if strings.HasPrefix(disp, "attachment") {
		return
	}

	if strings.Contains(lowerCT, "multipart/") {
		boundary := extractParam(reBoundary, ct)
		if boundary != "" {
			delim := "--" + boundary
			chunks := strings.Split(body, delim)
			for i := 1; i < len(chunks); i++ {
				trimmed := strings.Trim(chunks[i], "\r\n")
				if trimmed == "" || trimmed == "--" || strings.HasPrefix(trimmed, "--") {
					continue
				}
				sh, sb := splitHeaderBody(trimmed)
				collectParts(ParseHeaders(sh), sb, plainParts, htmlParts)
			}
			return
		}
	}

	var decoded []byte
	switch cte {
	case "base64":
		cleaned := strings.NewReplacer("\n", "", "\r", "", " ", "", "\t", "").Replace(body)
		b, err := base64.StdEncoding.DecodeString(cleaned)
		if err != nil {
			b, _ = base64.RawStdEncoding.DecodeString(strings.TrimRight(cleaned, "="))
		}
		if len(b) > 0 {
			decoded = b
		} else {
			decoded = []byte(body)
		}
	case "quoted-printable":
		b, err := io.ReadAll(quotedprintable.NewReader(bytes.NewBufferString(body)))
		if err == nil {
			decoded = b
		} else {
			decoded = []byte(body)
		}
	default:
		decoded = []byte(body)
	}

	charset := extractParam(reCharset, ct)
	text := decodeCharset(decoded, charset)
	if strings.Contains(lowerCT, "text/html") {
		*htmlParts = append(*htmlParts, text)
	} else if strings.Contains(lowerCT, "text/plain") || !strings.Contains(lowerCT, "/") {
		*plainParts = append(*plainParts, text)
	}
}

func decodeCharset(data []byte, charset string) string {
	c := strings.ToLower(strings.Trim(strings.TrimSpace(charset), `"'`))
	switch c {
	case "gb18030", "gbk", "gb2312", "gb_2312-80":
		if out, err := io.ReadAll(transform.NewReader(bytes.NewReader(data), simplifiedchinese.GB18030.NewDecoder())); err == nil {
			return string(out)
		}
	case "big5", "big5-hkscs":
		if out, err := io.ReadAll(transform.NewReader(bytes.NewReader(data), traditionalchinese.Big5.NewDecoder())); err == nil {
			return string(out)
		}
	case "iso-8859-1", "latin1", "latin-1":
		if out, err := io.ReadAll(transform.NewReader(bytes.NewReader(data), charmap.ISO8859_1.NewDecoder())); err == nil {
			return string(out)
		}
	case "windows-1252", "cp1252":
		if out, err := io.ReadAll(transform.NewReader(bytes.NewReader(data), charmap.Windows1252.NewDecoder())); err == nil {
			return string(out)
		}
	case "", "utf-8", "utf8", "us-ascii", "ascii":
		if utf8.Valid(data) {
			return string(data)
		}
		// Undeclared non-UTF-8 bytes (e.g., Windows-1252 ©/ö or GBK Chinese):
		// Prefer Windows-1252 when non-ASCII bytes are sparse (Western punctuation), else GB18030.
		if isLikelyWesternLatin(data) {
			if out, err := io.ReadAll(transform.NewReader(bytes.NewReader(data), charmap.Windows1252.NewDecoder())); err == nil {
				return string(out)
			}
		}
		if out, err := io.ReadAll(transform.NewReader(bytes.NewReader(data), simplifiedchinese.GB18030.NewDecoder())); err == nil && utf8.Valid(out) {
			return string(out)
		}
		if out, err := io.ReadAll(transform.NewReader(bytes.NewReader(data), charmap.Windows1252.NewDecoder())); err == nil {
			return string(out)
		}
	}
	return string(data)
}

func isLikelyWesternLatin(data []byte) bool {
	// Isolated single high bytes surrounded by ASCII (like ©2026 or Söhne) are Windows-1252/Latin-1, not multi-byte GBK.
	high := 0
	paired := 0
	for i := 0; i < len(data); i++ {
		if data[i] >= 0x80 {
			high++
			if i+1 < len(data) && data[i+1] >= 0x40 && data[i] >= 0x81 && data[i] <= 0xfe {
				paired++
				i++
			}
		}
	}
	if high == 0 {
		return true
	}
	return paired*2 < high
}

// StripHTML converts HTML email content into clean, readable plain text with zero CSS/MSO/comment/whitespace garbage.
func StripHTML(rawHTML string) string {
	s := reHTMLComment.ReplaceAllString(rawHTML, "")
	s = reDropBlock.ReplaceAllString(s, "")
	s = reBR.ReplaceAllString(s, "\n")
	s = reHR.ReplaceAllString(s, "\n---\n")
	s = reLIStart.ReplaceAllString(s, "\n• ")
	s = reCellEnd.ReplaceAllString(s, "  ")
	s = reBlockEnd.ReplaceAllString(s, "\n")
	s = reHTMLTag.ReplaceAllString(s, "")
	s = stdhtml.UnescapeString(s)
	return CleanPlainText(s)
}

// CleanPlainText strips zero-width preheader spam, leaked CSS blocks, excessive indentation, and blank-line floods.
func CleanPlainText(input string) string {
	s := strings.ReplaceAll(input, "\r\n", "\n")
	s = strings.ReplaceAll(s, "\r", "\n")
	s = invisibleReplacer.Replace(s)
	// Some HTML-to-text senders leak inline CSS rules into plain text; remove standalone CSS rule lines.
	s = reLeakedCSS.ReplaceAllString(s, "")

	rawLines := strings.Split(s, "\n")
	cleaned := make([]string, 0, len(rawLines))
	blankRun := 0
	for _, line := range rawLines {
		trimmed := strings.TrimSpace(line)
		if trimmed == "" {
			if len(cleaned) > 0 && blankRun < 1 {
				cleaned = append(cleaned, "")
				blankRun++
			}
			continue
		}
		// Drop orphan "96" line leaked by Outlook <o:PixelsPerInch>96</o:PixelsPerInch> in broken plain parts.
		if trimmed == "96" && len(cleaned) <= 2 {
			continue
		}
		trimmed = reInlineSpaces.ReplaceAllString(trimmed, " ")
		cleaned = append(cleaned, trimmed)
		blankRun = 0
	}
	out := strings.Join(cleaned, "\n")
	out = reMultiNL.ReplaceAllString(out, "\n\n")
	return strings.TrimSpace(out)
}

func ParseDate(raw string) time.Time {
	cleaned := strings.TrimSpace(reTZComment.ReplaceAllString(strings.TrimSpace(raw), ""))
	if cleaned == "" {
		return time.Time{}
	}
	if t, err := mail.ParseDate(cleaned); err == nil {
		return t
	}
	layouts := []string{
		"Mon, 02 Jan 2006 15:04:05 -0700",
		"Mon, 2 Jan 2006 15:04:05 -0700",
		"02 Jan 2006 15:04:05 -0700",
		"2 Jan 2006 15:04:05 -0700",
		"Mon, 02 Jan 2006 15:04 -0700",
		"Mon, 02 Jan 2006 15:04:05 MST",
		"Mon, 2 Jan 2006 15:04:05 MST",
	}
	for _, layout := range layouts {
		if t, err := time.Parse(layout, cleaned); err == nil {
			return t
		}
	}
	return time.Time{}
}
