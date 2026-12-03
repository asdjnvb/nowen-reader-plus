package source

import "testing"

// TestLooksLikeSiteNameIgnoresInvisibleCharacters covers the case that made
// "️海棠书屋" (leading U+FE0F) pass the old plain EqualFold check while the
// scraped title was "海棠书屋" — the site name ended up on the shelf.
func TestLooksLikeSiteNameIgnoresInvisibleCharacters(t *testing.T) {
	cases := []struct {
		name  string
		title string
		names []string
		want  bool
	}{
		{name: "invisible prefix on source name", title: "海棠书屋", names: []string{"\ufe0f海棠书屋"}, want: true},
		{name: "invisible prefix on title", title: "\ufeff海棠书屋", names: []string{"海棠书屋"}, want: true},
		{name: "spaces inside", title: "红 袖 添 香", names: []string{"红袖添香"}, want: true},
		{name: "generic suffix", title: "红袖添香小说网", names: []string{"红袖添香"}, want: true},
		{name: "generic prefix", title: "快读书城", names: []string{"快读"}, want: true},
		{name: "real title", title: "斗破苍穹", names: []string{"红袖添香"}, want: false},
		{name: "real title sharing one character", title: "斗破苍穹", names: []string{"斗罗大陆"}, want: false},
		{name: "empty", title: "   ", names: []string{"红袖添香"}, want: false},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if got := LooksLikeSiteName(tc.title, tc.names...); got != tc.want {
				t.Fatalf("LooksLikeSiteName(%q, %v) = %v, want %v", tc.title, tc.names, got, tc.want)
			}
		})
	}
}

func TestLooksLikeWebAddress(t *testing.T) {
	cases := map[string]bool{
		"https://www.hongxiu.com/book/1": true,
		"www.hongxiu.com":                true,
		"234.234516.xyz":                 true,
		"123.45.67.89":                   true,
		"hongxiu.com/book/1":             true,
		"斗破苍穹":                           false,
		"剑来":                             false,
		"1984":                           false,
		"三体":                             false,
		"Chapter 1.5":                    false,
		"":                               false,
	}
	for title, want := range cases {
		if got := LooksLikeWebAddress(title); got != want {
			t.Fatalf("LooksLikeWebAddress(%q) = %v, want %v", title, got, want)
		}
	}
}

func TestTrimTitleNoise(t *testing.T) {
	if got := TrimTitleNoise("\ufe0f\ufeff 斗破苍穹 \u200b"); got != "斗破苍穹" {
		t.Fatalf("TrimTitleNoise left %q", got)
	}
	// Interior characters are content, not noise.
	if got := TrimTitleNoise("剑来·上"); got != "剑来·上" {
		t.Fatalf("TrimTitleNoise removed interior rune: %q", got)
	}
}

func TestPlausibleBookTitleRejectsDomains(t *testing.T) {
	if PlausibleBookTitle("234.234516.xyz") {
		t.Fatal("a bare domain must not pass as a book title")
	}
	if !PlausibleBookTitle("斗破苍穹") {
		t.Fatal("a normal title must pass")
	}
}
