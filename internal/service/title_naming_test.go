package service

import (
	"testing"

	"github.com/nowen-reader/nowen-reader/internal/config"
	"github.com/nowen-reader/nowen-reader/internal/model"
	"github.com/nowen-reader/nowen-reader/internal/store"
)

func TestCleanTitleByNamingRule(t *testing.T) {
	cases := []struct {
		name     string
		filename string
		rule     *model.LibraryNamingRule
		want     string
	}{
		{
			name:     "doujinshi sample",
			filename: "upload/[にゅう工房 (アサオミ志群)] 女の子吸引體質になったおじさんEX～おじさんが防犯ブザーを持つべき～ [中國翻譯] [無修正].cbz",
			rule: &model.LibraryNamingRule{
				Enabled:          true,
				StripPrefixRegex: `^\[[^\]]*\]\s*`,
				StripSuffixRegex: `\s*\[[^\]]+\].*$`,
			},
			want: "女の子吸引體質になったおじさんEX～おじさんが防犯ブザーを持つべき～",
		},
		{
			name:     "windows path and fullwidth brackets",
			filename: "C:\\lib\\【作者】作品名【漢化】.zip",
			rule: &model.LibraryNamingRule{
				Enabled:          true,
				StripPrefixRegex: `^【[^】]*】\s*`,
				StripSuffixRegex: `\s*【[^】]+】$`,
			},
			want: "作品名",
		},
		{
			name:     "disabled rule returns empty",
			filename: "[作者]作品.cbz",
			rule:     &model.LibraryNamingRule{Enabled: false, StripPrefixRegex: `^\[[^\]]*\]\s*`},
			want:     "",
		},
		{
			name:     "nil rule returns empty",
			filename: "[作者]作品.cbz",
			rule:     nil,
			want:     "",
		},
		{
			// 非法正则改为整本跳过：绝不能拿"没清洗的原串"去改名。
			name:     "invalid regex skips instead of using raw name",
			filename: "[作者]作品.cbz",
			rule: &model.LibraryNamingRule{
				Enabled:          true,
				StripPrefixRegex: `[`,
			},
			want: "",
		},
		{
			name:     "empty result returns empty",
			filename: "[作者].cbz",
			rule: &model.LibraryNamingRule{
				Enabled:          true,
				StripPrefixRegex: `^\[[^\]]*\]\s*`,
			},
			want: "",
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got := CleanTitleByNamingRule(tc.filename, tc.rule)
			if got != tc.want {
				t.Errorf("CleanTitleByNamingRule(%q) = %q, want %q", tc.filename, got, tc.want)
			}
		})
	}
}

func TestEffectiveNamingRule(t *testing.T) {
	lib := &model.LibraryNamingRule{
		Enabled:          true,
		StripPrefixRegex: `legacy-prefix`,
		StripSuffixRegex: `legacy-suffix`,
		TranslateTitle:   true,
	}
	global := &config.NamingRuleConfig{
		Enabled:          true,
		StripPrefixRegex: `global-prefix`,
		StripSuffixRegex: `global-suffix`,
		TranslateTitle:   false,
	}

	rule := effectiveNamingRule(lib, global)
	if rule == nil {
		t.Fatal("effective rule should not be nil")
	}
	if rule.StripPrefixRegex != global.StripPrefixRegex || rule.StripSuffixRegex != global.StripSuffixRegex {
		t.Errorf("global regex not applied: %+v", rule)
	}
	if rule.TranslateTitle {
		t.Error("global translate=false should override legacy library translate=true")
	}

	if got := effectiveNamingRule(&model.LibraryNamingRule{Enabled: false}, global); got != nil {
		t.Errorf("disabled library should be skipped, got %+v", got)
	}
	if got := effectiveNamingRule(lib, &config.NamingRuleConfig{Enabled: false}); got != nil {
		t.Errorf("disabled global rule should be skipped, got %+v", got)
	}

	fallback := effectiveNamingRule(lib, &config.NamingRuleConfig{Enabled: true})
	if fallback == nil || fallback.StripPrefixRegex != `legacy-prefix` || fallback.StripSuffixRegex != `legacy-suffix` {
		t.Errorf("empty global regex should fall back to library legacy regex, got %+v", fallback)
	}

	// 用户保存过配置后清空正则 = 主动不清洗，不能再回退历史值。
	cleared := effectiveNamingRule(lib, &config.NamingRuleConfig{Enabled: true, Configured: true})
	if cleared == nil || cleared.StripPrefixRegex != "" || cleared.StripSuffixRegex != "" {
		t.Errorf("cleared global regex must not fall back, got %+v", cleared)
	}
}

func TestTranslateTitleToChinese_AlreadyChinese(t *testing.T) {
	// 已是中文时不触发任何引擎，原样返回（避免因 skipSameLanguage 关闭而"中译中"）。
	in := "海贼王"
	if got := TranslateTitleToChinese(in); got != in {
		t.Errorf("TranslateTitleToChinese(%q) = %q, want unchanged", in, got)
	}
}

func TestRunNamingRuleAction_RenamesPersisted(t *testing.T) {
	setupTestDB(t)
	db := store.DB()
	exec := func(q string, args ...interface{}) {
		t.Helper()
		if _, err := db.Exec(q, args...); err != nil {
			t.Fatal(err)
		}
	}

	exec(`INSERT INTO "Library" ("id","name","type","rootPath","enabled") VALUES
		('lib-naming','测试库','comic','/tmp/naming',1)`)
	exec(`INSERT INTO "Comic" ("id","filename","title","libraryId","relativePath","pageCount") VALUES
		('cn1','[作者 (社团)] 作品ABC [漢化] [無修正].cbz','[作者 (社团)] 作品ABC [漢化] [無修正]','lib-naming','x/[作者 (社团)] 作品ABC [漢化] [無修正].cbz',10)`)

	rule := &model.LibraryNamingRule{
		Enabled:          true,
		StripPrefixRegex: `^\[[^\]]*\]\s*`,
		StripSuffixRegex: `\s*\[[^\]]+\].*$`,
		TranslateTitle:   false,
	}
	if err := store.SetLibraryNamingRule("lib-naming", rule); err != nil {
		t.Fatal(err)
	}

	naming := &config.NamingRuleConfig{
		Enabled:          true,
		StripPrefixRegex: `^\[[^\]]*\]\s*`,
		StripSuffixRegex: `\s*\[[^\]]+\].*$`,
		Configured:       true,
	}
	renamed, skipped, failed := runNamingRuleAction("batch-test", []string{"cn1"}, naming, false)
	if renamed != 1 || skipped != 0 || failed != 0 {
		t.Fatalf("runNamingRuleAction = (%d,%d,%d), want (1,0,0)", renamed, skipped, failed)
	}

	var title string
	if err := db.QueryRow(`SELECT "title" FROM "Comic" WHERE "id" = 'cn1'`).Scan(&title); err != nil {
		t.Fatal(err)
	}
	if title != "作品ABC" {
		t.Errorf("persisted title = %q, want %q", title, "作品ABC")
	}
}

func TestRunNamingRuleAction_UsesMetadataTitle(t *testing.T) {
	setupTestDB(t)
	db := store.DB()
	exec := func(q string, args ...interface{}) {
		t.Helper()
		if _, err := db.Exec(q, args...); err != nil {
			t.Fatal(err)
		}
	}

	exec(`INSERT INTO "Library" ("id","name","type","rootPath","enabled") VALUES
		('lib-naming','测试库','comic','/tmp/naming',1)`)
	// 有元数据：以元数据标题为输入，且标题里的 Vol.2.5 不应被当成扩展名截掉
	exec(`INSERT INTO "Comic" ("id","filename","title","libraryId","relativePath","pageCount","metadataSource") VALUES
		('cn-meta','[社团A] 文件名标题.cbz','[愛上陸] 作品名 Vol.2.5 [漢化] [無修正]','lib-naming','x/[社团A] 文件名标题.cbz',10,'comicinfo')`)
	// 无元数据：仍从文件名派生
	exec(`INSERT INTO "Comic" ("id","filename","title","libraryId","relativePath","pageCount","metadataSource") VALUES
		('cn-plain','[社团B] 文件名派生 [漢化].cbz','旧标题','lib-naming','x/[社团B] 文件名派生 [漢化].cbz',10,'')`)
	// 有元数据且已干净：幂等跳过
	exec(`INSERT INTO "Comic" ("id","filename","title","libraryId","relativePath","pageCount","metadataSource") VALUES
		('cn-clean','whatever.cbz','已经是干净标题','lib-naming','x/whatever.cbz',10,'bika')`)

	rule := &model.LibraryNamingRule{
		Enabled:          true,
		StripPrefixRegex: `^\[[^\]]*\]\s*`,
		StripSuffixRegex: `\s*\[[^\]]+\].*$`,
	}
	if err := store.SetLibraryNamingRule("lib-naming", rule); err != nil {
		t.Fatal(err)
	}
	naming := &config.NamingRuleConfig{
		Enabled:          true,
		StripPrefixRegex: `^\[[^\]]*\]\s*`,
		StripSuffixRegex: `\s*\[[^\]]+\].*$`,
		Configured:       true,
	}
	renamed, skipped, failed := runNamingRuleAction("batch-meta", []string{"cn-meta", "cn-plain", "cn-clean"}, naming, false)
	if renamed != 2 || skipped != 1 || failed != 0 {
		t.Fatalf("runNamingRuleAction = (%d,%d,%d), want (2,1,0)", renamed, skipped, failed)
	}

	want := map[string]string{
		"cn-meta":  "作品名 Vol.2.5",
		"cn-plain": "文件名派生",
		"cn-clean": "已经是干净标题",
	}
	for id, expected := range want {
		var got string
		if err := db.QueryRow(`SELECT "title" FROM "Comic" WHERE "id" = ?`, id).Scan(&got); err != nil {
			t.Fatal(err)
		}
		if got != expected {
			t.Errorf("%s title = %q, want %q", id, got, expected)
		}
	}
}
