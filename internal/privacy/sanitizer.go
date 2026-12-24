package privacy

import (
	"net/url"
	"regexp"
	"strconv"
	"strings"
)

type SanitizeResult struct {
	SanitizedHTML         string
	BlockedRemoteImages   int
	SuspectedPixels       int
	StrippedDangerousTags int
}

var (
	dangerousBlockRegexes = []*regexp.Regexp{
		regexp.MustCompile(`(?is)<script\b[^>]*>.*?</script>`),
		regexp.MustCompile(`(?is)<iframe\b[^>]*>.*?</iframe>`),
		regexp.MustCompile(`(?is)<object\b[^>]*>.*?</object>`),
		regexp.MustCompile(`(?is)<embed\b[^>]*>.*?</embed>`),
		regexp.MustCompile(`(?is)<embed\b[^>]*/?>`),
		regexp.MustCompile(`(?is)<applet\b[^>]*>.*?</applet>`),
		regexp.MustCompile(`(?is)<audio\b[^>]*>.*?</audio>`),
		regexp.MustCompile(`(?is)<video\b[^>]*>.*?</video>`),
		regexp.MustCompile(`(?is)<form\b[^>]*>.*?</form>`),
		regexp.MustCompile(`(?is)<svg\b[^>]*>.*?</svg>`),
	}
	dangerousSelfRegexes = []*regexp.Regexp{
		regexp.MustCompile(`(?i)<link\b[^>]*>`),
		regexp.MustCompile(`(?i)<meta\b[^>]*http-equiv\s*=\s*["']?refresh["']?[^>]*>`),
		regexp.MustCompile(`(?i)<base\b[^>]*>`),
		regexp.MustCompile(`(?i)<source\b[^>]*>`),
	}
	reOnHandler = regexp.MustCompile(`(?i)\s+on[a-z]+\s*=\s*(?:"[^"]*"|'[^']*'|[^\s>]+)`)
	rePingAttr  = regexp.MustCompile(`(?i)\s+ping\s*=\s*(?:"[^"]*"|'[^']*'|[^\s>]+)`)
	reCSSURL    = regexp.MustCompile(`(?i)url\(\s*["']?(?:https?:|//)[^)"']*["']?\s*\)`)
	reBGAttr    = regexp.MustCompile(`(?i)\s+background\s*=\s*(?:"(?:https?:|//)[^"]*"|'(?:https?:|//)[^']*'|(?:https?:|//)[^\s>]+)`)
	reSrcset    = regexp.MustCompile(`(?i)\s+srcset\s*=\s*(?:"[^"]*"|'[^']*'|[^\s>]+)`)
	reImgTag    = regexp.MustCompile(`(?is)<img\b[^>]*>`)
	reAnchorTag = regexp.MustCompile(`(?is)<a\b[^>]*>`)
	reHrefAttr  = regexp.MustCompile(`(?i)\bhref\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))`)
)

var trackingParams = map[string]bool{
	"fbclid": true, "gclid": true, "gclsrc": true, "dclid": true, "msclkid": true,
	"yclid": true, "twclid": true, "mc_cid": true, "mc_eid": true, "mkt_tok": true,
	"igshid": true, "spm": true, "ref_src": true, "ref_url": true,
	"oly_enc_id": true, "oly_anon_id": true, "_hsenc": true, "_hsmi": true,
	"hsctatracking": true, "vero_id": true, "vero_conv": true, "s_kwcid": true,
	"pk_campaign": true, "pk_kwd": true, "ck_subscriber_id": true,
	"email_id": true, "eid": true, "mid": true, "trk": true, "trkinfo": true,
}

var trackerHints = []string{
	"/open", "/track", "/pixel", "/beacon", "/tr/", "/wf/open",
	"mailtrack", "list-manage.com/track", "sendgrid.net/wf/open",
	"mandrillapp.com/track", "t.co/", "click.", "open.", "trk.",
	"analytics", "collect?", "transparent.gif", "spacer.gif", "1x1",
}

func SanitizeHTML(html string, blockRemoteImages bool) SanitizeResult {
	res := html
	stripped := 0
	blocked := 0
	pixels := 0

	for _, re := range dangerousBlockRegexes {
		cnt := len(re.FindAllStringIndex(res, -1))
		if cnt > 0 {
			stripped += cnt
			res = re.ReplaceAllString(res, "")
		}
	}
	for _, re := range dangerousSelfRegexes {
		cnt := len(re.FindAllStringIndex(res, -1))
		if cnt > 0 {
			stripped += cnt
			res = re.ReplaceAllString(res, "")
		}
	}

	res = reOnHandler.ReplaceAllString(res, "")
	res = rePingAttr.ReplaceAllString(res, "")

	if blockRemoteImages {
		if n := len(reCSSURL.FindAllStringIndex(res, -1)); n > 0 {
			blocked += n
			res = reCSSURL.ReplaceAllString(res, "none")
		}
		if n := len(reBGAttr.FindAllStringIndex(res, -1)); n > 0 {
			blocked += n
			res = reBGAttr.ReplaceAllString(res, "")
		}
		res = reSrcset.ReplaceAllString(res, "")

		res = reImgTag.ReplaceAllStringFunc(res, func(tag string) string {
			if !isRemoteImageTag(tag) {
				return tag
			}
			blocked++
			if isSuspectedPixel(tag) {
				pixels++
				return ""
			}
			return `<span style="display:inline-block;padding:2px 6px;margin:2px;font-size:11px;color:#64748b;border:1px dashed #cbd5e1;border-radius:4px;background:rgba(148,163,184,0.08);">已拦截远程图片</span>`
		})
	}

	// Rewrite <a> links to strip known tracking query params and open safely.
	res = reAnchorTag.ReplaceAllStringFunc(res, cleanAnchorTag)

	return SanitizeResult{
		SanitizedHTML:         res,
		BlockedRemoteImages:   blocked,
		SuspectedPixels:       pixels,
		StrippedDangerousTags: stripped,
	}
}

func WrapDocument(sanitizedHTML string, blockRemoteImages bool) string {
	imgPolicy := "data:"
	if !blockRemoteImages {
		imgPolicy = "data: https: http:"
	}
	csp := "default-src 'none'; style-src 'unsafe-inline'; img-src " + imgPolicy + "; font-src data:; script-src 'none'; connect-src 'none'; frame-src 'none'; form-action 'none'; base-uri 'none';"
	return `<!doctype html><html><head><meta charset="utf-8"><meta name="referrer" content="no-referrer"><meta http-equiv="Content-Security-Policy" content="` + csp + `"><style>body{font-family:-apple-system,BlinkMacSystemFont,"PingFang SC",sans-serif;font-size:14px;line-height:1.6;color:#1f2328;margin:16px;word-wrap:break-word;}img{max-width:100%;height:auto;}a{color:#1d4ed8;}pre,code{white-space:pre-wrap;word-break:break-word;}@media (prefers-color-scheme:dark){body{color:#e6edf3;}a{color:#60a5fa;}}</style></head><body>` + sanitizedHTML + `</body></html>`
}

func CleanTrackingURL(rawURL string) string {
	u, err := url.Parse(rawURL)
	if err != nil || u.RawQuery == "" {
		return rawURL
	}
	q := u.Query()
	changed := false
	for k := range q {
		lk := strings.ToLower(k)
		if strings.HasPrefix(lk, "utm_") || strings.HasPrefix(lk, "ga_") || strings.HasPrefix(lk, "mtm_") || trackingParams[lk] {
			q.Del(k)
			changed = true
		}
	}
	if !changed {
		return rawURL
	}
	u.RawQuery = q.Encode()
	return u.String()
}

func cleanAnchorTag(tag string) string {
	loc := reHrefAttr.FindStringSubmatchIndex(tag)
	if len(loc) < 8 {
		return tag
	}
	rawHref := ""
	for g := 1; g <= 3; g++ {
		if loc[2*g] >= 0 && loc[2*g+1] >= 0 {
			rawHref = tag[loc[2*g]:loc[2*g+1]]
			break
		}
	}
	lower := strings.ToLower(strings.TrimSpace(rawHref))
	if !strings.HasPrefix(lower, "http://") && !strings.HasPrefix(lower, "https://") {
		return tag
	}
	cleaned := CleanTrackingURL(rawHref)
	rebuilt := tag[:loc[0]] + `href="` + strings.ReplaceAll(cleaned, `"`, `&quot;`) + `"` + tag[loc[1]:]
	lowerRebuilt := strings.ToLower(rebuilt)
	if !strings.Contains(lowerRebuilt, "target=") {
		rebuilt = strings.TrimSuffix(rebuilt, ">") + ` target="_blank">`
	}
	if !strings.Contains(lowerRebuilt, "rel=") {
		rebuilt = strings.TrimSuffix(rebuilt, ">") + ` rel="noopener noreferrer">`
	}
	return rebuilt
}

func extractAttr(tag, name string) string {
	re := regexp.MustCompile(`(?i)\b` + name + `\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))`)
	m := re.FindStringSubmatch(tag)
	if len(m) < 4 {
		return ""
	}
	for i := 1; i <= 3; i++ {
		if m[i] != "" {
			return m[i]
		}
	}
	return ""
}

func isRemoteImageTag(tag string) bool {
	src := strings.ToLower(strings.TrimSpace(extractAttr(tag, "src")))
	return strings.HasPrefix(src, "http://") || strings.HasPrefix(src, "https://") || strings.HasPrefix(src, "//")
}

func isSuspectedPixel(tag string) bool {
	lower := strings.ToLower(tag)
	for _, attr := range []string{"width", "height"} {
		raw := strings.TrimSuffix(strings.TrimSpace(extractAttr(lower, attr)), "px")
		if n, err := strconv.Atoi(raw); err == nil && n <= 3 {
			return true
		}
	}
	for _, hidden := range []string{
		"display:none", "display: none", "visibility:hidden", "visibility: hidden",
		"opacity:0", "opacity: 0", "width:1px", "width: 1px", "height:1px", "height: 1px",
		"width:0", "height:0",
	} {
		if strings.Contains(lower, hidden) {
			return true
		}
	}
	src := strings.ToLower(extractAttr(lower, "src"))
	for _, hint := range trackerHints {
		if strings.Contains(src, hint) {
			return true
		}
	}
	return false
}
