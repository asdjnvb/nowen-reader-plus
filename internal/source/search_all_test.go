package source

import (
	"context"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestNormalizeBookKeyMergesDecorations(t *testing.T) {
	cases := [][2][2]string{
		// [title, author] pairs that must merge.
		{{"《剑来》", "烽火戏诸侯"}, {"剑来", "烽火戏诸侯著"}},
		{{"剑来（精校版）", "作者：烽火戏诸侯"}, {"剑来 全集", "烽火戏诸侯"}},
		{{"[剑来]", "烽火戏诸侯"}, {"剑　来", "烽火戏诸侯"}},
	}
	for _, pair := range cases {
		left := NormalizeBookKey(pair[0][0], pair[0][1])
		right := NormalizeBookKey(pair[1][0], pair[1][1])
		if left != right {
			t.Fatalf("expected merge for %v vs %v, got %q != %q", pair[0], pair[1], left, right)
		}
	}
}

func TestNormalizeBookKeyKeepsDifferentWorksApart(t *testing.T) {
	cases := [][2][2]string{
		// Same title, different author must stay separate.
		{{"剑来", "烽火戏诸侯"}, {"剑来", "某某"}},
		// Same author, different title must stay separate.
		{{"剑来", "烽火戏诸侯"}, {"雪中悍刀行", "烽火戏诸侯"}},
	}
	for _, pair := range cases {
		left := NormalizeBookKey(pair[0][0], pair[0][1])
		right := NormalizeBookKey(pair[1][0], pair[1][1])
		if left == right {
			t.Fatalf("expected distinct keys for %v vs %v", pair[0], pair[1])
		}
	}
}

// TestSearchAllKeepsComicSources proves comics are first-class search results:
// a source flagged as a comic (bookSourceType=1) still contributes a group, and
// the book keeps type=comic so the UI can route it to the comic reader.
func TestSearchAllKeepsComicSources(t *testing.T) {
	t.Setenv("NOWEN_ALLOW_PRIVATE_SOURCES", "1")
	t.Setenv("DATA_DIR", t.TempDir())

	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		fmt.Fprint(w, `<html><body>
			<div class="item"><a class="title" href="/book/1">剑来</a><span class="author">烽火戏诸侯</span></div>
		</body></html>`)
	}))
	defer server.Close()

	// bookSourceType:1 marks the source as a comic source.
	raw := fmt.Sprintf(`{"bookSourceName":%q,"bookSourceUrl":%q,"bookSourceType":1,"searchUrl":"/search?q={{key}}",`+
		`"ruleSearch":{"bookList":"@css:.item","name":"@css:.title@text","author":"@css:.author@text","bookUrl":"@css:.title@href"}}`,
		"漫画源", server.URL)
	instance, err := SaveInstance(Instance{
		Provider: "legado",
		Name:     "漫画源",
		BaseURL:  server.URL,
		Enabled:  true,
		Options:  map[string]string{"legadoJson": raw},
	})
	if err != nil {
		t.Fatalf("save instance: %v", err)
	}
	defer DeleteInstance(instance.ID)

	manager := NewManager()
	groups, _ := manager.SearchAll(context.Background(), "剑来", 1)
	if len(groups) != 1 {
		t.Fatalf("comic results must be kept, got %d groups: %+v", len(groups), groups)
	}
	if got := groups[0].Type; got != "comic" {
		t.Fatalf("group type = %q, want comic", got)
	}
	if len(groups[0].Sources) != 1 || groups[0].Sources[0].Book.Type != "comic" {
		t.Fatalf("book type must stay comic: %+v", groups[0].Sources)
	}
}

func TestVerifyNoResultErrors(t *testing.T) {
	if !isNoResultError(errTest("no books found")) {
		t.Fatal("search empty result should be recognised")
	}
	if !isNoResultError(errTest("no chapters found")) {
		t.Fatal("empty catalog should be recognised")
	}
	if isNoResultError(errTest("HTTP 403")) {
		t.Fatal("transport failures must not be treated as empty results")
	}
}

func TestPlausibleBookTitle(t *testing.T) {
	for _, bad := range []string{"", "   ", "https://example.com/book/1", "HTTP://x.y/z"} {
		if plausibleBookTitle(bad) {
			t.Fatalf("%q should be rejected", bad)
		}
	}
	for _, good := range []string{"剑来", "《剑来》", "Sword 2"} {
		if !plausibleBookTitle(good) {
			t.Fatalf("%q should be accepted", good)
		}
	}
}

func TestRelevanceRank(t *testing.T) {
	cases := []struct {
		query, title, author string
		want                 int
	}{
		{"剑来", "剑来", "烽火戏诸侯", relevanceExact},
		{"剑来", "《剑来》", "烽火戏诸侯", relevanceExact},
		{"剑来", "剑来 第二部", "烽火戏诸侯", relevancePrefix},
		{"剑来", "剑来封天", "洗星辰", relevancePrefix},
		{"烽火戏诸侯", "剑来", "烽火戏诸侯", relevanceAuthor},
		{"剑来", "雪中悍刀行", "烽火戏诸侯", relevanceUnrelated},
		// The fuzzy hits that used to sit on the first screen of a "剑来" search.
		{"剑来", "深空来剑", "徒手摘葡萄", relevanceUnrelated},
		{"剑来", "御剑人间来", "长江浪子", relevanceUnrelated},
		{"剑来", "来吻我", "曲朝", relevanceUnrelated},
	}
	for _, c := range cases {
		if got := relevanceRank(c.query, c.title, c.author); got != c.want {
			t.Fatalf("relevanceRank(%q,%q,%q) = %d, want %d", c.query, c.title, c.author, got, c.want)
		}
	}
}

// TestSortedPutsRelevantFirst guards the ordering rule: a fuzzy hit carried by
// more sites must not outrank the book the user actually typed.
func TestSortedPutsRelevantFirst(t *testing.T) {
	acc := newSearchAccumulator("剑来")
	makeGroup := func(title string, sources int) *BookGroup {
		group := &BookGroup{
			Key:     NormalizeBookKey(title, "作者"),
			Title:   title,
			Sources: make([]SourceHit, sources),
			rank:    relevanceRank("剑来", title, "作者"),
		}
		acc.groups = append(acc.groups, group)
		return group
	}
	makeGroup("来吻我", 6)
	makeGroup("深空来剑", 4)
	makeGroup("剑来", 1)

	sorted := acc.sorted()
	if sorted[0].Title != "剑来" {
		t.Fatalf("exact match should come first, got %q", sorted[0].Title)
	}
	seenLow := false
	for _, group := range sorted {
		if group.Relevance == "low" {
			seenLow = true
			continue
		}
		if seenLow {
			t.Fatalf("%q is a relevant hit but follows an unrelated one", group.Title)
		}
	}
}

// TestAuthorsCompatible documents the merge rule for missing authors.
func TestAuthorsCompatible(t *testing.T) {
	cases := []struct {
		left, right string
		want        bool
	}{
		{"", "烽火戏诸侯", true},
		{"烽火戏诸侯", "", true},
		{"烽火戏诸侯", "烽火戏诸侯著", true},
		{"作者：烽火戏诸侯", "烽火戏诸侯", true},
		{"烽火戏诸侯", "某某", false},
	}
	for _, c := range cases {
		if got := authorsCompatible(c.left, c.right); got != c.want {
			t.Fatalf("authorsCompatible(%q,%q) = %v, want %v", c.left, c.right, got, c.want)
		}
	}
}

type errTest string

func (e errTest) Error() string { return string(e) }

// TestSearchAllMergesSameWorkAcrossSources proves that two sources returning the
// same work with decorated titles end up in one group with both copies attached.
func TestSearchAllMergesSameWorkAcrossSources(t *testing.T) {
	t.Setenv("NOWEN_ALLOW_PRIVATE_SOURCES", "1")
	t.Setenv("DATA_DIR", t.TempDir())

	serve := func(title, author string) *httptest.Server {
		return httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			w.Header().Set("Content-Type", "text/html; charset=utf-8")
			fmt.Fprintf(w, `<html><body>
				<div class="item"><a class="title" href="/book/1">%s</a><span class="author">%s</span></div>
				<div class="item"><a class="title" href="/book/2">另一本书</a><span class="author">另一位作者</span></div>
			</body></html>`, title, author)
		}))
	}
	serverA := serve("《剑来》", "烽火戏诸侯")
	defer serverA.Close()
	serverB := serve("剑来（精校版）", "烽火戏诸侯著")
	defer serverB.Close()

	saved := make([]string, 0, 2)
	save := func(name, base string) {
		raw := fmt.Sprintf(`{"bookSourceName":%q,"bookSourceUrl":%q,"searchUrl":"/search?q={{key}}",`+
			`"ruleSearch":{"bookList":"@css:.item","name":"@css:.title@text","author":"@css:.author@text","bookUrl":"@css:.title@href"}}`,
			name, base)
		instance, err := SaveInstance(Instance{
			Provider: "legado",
			Name:     name,
			BaseURL:  base,
			Enabled:  true,
			Options:  map[string]string{"legadoJson": raw},
		})
		if err != nil {
			t.Fatalf("save instance %s: %v", name, err)
		}
		saved = append(saved, instance.ID)
	}
	save("源甲", serverA.URL)
	save("源乙", serverB.URL)
	defer func() {
		for _, id := range saved {
			_ = DeleteInstance(id)
		}
	}()

	manager := NewManager()
	groups, _ := manager.SearchAll(context.Background(), "剑来", 1)

	var target *BookGroup
	for i := range groups {
		if NormalizeBookKey(groups[i].Title, groups[i].Author) == NormalizeBookKey("剑来", "烽火戏诸侯") {
			target = &groups[i]
			break
		}
	}
	if target == nil {
		t.Fatalf("merged group not found in %+v", groups)
	}
	if len(target.Sources) != 2 {
		t.Fatalf("expected 2 source copies, got %d: %+v", len(target.Sources), target.Sources)
	}
	if target.Sources[0].InstanceID == target.Sources[1].InstanceID {
		t.Fatal("both copies came from the same source")
	}

	// A different title/author pair must never be merged into the same group.
	for _, group := range groups {
		if group.Key == target.Key {
			continue
		}
		if len(group.Sources) > 2 {
			t.Fatalf("unexpected over-merged group: %+v", group)
		}
	}
}

// TestSearchAllDedupesPerSourceAndDropsQueryIgnoringSources covers two real
// failure modes seen on live sources: one site listing the same work twice
// (which used to fake a "2 源" badge) and a magazine index that answers every
// keyword with its own front page.
func TestSearchAllDedupesPerSourceAndDropsQueryIgnoringSources(t *testing.T) {
	t.Setenv("NOWEN_ALLOW_PRIVATE_SOURCES", "1")
	t.Setenv("DATA_DIR", t.TempDir())

	// Duplicates: same title/author, two different book URLs.
	dupe := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		fmt.Fprint(w, `<html><body>
			<div class="item"><a class="title" href="/book/1">剑来</a><span class="author">烽火戏诸侯</span></div>
			<div class="item"><a class="title" href="/book/2">剑来</a><span class="author">烽火戏诸侯</span></div>
		</body></html>`)
	}))
	defer dupe.Close()

	// Front page: ignores the keyword and returns a list of unrelated issues.
	frontPage := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		fmt.Fprint(w, "<html><body>")
		for i := 1; i <= 10; i++ {
			fmt.Fprintf(w, `<div class="item"><a class="title" href="/issue/%d">2024年第%d期</a></div>`, i, i)
		}
		fmt.Fprint(w, "</body></html>")
	}))
	defer frontPage.Close()

	saved := make([]string, 0, 2)
	save := func(name, base string) {
		raw := fmt.Sprintf(`{"bookSourceName":%q,"bookSourceUrl":%q,"searchUrl":"/search?q={{key}}",`+
			`"ruleSearch":{"bookList":"@css:.item","name":"@css:.title@text","author":"@css:.author@text","bookUrl":"@css:.title@href"}}`,
			name, base)
		instance, err := SaveInstance(Instance{
			Provider: "legado",
			Name:     name,
			BaseURL:  base,
			Enabled:  true,
			Options:  map[string]string{"legadoJson": raw},
		})
		if err != nil {
			t.Fatalf("save instance %s: %v", name, err)
		}
		saved = append(saved, instance.ID)
	}
	save("重复源", dupe.URL)
	save("首页源", frontPage.URL)
	defer func() {
		for _, id := range saved {
			_ = DeleteInstance(id)
		}
	}()

	manager := NewManager()
	groups, failures := manager.SearchAll(context.Background(), "剑来", 1)

	var target *BookGroup
	for i := range groups {
		if NormalizeBookKey(groups[i].Title, groups[i].Author) == NormalizeBookKey("剑来", "烽火戏诸侯") {
			target = &groups[i]
			break
		}
	}
	if target == nil {
		t.Fatalf("work missing from results: %+v", groups)
	}
	if len(target.Sources) != 1 {
		t.Fatalf("one site must contribute a single copy, got %d", len(target.Sources))
	}

	for _, group := range groups {
		if strings.HasPrefix(group.Title, "2024年") {
			t.Fatalf("query-ignoring source leaked into results: %+v", group)
		}
	}
	found := false
	for _, failure := range failures {
		if failure.InstanceID == saved[1] && strings.Contains(failure.Message, "无关") {
			found = true
		}
	}
	if !found {
		t.Fatalf("expected the query-ignoring source to be reported, got %+v", failures)
	}
}

// TestSearchAllMergesWorkWhenOneSourceOmitsAuthor covers sources that leave the
// author blank: the same novel must still end up on one card, and the group
// must adopt the author it learns from the source that does know it.
func TestSearchAllMergesWorkWhenOneSourceOmitsAuthor(t *testing.T) {
	t.Setenv("NOWEN_ALLOW_PRIVATE_SOURCES", "1")
	t.Setenv("DATA_DIR", t.TempDir())

	serve := func(author string) *httptest.Server {
		return httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			w.Header().Set("Content-Type", "text/html; charset=utf-8")
			fmt.Fprintf(w, `<html><body><div class="item"><a class="title" href="/book/1">剑来</a>`+
				`<span class="author">%s</span></div></body></html>`, author)
		}))
	}
	withAuthor := serve("烽火戏诸侯")
	defer withAuthor.Close()
	withoutAuthor := serve("")
	defer withoutAuthor.Close()

	saved := make([]string, 0, 2)
	for index, server := range []*httptest.Server{withAuthor, withoutAuthor} {
		name := fmt.Sprintf("作者源%d", index+1)
		raw := fmt.Sprintf(`{"bookSourceName":%q,"bookSourceUrl":%q,"searchUrl":"/search?q={{key}}",`+
			`"ruleSearch":{"bookList":"@css:.item","name":"@css:.title@text","author":"@css:.author@text","bookUrl":"@css:.title@href"}}`,
			name, server.URL)
		instance, err := SaveInstance(Instance{
			Provider: "legado",
			Name:     name,
			BaseURL:  server.URL,
			Enabled:  true,
			Options:  map[string]string{"legadoJson": raw},
		})
		if err != nil {
			t.Fatalf("save instance: %v", err)
		}
		saved = append(saved, instance.ID)
	}
	defer func() {
		for _, id := range saved {
			_ = DeleteInstance(id)
		}
	}()

	manager := NewManager()
	groups, _ := manager.SearchAll(context.Background(), "剑来", 1)

	found := 0
	for i := range groups {
		if groups[i].Title != "剑来" {
			continue
		}
		found++
		if len(groups[i].Sources) != 2 {
			t.Fatalf("expected both copies on one card, got %+v", groups[i])
		}
		if groups[i].Author != "烽火戏诸侯" {
			t.Fatalf("group should adopt the known author, got %q", groups[i].Author)
		}
	}
	if found != 1 {
		t.Fatalf("expected a single 剑来 card, got %d", found)
	}

	// The reader's 换源 lookup must find the other copy even from the source
	// that has no author for it.
	hits := manager.CrossSource(context.Background(), "剑来", "", saved[1], 5)
	if len(hits) != 1 || hits[0].InstanceID != saved[0] {
		t.Fatalf("cross source lookup failed: %+v", hits)
	}
}

// TestCrossSourceFindsTheSameWorkOnAnotherSource covers the "换源" lookup path.
func TestCrossSourceFindsTheSameWorkOnAnotherSource(t *testing.T) {
	t.Setenv("NOWEN_ALLOW_PRIVATE_SOURCES", "1")
	t.Setenv("DATA_DIR", t.TempDir())

	serve := func(title, author string) *httptest.Server {
		return httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			w.Header().Set("Content-Type", "text/html; charset=utf-8")
			fmt.Fprintf(w, `<html><body><div class="item"><a class="title" href="/book/1">%s</a><span class="author">%s</span></div></body></html>`, title, author)
		}))
	}
	serverA := serve("剑来", "烽火戏诸侯")
	defer serverA.Close()
	serverB := serve("剑来", "烽火戏诸侯")
	defer serverB.Close()

	saved := make([]string, 0, 2)
	for index, server := range []*httptest.Server{serverA, serverB} {
		name := fmt.Sprintf("换源源%d", index+1)
		raw := fmt.Sprintf(`{"bookSourceName":%q,"bookSourceUrl":%q,"searchUrl":"/search?q={{key}}",`+
			`"ruleSearch":{"bookList":"@css:.item","name":"@css:.title@text","author":"@css:.author@text","bookUrl":"@css:.title@href"}}`,
			name, server.URL)
		instance, err := SaveInstance(Instance{
			Provider: "legado",
			Name:     name,
			BaseURL:  server.URL,
			Enabled:  true,
			Options:  map[string]string{"legadoJson": raw},
		})
		if err != nil {
			t.Fatalf("save instance: %v", err)
		}
		saved = append(saved, instance.ID)
	}
	defer func() {
		for _, id := range saved {
			_ = DeleteInstance(id)
		}
	}()

	manager := NewManager()
	hits := manager.CrossSource(context.Background(), "剑来", "烽火戏诸侯", saved[0], 5)
	if len(hits) != 1 {
		t.Fatalf("expected exactly the other source, got %+v", hits)
	}
	if hits[0].InstanceID != saved[1] {
		t.Fatalf("unexpected source: %+v", hits[0])
	}
}

// TestSearchAllInGroupFiltersSources proves the group filter only queries the
// sources in the requested bucket.
func TestSearchAllInGroupFiltersSources(t *testing.T) {
	t.Setenv("NOWEN_ALLOW_PRIVATE_SOURCES", "1")
	t.Setenv("DATA_DIR", t.TempDir())

	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		fmt.Fprint(w, `<html><body>
			<div class="item"><a class="title" href="/book/1">剑来</a><span class="author">烽火戏诸侯</span></div>
		</body></html>`)
	}))
	defer server.Close()

	raw := fmt.Sprintf(`{"bookSourceName":%q,"bookSourceUrl":%q,"searchUrl":"/search?q={{key}}",`+
		`"ruleSearch":{"bookList":"@css:.item","name":"@css:.title@text","author":"@css:.author@text","bookUrl":"@css:.title@href"}}`,
		"分组源", server.URL)
	inGroup, err := SaveInstance(Instance{
		Provider: "legado",
		Name:     "分组源",
		BaseURL:  server.URL,
		Enabled:  true,
		Group:    "玄幻",
		Options:  map[string]string{"legadoJson": raw},
	})
	if err != nil {
		t.Fatalf("save in-group: %v", err)
	}
	defer DeleteInstance(inGroup.ID)
	other, err := SaveInstance(Instance{
		Provider: "legado",
		Name:     "其它源",
		BaseURL:  server.URL,
		Enabled:  true,
		Group:    "都市",
		Options:  map[string]string{"legadoJson": raw},
	})
	if err != nil {
		t.Fatalf("save other: %v", err)
	}
	defer DeleteInstance(other.ID)

	manager := NewManager()
	got, _ := manager.SearchAllInGroup(context.Background(), "剑来", SearchOptions{Page: 1, Group: "玄幻"})
	if len(got) != 1 || len(got[0].Sources) != 1 {
		t.Fatalf("expected one group with one source, got %+v", got)
	}
	if got[0].Sources[0].InstanceID != inGroup.ID {
		t.Fatalf("group filter picked the wrong source: %+v", got[0].Sources)
	}
}

// TestStreamSearchEmitsGroupsAndDone proves the streaming search emits at least
// one group event and exactly one done event, and caches the result.
func TestStreamSearchEmitsGroupsAndDone(t *testing.T) {
	t.Setenv("NOWEN_ALLOW_PRIVATE_SOURCES", "1")
	t.Setenv("DATA_DIR", t.TempDir())

	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		fmt.Fprint(w, `<html><body>
			<div class="item"><a class="title" href="/book/1">剑来</a><span class="author">烽火戏诸侯</span></div>
		</body></html>`)
	}))
	defer server.Close()

	raw := fmt.Sprintf(`{"bookSourceName":%q,"bookSourceUrl":%q,"searchUrl":"/search?q={{key}}",`+
		`"ruleSearch":{"bookList":"@css:.item","name":"@css:.title@text","author":"@css:.author@text","bookUrl":"@css:.title@href"}}`,
		"流式源", server.URL)
	instance, err := SaveInstance(Instance{
		Provider: "legado",
		Name:     "流式源",
		BaseURL:  server.URL,
		Enabled:  true,
		Options:  map[string]string{"legadoJson": raw},
	})
	if err != nil {
		t.Fatalf("save instance: %v", err)
	}
	defer DeleteInstance(instance.ID)

	manager := NewManager()
	var groupEvents, doneEvents int
	manager.StreamSearch(context.Background(), "剑来", SearchOptions{Page: 1}, func(event SearchEvent) {
		switch event.Kind {
		case "group":
			groupEvents++
		case "done":
			doneEvents++
		}
	})
	if groupEvents == 0 {
		t.Fatal("expected at least one group event")
	}
	if doneEvents != 1 {
		t.Fatalf("expected exactly one done event, got %d", doneEvents)
	}

	// A second identical search must replay from cache (groups emitted again).
	var replayed int
	manager.StreamSearch(context.Background(), "剑来", SearchOptions{Page: 1}, func(event SearchEvent) {
		if event.Kind == "group" {
			replayed++
		}
	})
	if replayed == 0 {
		t.Fatal("cached search should replay groups")
	}
}

// TestFindInCachedSearchReusesAggregatedResult covers the "切换书源" path: once
// the user has searched a title, opening the switch-source panel must reuse
// that snapshot instead of scanning every site a second time.
func TestFindInCachedSearchReusesAggregatedResult(t *testing.T) {
	t.Setenv("NOWEN_ALLOW_PRIVATE_SOURCES", "1")
	t.Setenv("DATA_DIR", t.TempDir())

	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		fmt.Fprint(w, `<html><body>
			<div class="item"><a class="title" href="/book/1">剑来</a><span class="author">烽火戏诸侯</span></div>
		</body></html>`)
	}))
	defer server.Close()

	saved := make([]string, 0, 2)
	for index := 0; index < 2; index++ {
		raw := fmt.Sprintf(`{"bookSourceName":%q,"bookSourceUrl":%q,"searchUrl":"/search?q={{key}}",`+
			`"ruleSearch":{"bookList":"@css:.item","name":"@css:.title@text","author":"@css:.author@text","bookUrl":"@css:.title@href"}}`,
			fmt.Sprintf("缓存源%d", index+1), server.URL)
		instance, err := SaveInstance(Instance{
			Provider: "legado",
			Name:     fmt.Sprintf("缓存源%d", index+1),
			BaseURL:  server.URL,
			Enabled:  true,
			Options:  map[string]string{"legadoJson": raw},
		})
		if err != nil {
			t.Fatalf("save instance: %v", err)
		}
		saved = append(saved, instance.ID)
	}
	defer func() {
		for _, id := range saved {
			_ = DeleteInstance(id)
		}
	}()

	manager := NewManager()

	// Nothing searched yet: the panel would have to fall back to CrossSource.
	if _, _, found := manager.FindInCachedSearch("剑来", "", 8); found {
		t.Fatal("empty cache must not answer a switch-source lookup")
	}

	manager.StreamSearch(context.Background(), "剑来", SearchOptions{Page: 1}, func(SearchEvent) {})

	hits, at, found := manager.FindInCachedSearch("剑来", "", 8)
	if !found {
		t.Fatal("expected the aggregated search snapshot to answer the lookup")
	}
	if len(hits) != 2 {
		t.Fatalf("expected both sources from the snapshot, got %+v", hits)
	}
	if at.IsZero() {
		t.Fatal("snapshot timestamp must be reported")
	}
	if hits[0].Book.Title != "剑来" {
		t.Fatalf("unexpected book: %+v", hits[0].Book)
	}

	// A different work, or a different author, must not borrow this result.
	if _, _, found := manager.FindInCachedSearch("雪中悍刀行", "", 8); found {
		t.Fatal("a different title must not match the snapshot")
	}
	if _, _, found := manager.FindInCachedSearch("剑来", "别人的笔名", 8); found {
		t.Fatal("a conflicting author must not match the snapshot")
	}
}

func TestCleanBookSummaryStripsMarkup(t *testing.T) {
	cases := map[string]string{
		`<p class="book-desc">  剑来&nbsp;烽火戏诸侯  </p>`:  "剑来 烽火戏诸侯",
		"<div><span>修仙</span>\n<span>升级</span></div>": "修仙 升级",
		"  纯文本简介  ":             "纯文本简介",
		"Tom &amp; Jerry":       "Tom & Jerry",
		"&lt;p&gt;转义&lt;/p&gt;": "转义",
		"":                      "",
	}
	for raw, want := range cases {
		if got := cleanBookSummary(raw); got != want {
			t.Errorf("cleanBookSummary(%q) = %q, want %q", raw, got, want)
		}
	}
}

func TestGroupMatchesUngroupedSentinel(t *testing.T) {
	cases := []struct {
		instanceGroup string
		filter        string
		want          bool
	}{
		{"", "", true},
		{"小说", "", true},
		{"", UngroupedFilter, true},
		{"   ", UngroupedFilter, true},
		{"小说", UngroupedFilter, false},
		{"小说", "小说", true},
		{"小说", "漫画", false},
		{"", "小说", false},
	}
	for _, c := range cases {
		if got := groupMatches(c.instanceGroup, c.filter); got != c.want {
			t.Errorf("groupMatches(%q,%q) = %v, want %v", c.instanceGroup, c.filter, got, c.want)
		}
	}
}
