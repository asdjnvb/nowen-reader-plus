package comicsource

import (
	"encoding/json"
	"image"
	"image/color"
	"testing"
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
