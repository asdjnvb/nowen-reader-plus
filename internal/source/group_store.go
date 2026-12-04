package source

import (
	"encoding/json"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"

	"github.com/nowen-reader/nowen-reader/internal/config"
)

// 分组本身没有表：一个分组之所以存在，是因为有书源挂在它下面。于是「新建
// 一个空分组」没法表达。这里给用户显式建出来的分组留一份名单，列表接口把
// 它并进结果，删除分组时再把成员解绑。
var (
	groupMu   sync.Mutex
	extraSet  map[string]bool
	extraPath string
)

// groupsPathLocked resolves the storage file. Callers already hold groupMu —
// going through SourceGroupsPath() here would deadlock, because it locks too.
func groupsPathLocked() string {
	if extraPath == "" {
		extraPath = filepath.Join(config.DataDir(), "source-groups.json")
	}
	return extraPath
}

// SourceGroupsPath returns the JSON file holding user-created empty groups.
func SourceGroupsPath() string {
	groupMu.Lock()
	defer groupMu.Unlock()
	return groupsPathLocked()
}

// SetSourceGroupsPath overrides the storage path (tests only).
func SetSourceGroupsPath(path string) {
	groupMu.Lock()
	defer groupMu.Unlock()
	extraPath = path
	extraSet = nil
}

func loadExtraGroupsLocked() error {
	if extraSet != nil {
		return nil
	}
	extraSet = map[string]bool{}
	data, err := os.ReadFile(groupsPathLocked())
	if err != nil {
		if os.IsNotExist(err) {
			return nil
		}
		return err
	}
	var names []string
	if err := json.Unmarshal(data, &names); err != nil {
		// 文件坏了不该让整个书源页面打不开，按「没有自定义分组」处理。
		return nil
	}
	for _, name := range names {
		if value := strings.TrimSpace(name); value != "" {
			extraSet[value] = true
		}
	}
	return nil
}

func saveExtraGroupsLocked() error {
	names := make([]string, 0, len(extraSet))
	for name := range extraSet {
		names = append(names, name)
	}
	sort.Strings(names)
	data, err := json.MarshalIndent(names, "", "  ")
	if err != nil {
		return err
	}
	path := groupsPathLocked()
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, data, 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}

// ListDeclaredGroups returns the groups the user created by hand, sorted.
func ListDeclaredGroups() []string {
	groupMu.Lock()
	defer groupMu.Unlock()
	if err := loadExtraGroupsLocked(); err != nil {
		return nil
	}
	names := make([]string, 0, len(extraSet))
	for name := range extraSet {
		names = append(names, name)
	}
	sort.Strings(names)
	return names
}

// AddDeclaredGroup records a group name so it shows up before it has members.
func AddDeclaredGroup(name string) error {
	name = strings.TrimSpace(name)
	if name == "" {
		return nil
	}
	groupMu.Lock()
	defer groupMu.Unlock()
	if err := loadExtraGroupsLocked(); err != nil {
		return err
	}
	if extraSet[name] {
		return nil
	}
	extraSet[name] = true
	return saveExtraGroupsLocked()
}

// RemoveDeclaredGroup forgets a group name.
func RemoveDeclaredGroup(name string) error {
	name = strings.TrimSpace(name)
	if name == "" {
		return nil
	}
	groupMu.Lock()
	defer groupMu.Unlock()
	if err := loadExtraGroupsLocked(); err != nil {
		return err
	}
	if !extraSet[name] {
		return nil
	}
	delete(extraSet, name)
	return saveExtraGroupsLocked()
}
