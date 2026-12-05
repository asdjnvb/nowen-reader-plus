package service

import (
	"math"
	"sort"
	"strings"
	"unicode"
)

// ============================================================
// 标题匹配度评分与置信度判定
// ============================================================

const (
	// MatchScoreAutoApply 批量刮削允许自动写入的最低置信度。
	// 低于该分数的结果一律不写库，改为进「待确认」清单由人工挑选。
	MatchScoreAutoApply = 85

	// MatchScoreDiscard 低于该分数的候选视为完全不相关，直接丢弃。
	MatchScoreDiscard = 40

	// matchAmbiguityTitleSim 两个高分候选的标题相似度低于该值时，
	// 说明它们指向不同作品，批量刮削不做猜测。
	matchAmbiguityTitleSim = 0.6

	// maxReviewCandidates 送进「待确认」清单的候选条数上限。
	maxReviewCandidates = 5
)

// normalizeForMatch 把标题压成便于比较的规范形式：小写、去掉空白与常见分隔符，
// 让「One Piece」「one-piece」「ONEPIECE」等价。中文标题没有空格分词，
// 去掉空白也能避免「夏天，乡下」这类带空格的写法被误判成两个词。
func normalizeForMatch(s string) string {
	s = strings.ToLower(strings.TrimSpace(s))
	var b strings.Builder
	for _, r := range s {
		if unicode.IsSpace(r) {
			continue
		}
		switch r {
		case '-', '_', '.', '~', '·', '・', ':', '：', ',', '，', '/', '\\', '|':
			continue
		}
		b.WriteRune(r)
	}
	return b.String()
}

// bigramDice 计算两个字符串的字符二元组 Dice 系数（0~1）。
// 中日文标题没有空格分词，按词覆盖率几乎恒等于 0 或 1，
// 按字符二元组比较才贴近真实相似度。
func bigramDice(a, b []rune) float64 {
	if len(a) < 2 || len(b) < 2 {
		return 0
	}
	counts := make(map[string]int, len(a))
	for i := 0; i < len(a)-1; i++ {
		counts[string(a[i:i+2])]++
	}
	inter := 0
	for i := 0; i < len(b)-1; i++ {
		key := string(b[i : i+2])
		if counts[key] > 0 {
			counts[key]--
			inter++
		}
	}
	return 2 * float64(inter) / float64(len(a)-1+len(b)-1)
}

// MatchScore 返回查询词与候选标题的匹配度（0~100）。
//
// 分档：
//   - 100  完全一致（规范化后）
//   - 85~95 查询是标题的子串，且占标题长度 60% 以上
//   - 60~75 查询只是标题的一小段（「火影」命中「火影忍者疾风传」）
//   - 70~85 标题是查询的子串（查询里带了副标题、作者等额外信息）
//   - 0~90  其余情况按字符二元组相似度折算
//
// 只有 ≥ MatchScoreAutoApply 的结果才允许批量刮削自动写入。
func MatchScore(query, title string) int {
	q := normalizeForMatch(CleanTitle(query))
	t := normalizeForMatch(CleanTitle(title))
	if q == "" || t == "" {
		return 0
	}
	if q == t {
		return 100
	}
	qr, tr := []rune(q), []rune(t)

	if strings.Contains(t, q) {
		// 查询是标题的子串：占标题越长越可信。
		ratio := float64(len(qr)) / float64(len(tr))
		if ratio >= 0.6 {
			return 85 + int(math.Round(10*ratio))
		}
		// 只占一小段时不足以自动采信，交给人工确认。
		return 60 + int(math.Round(15*ratio))
	}
	if strings.Contains(q, t) {
		// 标题是查询的子串：查询里带了多余信息。
		ratio := float64(len(tr)) / float64(len(qr))
		return 70 + int(math.Round(15*ratio))
	}
	return int(math.Round(bigramDice(qr, tr) * 90))
}

// MatchDecision 描述一次候选挑选的结论。
type MatchDecision struct {
	Best       ComicMetadata   // 分数最高的候选
	Score      int             // 最高分
	Confidence string          // "high" 可直接采用 | "low" 需人工确认 | "none" 没有相关结果
	Reason     string          // low / none 时的原因代码
	Candidates []ComicMetadata // 供人工确认的候选（按分数降序）
}

// PickBestMatch 在候选结果里挑出最可信的一条，并判断能否直接采用。
// 判定从严：分数不够、或者同时存在指向另一部作品的高分候选时，一律不自动采用。
func PickBestMatch(query string, results []ComicMetadata) MatchDecision {
	decision := MatchDecision{Confidence: "none", Reason: ReasonNoResults}
	if len(results) == 0 {
		return decision
	}

	type scored struct {
		meta  ComicMetadata
		score int
	}
	list := make([]scored, 0, len(results))
	for _, m := range results {
		if strings.TrimSpace(m.Title) == "" {
			continue
		}
		list = append(list, scored{meta: m, score: MatchScore(query, m.Title)})
	}
	if len(list) == 0 {
		return decision
	}
	sort.SliceStable(list, func(i, j int) bool { return list[i].score > list[j].score })

	decision.Best = list[0].meta
	decision.Score = list[0].score

	// 全部低于丢弃线：等于没搜到，不往人工确认清单里添乱。
	if list[0].score < MatchScoreDiscard {
		return decision
	}

	for i := 0; i < len(list) && i < maxReviewCandidates; i++ {
		decision.Candidates = append(decision.Candidates, list[i].meta)
	}

	if list[0].score < MatchScoreAutoApply {
		decision.Confidence = "low"
		decision.Reason = ReasonLowConfidence
		return decision
	}

	// 最高分够高，但还有另一部同样高分、标题却明显不同的作品：不做猜测。
	bestNorm := normalizeForMatch(CleanTitle(list[0].meta.Title))
	for i := 1; i < len(list); i++ {
		if list[i].score < MatchScoreAutoApply {
			break
		}
		other := normalizeForMatch(CleanTitle(list[i].meta.Title))
		if other == "" || other == bestNorm {
			continue
		}
		if bigramDice([]rune(bestNorm), []rune(other)) < matchAmbiguityTitleSim {
			decision.Confidence = "low"
			decision.Reason = ReasonAmbiguous
			return decision
		}
	}

	decision.Confidence = "high"
	decision.Reason = ""
	return decision
}

// ScoredMetadata 是带匹配度的搜索结果。
// 嵌入 ComicMetadata 后 JSON 仍保持原有平铺字段，只新增 score，
// 因此老的前端消费方不会被打断。
type ScoredMetadata struct {
	ComicMetadata
	Score int `json:"score"`
}

// ScoreResults 给搜索结果标上与查询词的匹配度，供前端展示可信程度。
// 不改变原有排序，只是把分数带出去。
func ScoreResults(query string, results []ComicMetadata) []ScoredMetadata {
	out := make([]ScoredMetadata, 0, len(results))
	for _, m := range results {
		out = append(out, ScoredMetadata{ComicMetadata: m, Score: MatchScore(query, m.Title)})
	}
	return out
}

// sortByRelevance 按标题与搜索关键词的匹配度排序，最相关的排在最前面。
func sortByRelevance(results []ComicMetadata, query string) {
	if len(results) <= 1 {
		return
	}
	scores := make([]int, len(results))
	for i, m := range results {
		scores[i] = MatchScore(query, m.Title)
	}
	order := make([]int, len(results))
	for i := range order {
		order[i] = i
	}
	sort.SliceStable(order, func(i, j int) bool { return scores[order[i]] > scores[order[j]] })
	sorted := make([]ComicMetadata, len(results))
	for i, idx := range order {
		sorted[i] = results[idx]
	}
	copy(results, sorted)
}

// ============================================================
// ComicInfo.xml parsing
// ============================================================

// ParseComicInfoXML parses ComicInfo.xml content into metadata.
