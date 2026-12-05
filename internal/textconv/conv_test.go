package textconv

import "testing"

func TestConvertT2S(t *testing.T) {
	cases := []struct{ in, want string }{
		{"歷史", "历史"},
		{"戀愛", "恋爱"},
		{"科幻", "科幻"},
		{"動作", "动作"},
		{"頭髮", "头发"},
		{"乾杯", "干杯"},
		{"", ""},
		{"abc", "abc"},
	}
	for _, tc := range cases {
		if got := Convert(tc.in, ModeT2S); got != tc.want {
			t.Errorf("Convert(%q, t2s) = %q, want %q", tc.in, got, tc.want)
		}
	}
}

func TestConvertOffKeepsOriginal(t *testing.T) {
	if got := Convert("歷史", ModeOff); got != "歷史" {
		t.Errorf("off mode should keep text, got %q", got)
	}
	if got := Normalize("歷史", ""); got != "歷史" {
		t.Errorf("empty mode should keep text, got %q", got)
	}
	if got := Normalize("歷史", "unknown"); got != "歷史" {
		t.Errorf("unknown mode should keep text, got %q", got)
	}
}

func TestParseMode(t *testing.T) {
	cases := map[string]Mode{
		"":     ModeOff,
		"off":  ModeOff,
		" T2S": ModeT2S,
		"s2t":  ModeS2T,
		"xx":   ModeOff,
	}
	for raw, want := range cases {
		if got := ParseMode(raw); got != want {
			t.Errorf("ParseMode(%q) = %q, want %q", raw, got, want)
		}
	}
}

func TestConvertS2T(t *testing.T) {
	if got := Convert("历史", ModeS2T); got == "历史" {
		t.Errorf("s2t should change simplified text, got %q", got)
	}
	if got := Convert("", ModeS2T); got != "" {
		t.Errorf("empty text should stay empty, got %q", got)
	}
}
