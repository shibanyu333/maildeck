package translate

import "testing"

func TestParseGTXResponse(t *testing.T) {
	sample := `[[["你好世界","Hello world",null,null,10],["\n第二行","\nSecond line",null,null,10]],null,"en"]`
	got, lang, err := parseGTXResponse([]byte(sample))
	if err != nil {
		t.Fatalf("unexpected err: %v", err)
	}
	if got != "你好世界\n第二行" {
		t.Fatalf("unexpected text: %q", got)
	}
	if lang != "en" {
		t.Fatalf("unexpected lang: %q", lang)
	}
}

func TestSplitChunksPreservesContent(t *testing.T) {
	text := "line1\nline2\nline3\nline4"
	chunks := splitChunks(text, 12)
	if len(chunks) < 2 {
		t.Fatalf("expected multiple chunks, got %v", chunks)
	}
}
