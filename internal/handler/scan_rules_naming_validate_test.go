package handler

import (
	"strings"
	"testing"

	"github.com/nowen-reader/nowen-reader/internal/config"
)

// 非法正则必须在保存接口就被拦下：一旦入库，跑命名规则时整库书名会被写坏。
func TestValidateNamingRegex(t *testing.T) {
	cases := []struct {
		name      string
		naming    *config.NamingRuleConfig
		wantError string // 期望错误信息里的关键词，空表示应当通过
	}{
		{
			name:   "nil naming passes",
			naming: nil,
		},
		{
			name:   "empty patterns pass",
			naming: &config.NamingRuleConfig{},
		},
		{
			name:   "default template passes",
			naming: &config.NamingRuleConfig{StripPrefixRegex: config.DefaultNamingStripPrefixRegex, StripSuffixRegex: config.DefaultNamingStripSuffixRegex},
		},
		{
			name:      "unbalanced bracket in prefix",
			naming:    &config.NamingRuleConfig{StripPrefixRegex: `[`},
			wantError: "前缀正则",
		},
		{
			name:      "unbalanced bracket in suffix",
			naming:    &config.NamingRuleConfig{StripPrefixRegex: `^ok`, StripSuffixRegex: `(abc`},
			wantError: "后缀正则",
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got := validateNamingRegex(tc.naming)
			if tc.wantError == "" {
				if got != "" {
					t.Fatalf("want pass, got error %q", got)
				}
				return
			}
			if !strings.Contains(got, tc.wantError) {
				t.Fatalf("error = %q, want contains %q", got, tc.wantError)
			}
		})
	}
}
