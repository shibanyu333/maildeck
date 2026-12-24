package mimeutil

import (
	"bytes"
	"encoding/base64"
	"io"
	"mime"
	"mime/quotedprintable"
	"net/mail"
	"regexp"
	"strings"
	"time"
)

var (
	reEncodedWord = regexp.MustCompile(`=\?([^?]+)\?([BbQq])\?([^?]*)\?=`)
	reScriptStyle = regexp.MustCompile(`(?is)<(script|style).*?>.*?</(script|style)>`)
	reBR          = regexp.MustCompile(`(?i)<br\s*/?>`)
	reBlockEnd    = regexp.MustCompile(`(?i)</(p|div|tr|li|h[1-6])>`)
	reHTMLTag     = regexp.MustCompile(`<[^>]+>`)
	reMultiNL     = regexp.MustCompile(`\n{3,}`)
	reTZComment   = regexp.MustCompile(`\s*\([^)]*\)\s*$`)
	reParam       = func(name string) *regexp.Regexp {
		return regexp.MustCompile(`(?i)` + name + `\s*=\s*(?:"([^"]+)"|([^;\s]+))`)
	}
)

var (
	reBoundary = reParam("boundary")
	reCharset  = reParam("charset")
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
			b.WriteString(string(raw))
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
		plain = strings.TrimSpace(strings.Join(plainParts, "\n"))
	} else if html != "" {
		plain = StripHTML(html)
	} else {
		plain = strings.TrimSpace(body)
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

	// Charset hint kept for future extended encoding tables
	_ = extractParam(reCharset, ct)
	text := string(decoded)
	if strings.Contains(lowerCT, "text/html") {
		*htmlParts = append(*htmlParts, text)
	} else if strings.Contains(lowerCT, "text/plain") || !strings.Contains(lowerCT, "/") {
		*plainParts = append(*plainParts, text)
	}
}

func StripHTML(html string) string {
	s := reScriptStyle.ReplaceAllString(html, "")
	s = reBR.ReplaceAllString(s, "\n")
	s = reBlockEnd.ReplaceAllString(s, "\n")
	s = reHTMLTag.ReplaceAllString(s, "")
	replacer := strings.NewReplacer(
		"&nbsp;", " ",
		"&lt;", "<",
		"&gt;", ">",
		"&amp;", "&",
		"&quot;", `"`,
		"&#39;", "'",
	)
	s = replacer.Replace(s)
	s = reMultiNL.ReplaceAllString(s, "\n\n")
	return strings.TrimSpace(s)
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
	}
	for _, layout := range layouts {
		if t, err := time.Parse(layout, cleaned); err == nil {
			return t
		}
	}
	return time.Time{}
}
