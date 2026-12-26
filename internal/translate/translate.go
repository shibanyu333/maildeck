package translate

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strings"
	"sync"
	"time"
)

type Options struct {
	TargetLang string
	APIBaseURL string // Optional OpenAI-compatible base URL (e.g. https://api.openai.com/v1)
	APIKey     string
	Model      string
}

type Result struct {
	TranslatedText string `json:"translatedText"`
	DetectedLang   string `json:"detectedLang,omitempty"`
	TargetLang     string `json:"targetLang"`
	Provider       string `json:"provider"`
	Cached         bool   `json:"cached,omitempty"`
}

type Translator struct {
	client *http.Client
	mu     sync.Mutex
	cache  map[string]Result
	order  []string
}

func New() *Translator {
	transport := &http.Transport{
		MaxIdleConns:        16,
		MaxIdleConnsPerHost: 8,
		IdleConnTimeout:     90 * time.Second,
	}
	return &Translator{
		client: &http.Client{Timeout: 20 * time.Second, Transport: transport},
		cache:  make(map[string]Result),
	}
}

func NormalizeTargetLang(lang string) string {
	l := strings.TrimSpace(lang)
	switch strings.ToLower(l) {
	case "", "zh", "zh-cn", "zh-hans", "zh_cn":
		return "zh-CN"
	case "zh-tw", "zh-hant", "zh_tw", "zh-hk":
		return "zh-TW"
	case "en", "en-us", "en-gb":
		return "en"
	case "ja", "jp":
		return "ja"
	case "ko", "kr":
		return "ko"
	default:
		return l
	}
}

func LangDisplayName(lang string) string {
	switch NormalizeTargetLang(lang) {
	case "zh-CN":
		return "简体中文"
	case "zh-TW":
		return "繁體中文"
	case "en":
		return "English"
	case "ja":
		return "日本語"
	case "ko":
		return "한국어"
	default:
		return lang
	}
}

func (t *Translator) Translate(ctx context.Context, text string, opts Options) (Result, error) {
	trimmed := strings.TrimSpace(text)
	target := NormalizeTargetLang(opts.TargetLang)
	if trimmed == "" {
		return Result{TranslatedText: "", TargetLang: target, Provider: "none"}, nil
	}

	useCustom := strings.TrimSpace(opts.APIBaseURL) != "" && strings.TrimSpace(opts.APIKey) != ""
	providerKey := "builtin"
	if useCustom {
		providerKey = "custom:" + strings.TrimSpace(opts.APIBaseURL) + ":" + strings.TrimSpace(opts.Model)
	}
	cacheKey := hashKey(providerKey + "|" + target + "|" + trimmed)

	t.mu.Lock()
	if cached, ok := t.cache[cacheKey]; ok {
		t.mu.Unlock()
		cached.Cached = true
		return cached, nil
	}
	t.mu.Unlock()

	var res Result
	var err error
	if useCustom {
		res, err = t.translateOpenAI(ctx, trimmed, target, opts)
	} else {
		res, err = t.translateGoogleGTX(ctx, trimmed, target)
		if err != nil {
			res, err = t.translateMyMemory(ctx, trimmed, target)
		}
	}
	if err != nil {
		return Result{}, err
	}

	t.mu.Lock()
	if len(t.order) >= 200 {
		oldest := t.order[0]
		t.order = t.order[1:]
		delete(t.cache, oldest)
	}
	t.cache[cacheKey] = res
	t.order = append(t.order, cacheKey)
	t.mu.Unlock()

	return res, nil
}

func hashKey(s string) string {
	h := sha256.Sum256([]byte(s))
	return hex.EncodeToString(h[:16])
}

func splitChunks(text string, maxRunes int) []string {
	if len([]rune(text)) <= maxRunes {
		return []string{text}
	}
	paras := strings.Split(text, "\n")
	var chunks []string
	var cur strings.Builder
	curLen := 0
	flush := func() {
		if cur.Len() > 0 {
			chunks = append(chunks, cur.String())
			cur.Reset()
			curLen = 0
		}
	}
	for _, p := range paras {
		pr := []rune(p)
		if len(pr) > maxRunes {
			flush()
			for start := 0; start < len(pr); start += maxRunes {
				end := start + maxRunes
				if end > len(pr) {
					end = len(pr)
				}
				chunks = append(chunks, string(pr[start:end]))
			}
			continue
		}
		if curLen > 0 && curLen+len(pr)+1 > maxRunes {
			flush()
		}
		if cur.Len() > 0 {
			cur.WriteByte('\n')
			curLen++
		}
		cur.WriteString(p)
		curLen += len(pr)
	}
	flush()
	return chunks
}

func (t *Translator) translateGoogleGTX(ctx context.Context, text, target string) (Result, error) {
	chunks := splitChunks(text, 3500)
	out := make([]string, len(chunks))
	detectedList := make([]string, len(chunks))
	errs := make([]error, len(chunks))

	var wg sync.WaitGroup
	for i, chunk := range chunks {
		wg.Add(1)
		go func(idx int, ch string) {
			defer wg.Done()
			form := url.Values{}
			form.Set("client", "gtx")
			form.Set("sl", "auto")
			form.Set("tl", target)
			form.Set("dt", "t")
			form.Set("q", ch)

			req, err := http.NewRequestWithContext(
				ctx,
				http.MethodPost,
				"https://translate.googleapis.com/translate_a/single",
				strings.NewReader(form.Encode()),
			)
			if err != nil {
				errs[idx] = err
				return
			}
			req.Header.Set("Content-Type", "application/x-www-form-urlencoded; charset=utf-8")
			req.Header.Set("User-Agent", "Mozilla/5.0")

			resp, err := t.client.Do(req)
			if err != nil {
				errs[idx] = fmt.Errorf("翻译请求失败：%w", err)
				return
			}
			body, readErr := io.ReadAll(io.LimitReader(resp.Body, 2<<20))
			resp.Body.Close()
			if readErr != nil {
				errs[idx] = readErr
				return
			}
			if resp.StatusCode != http.StatusOK {
				errs[idx] = fmt.Errorf("翻译服务返回 HTTP %d", resp.StatusCode)
				return
			}
			translated, lang, err := parseGTXResponse(body)
			if err != nil {
				errs[idx] = err
				return
			}
			out[idx] = translated
			detectedList[idx] = lang
		}(i, chunk)
	}
	wg.Wait()

	detected := ""
	for i := range chunks {
		if errs[i] != nil {
			return Result{}, errs[i]
		}
		if detected == "" && detectedList[i] != "" {
			detected = detectedList[i]
		}
	}
	return Result{
		TranslatedText: strings.Join(out, "\n"),
		DetectedLang:   detected,
		TargetLang:     target,
		Provider:       "内置翻译",
	}, nil
}

func parseGTXResponse(raw []byte) (string, string, error) {
	var top []any
	if err := json.Unmarshal(raw, &top); err != nil {
		return "", "", fmt.Errorf("解析翻译结果失败：%w", err)
	}
	if len(top) == 0 {
		return "", "", fmt.Errorf("翻译结果为空")
	}
	segs, ok := top[0].([]any)
	if !ok {
		return "", "", fmt.Errorf("翻译格式异常")
	}
	var sb strings.Builder
	for _, item := range segs {
		pair, ok := item.([]any)
		if !ok || len(pair) == 0 {
			continue
		}
		if s, ok := pair[0].(string); ok {
			sb.WriteString(s)
		}
	}
	detected := ""
	if len(top) > 2 {
		if s, ok := top[2].(string); ok {
			detected = s
		}
	}
	return sb.String(), detected, nil
}

func (t *Translator) translateMyMemory(ctx context.Context, text, target string) (Result, error) {
	chunks := splitChunks(text, 450)
	var out []string
	source := "en"
	if strings.HasPrefix(strings.ToLower(target), "en") {
		source = "zh-CN"
	}
	for _, chunk := range chunks {
		u := fmt.Sprintf(
			"https://api.mymemory.translated.net/get?q=%s&langpair=%s|%s",
			url.QueryEscape(chunk),
			url.QueryEscape(source),
			url.QueryEscape(target),
		)
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
		if err != nil {
			return Result{}, err
		}
		resp, err := t.client.Do(req)
		if err != nil {
			return Result{}, fmt.Errorf("备用翻译失败：%w", err)
		}
		body, readErr := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
		resp.Body.Close()
		if readErr != nil {
			return Result{}, readErr
		}
		var parsed struct {
			ResponseData struct {
				TranslatedText string `json:"translatedText"`
			} `json:"responseData"`
			ResponseStatus int `json:"responseStatus"`
		}
		if err := json.Unmarshal(body, &parsed); err != nil {
			return Result{}, err
		}
		if parsed.ResponseStatus != 200 && parsed.ResponseData.TranslatedText == "" {
			return Result{}, fmt.Errorf("备用翻译服务不可用（状态 %d）", parsed.ResponseStatus)
		}
		out = append(out, parsed.ResponseData.TranslatedText)
	}
	return Result{
		TranslatedText: strings.Join(out, "\n"),
		TargetLang:     target,
		Provider:       "MyMemory",
	}, nil
}

func (t *Translator) translateOpenAI(ctx context.Context, text, target string, opts Options) (Result, error) {
	base := strings.TrimRight(strings.TrimSpace(opts.APIBaseURL), "/")
	endpoint := base
	if !strings.HasSuffix(base, "/chat/completions") {
		endpoint = base + "/chat/completions"
	}
	model := strings.TrimSpace(opts.Model)
	if model == "" {
		model = "gpt-4o-mini"
	}
	payload := map[string]any{
		"model":       model,
		"temperature": 0.1,
		"messages": []map[string]string{
			{
				"role":    "system",
				"content": fmt.Sprintf("You are a precise email translator. Translate the user's email text accurately into %s. Preserve line breaks, URLs, codes, and numbers. Output ONLY the translation without commentary.", LangDisplayName(target)),
			},
			{
				"role":    "user",
				"content": text,
			},
		},
	}
	rawBody, _ := json.Marshal(payload)
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, endpoint, bytes.NewReader(rawBody))
	if err != nil {
		return Result{}, err
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", "Bearer "+strings.TrimSpace(opts.APIKey))

	resp, err := t.client.Do(req)
	if err != nil {
		return Result{}, fmt.Errorf("自定义翻译接口请求失败：%w", err)
	}
	body, readErr := io.ReadAll(io.LimitReader(resp.Body, 2<<20))
	resp.Body.Close()
	if readErr != nil {
		return Result{}, readErr
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return Result{}, fmt.Errorf("自定义翻译接口返回 HTTP %d：%s", resp.StatusCode, strings.TrimSpace(string(body)))
	}
	var parsed struct {
		Choices []struct {
			Message struct {
				Content string `json:"content"`
			} `json:"message"`
		} `json:"choices"`
	}
	if err := json.Unmarshal(body, &parsed); err != nil {
		return Result{}, err
	}
	if len(parsed.Choices) == 0 {
		return Result{}, fmt.Errorf("自定义翻译接口未返回内容")
	}
	return Result{
		TranslatedText: strings.TrimSpace(parsed.Choices[0].Message.Content),
		TargetLang:     target,
		Provider:       "AI 翻译 (" + model + ")",
	}, nil
}
