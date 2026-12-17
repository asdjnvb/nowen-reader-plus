package comicsource

import (
	"encoding/json"
	"image"
	"image/color"
	"strings"
	"testing"
	"time"
)

func TestJMNormalizeIDForPIDSearch(t *testing.T) {
	cases := map[string]string{
		"123456":                            "123456",
		" 123456 ":                          "123456",
		"JM123456":                          "123456",
		"jm-123456":                         "123456",
		"#123456":                           "123456",
		"＃123456":                           "123456",
		"https://18comic.vip/album/123456/": "123456",
		"album/123456":                      "123456",
		"巨乳":                                "",
		"":                                  "",
	}
	for input, want := range cases {
		if got := jmNormalizeID(input); got != want {
			t.Errorf("jmNormalizeID(%q) = %q, want %q", input, got, want)
		}
	}
}

func TestJMDescrambleTerminalSegmentsRestore(t *testing.T) {
	const width, height = 4, 20
	src := image.NewRGBA(image.Rect(0, 0, width, height))
	for y := 0; y < height; y++ {
		for x := 0; x < width; x++ {
			src.Set(x, y, color.RGBA{R: uint8(y * 10), G: 50, B: 0, A: 255})
		}
	}
	once, err := jmDescramble(src, 2)
	if err != nil {
		t.Fatalf("jmDescramble: %v", err)
	}
	// 2 段且高度整除时，上下两半互换：第一行应来自原图第 10 行。
	if r, _, _, _ := once.At(0, 0).RGBA(); uint8(r>>8) != 100 {
		t.Fatalf("first row red = %d, want 100", uint8(r>>8))
	}
	twice, err := jmDescramble(once, 2)
	if err != nil {
		t.Fatalf("jmDescramble twice: %v", err)
	}
	for y := 0; y < height; y++ {
		for x := 0; x < width; x++ {
			if twice.At(x, y) != src.At(x, y) {
				t.Fatalf("pixel (%d,%d) not restored: got %v want %v", x, y, twice.At(x, y), src.At(x, y))
			}
		}
	}
}

func TestJMRawTextJoinsAuthorArray(t *testing.T) {
	if got := jmRawText(json.RawMessage(`["作者A","作者B"]`)); got != "作者A, 作者B" {
		t.Fatalf("jmRawText(array) = %q", got)
	}
	if got := jmRawText(json.RawMessage(`"单作者"`)); got != "单作者" {
		t.Fatalf("jmRawText(string) = %q", got)
	}
	if got := jmRawTextList(json.RawMessage(`["A"," ","B"]`)); len(got) != 2 || got[0] != "A" || got[1] != "B" {
		t.Fatalf("jmRawTextList(array) = %#v", got)
	}
}

func TestJMImageCandidateOrderPrefersHealthyHosts(t *testing.T) {
	jmStateMu.Lock()
	oldGood := append([]string(nil), jmImageGoodOrder...)
	oldDead := make(map[string]time.Time, len(jmImageDeadUntil))
	for k, v := range jmImageDeadUntil {
		oldDead[k] = v
	}
	oldSeen := make(map[string]bool, len(jmSeenImage))
	for k, v := range jmSeenImage {
		oldSeen[k] = v
	}
	jmImageGoodOrder = nil
	jmImageDeadUntil = map[string]time.Time{}
	jmSeenImage = map[string]bool{}
	jmStateMu.Unlock()
	t.Cleanup(func() {
		jmStateMu.Lock()
		jmImageGoodOrder = oldGood
		jmImageDeadUntil = oldDead
		jmSeenImage = oldSeen
		jmStateMu.Unlock()
	})

	jmRememberImageHost("cdn-msp3.jmapinodeudzn.net")
	jmMarkDeadImageHost("cdn-msp.jmdanjonproxy.vip")
	target := "https://cdn-msp.jmdanjonproxy.vip/media/photos/123/00001.webp"
	candidates := jmImageCandidateURLs(target)
	if len(candidates) < 3 {
		t.Fatalf("expected multiple candidates, got %v", candidates)
	}
	wantFirst := "https://cdn-msp3.jmapinodeudzn.net/media/photos/123/00001.webp"
	if candidates[0] != wantFirst {
		t.Fatalf("first candidate = %q, want healthy host %q", candidates[0], wantFirst)
	}
	// 死亡主机应被后置，不能出现在健康候选之前。
	deadIndex := -1
	for i, raw := range candidates {
		if strings.Contains(raw, "cdn-msp.jmdanjonproxy.vip") {
			deadIndex = i
		}
	}
	if deadIndex >= 0 && deadIndex < len(candidates)-1 {
		// 允许在兜底组最前面，但必须在其它健康内置图床之后。
		for i := 1; i < deadIndex; i++ {
			if strings.Contains(candidates[i], "jmdanjonproxy.vip") {
				t.Fatalf("dead host appeared before healthy candidate: %v", candidates)
			}
		}
	}
}
