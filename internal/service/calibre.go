package service

import (
	"log"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"

	"github.com/nowen-reader/nowen-reader/internal/archive"
	"github.com/nowen-reader/nowen-reader/internal/config"
	"github.com/nowen-reader/nowen-reader/internal/model"
	"github.com/nowen-reader/nowen-reader/internal/store"
)

// Calibre 漫画库目录约定：
//
//	<根目录>/<作者>/<作品名>/漫画文件.cbz
//	                         /metadata.opf
//	                         /cover.jpg
//
// 本文件负责识别这种布局、读取 OPF 元数据，并为扫描器提供独立的遍历逻辑。

var calibreYearRe = regexp.MustCompile(`(?:^|\D)((?:19|20)\d{2})(?:\D|$)`)

// ShouldUseCalibreLayout 判断某个根目录是否按 Calibre 布局扫描。
// 只有显式选择 calibre 的库才使用 Calibre 遍历；标准库不自动识别。
func ShouldUseCalibreLayout(lib model.Library, root string) bool {
	return store.NormalizeLibraryLayout(lib.Layout) == "calibre"
}

// hasCalibreOPF 判断作品目录下是否存在 OPF 元数据。
//
// 这个函数在缩略图请求的热路径上（每次取封面都会走一遍），所以先用一次 Stat
// 命中最常见的 metadata.opf，避免为了判断存在性把整个目录列一遍——
// 在网络挂载的 Calibre 库上，一次 ReadDir 的开销远大于一次 Stat。
func hasCalibreOPF(workDir string) bool {
	if info, err := os.Stat(filepath.Join(workDir, "metadata.opf")); err == nil && !info.IsDir() {
		return true
	}
	entries, err := os.ReadDir(workDir)
	if err != nil {
		return false
	}
	for _, entry := range entries {
		if entry.IsDir() {
			continue
		}
		if strings.EqualFold(entry.Name(), "metadata.opf") || strings.EqualFold(filepath.Ext(entry.Name()), ".opf") {
			return true
		}
	}
	return false
}

// walkCalibreLibrary 按作者/作品两层目录扫描 Calibre 库。
// 与普通遍历不同，这里不折叠图片文件夹，避免把 cover.jpg 连同其它图片误判为一部漫画。
func walkCalibreLibrary(
	libraryID string,
	root string,
	ownership *LibraryOwnership,
	matcher *ScanExclusionMatcher,
	pathIdx *store.PathIDIndex,
) ([]diskFile, bool) {
	var files []diskFile
	scanComplete := true
	canonicalRoot := canonicalPath(root)

	resolveID := func(relPath string) string {
		if pathIdx != nil {
			return pathIdx.ResolvePathToID(libraryID, relPath)
		}
		return store.PathToID(libraryID, relPath)
	}
	isOwnedPath := func(path string, entry os.DirEntry) bool {
		if ownership == nil {
			return true
		}
		if entry != nil && entry.Type()&os.ModeSymlink != 0 {
			return ownership.IsOwnedBy(libraryID, path)
		}
		rel, err := filepath.Rel(root, path)
		if err != nil {
			return false
		}
		return ownership.isCanonicalPathOwnedBy(libraryID, filepath.Join(canonicalRoot, rel))
	}

	authors, err := os.ReadDir(root)
	if err != nil {
		return nil, false
	}

	for _, author := range authors {
		if !author.IsDir() || strings.HasPrefix(author.Name(), ".") {
			continue
		}
		authorPath := filepath.Join(root, author.Name())
		if matcher.matchesAbsolute(root, authorPath) || !isOwnedPath(authorPath, author) {
			continue
		}

		works, err := os.ReadDir(authorPath)
		if err != nil {
			scanComplete = false
			log.Printf("[calibre-scan] Cannot access %s: %v", authorPath, err)
			continue
		}

		for _, work := range works {
			if !work.IsDir() || strings.HasPrefix(work.Name(), ".") {
				continue
			}
			workPath := filepath.Join(authorPath, work.Name())
			if matcher.matchesAbsolute(root, workPath) || !isOwnedPath(workPath, work) {
				continue
			}

			entries, err := os.ReadDir(workPath)
			if err != nil {
				scanComplete = false
				log.Printf("[calibre-scan] Cannot access %s: %v", workPath, err)
				continue
			}

			meta := readCalibreOPFFromEntries(workPath, entries)
			contentCount := 0
			for _, entry := range entries {
				if entry.IsDir() || strings.HasPrefix(entry.Name(), ".") {
					continue
				}
				if config.IsSupportedFile(entry.Name()) {
					contentCount++
				}
			}

			for _, entry := range entries {
				name := entry.Name()
				if entry.IsDir() || strings.HasPrefix(name, ".") || !config.IsSupportedFile(name) {
					continue
				}
				fullPath := filepath.Join(workPath, name)
				if matcher.matchesAbsolute(root, fullPath) || !isOwnedPath(fullPath, entry) {
					continue
				}
				info, infoErr := entry.Info()
				if infoErr != nil {
					continue
				}
				relPath := filepath.ToSlash(filepath.Join(author.Name(), work.Name(), name))

				title := work.Name()
				if meta != nil && strings.TrimSpace(meta.Title) != "" {
					title = strings.TrimSpace(meta.Title)
				}
				if contentCount > 1 {
					title = title + " - " + store.FilenameToSmartTitle(name)
				}

				files = append(files, diskFile{
					ID:       resolveID(relPath),
					Filename: relPath,
					Title:    title,
					FileSize: info.Size(),
				})
			}
		}
	}

	return files, scanComplete
}

// calibreOPFCache 缓存已解析的 metadata.opf。
//
// 扫描器每 60 秒对所有书库做一次全量遍历，未改动的作品目录没必要反复读盘、
// 反复解析 XML。缓存键是 opf 的绝对路径，值带上 size/mtime，文件一变就失效。
type calibreOPFCacheEntry struct {
	size  int64
	mtime int64
	meta  *archive.EpubOPFMetadata
}

var (
	calibreOPFCacheMu sync.Mutex
	calibreOPFCache   = make(map[string]calibreOPFCacheEntry)
)

// calibreOPFCacheLimit 只是兜底：超过后整体丢弃，避免超大库长期占内存。
const calibreOPFCacheLimit = 20000

func readCalibreOPF(workDir string) *archive.EpubOPFMetadata {
	entries, err := os.ReadDir(workDir)
	if err != nil {
		return nil
	}
	return readCalibreOPFFromEntries(workDir, entries)
}

// readCalibreOPFFromEntries 复用调用方已经列出的目录条目，省掉一次 ReadDir。
// walkCalibreLibrary 为了拿到文件大小本来就列过目录，此前这里又列了一遍。
func readCalibreOPFFromEntries(workDir string, entries []os.DirEntry) *archive.EpubOPFMetadata {
	for _, entry := range entries {
		if entry.IsDir() || !strings.EqualFold(filepath.Ext(entry.Name()), ".opf") {
			continue
		}
		info, infoErr := entry.Info()
		if infoErr != nil {
			continue
		}
		path := filepath.Join(workDir, entry.Name())
		size, mtime := info.Size(), info.ModTime().UnixNano()

		calibreOPFCacheMu.Lock()
		cached, hit := calibreOPFCache[path]
		calibreOPFCacheMu.Unlock()
		if hit && cached.size == size && cached.mtime == mtime {
			return cached.meta
		}

		data, err := os.ReadFile(path)
		if err != nil {
			continue
		}
		meta, parseErr := archive.ParseOPFMetadata(data)
		if parseErr != nil || meta == nil {
			continue
		}

		calibreOPFCacheMu.Lock()
		if len(calibreOPFCache) >= calibreOPFCacheLimit {
			calibreOPFCache = make(map[string]calibreOPFCacheEntry, calibreOPFCacheLimit)
		}
		calibreOPFCache[path] = calibreOPFCacheEntry{size: size, mtime: mtime, meta: meta}
		calibreOPFCacheMu.Unlock()
		return meta
	}
	return nil
}

// ReadCalibreMetadata 从漫画文件同目录的 metadata.opf 读取元数据。
// 仅在 Calibre 布局中使用；普通漫画包仍走内嵌 ComicInfo.xml。
func ReadCalibreMetadata(absPath string) *ComicMetadata {
	meta := readCalibreOPF(filepath.Dir(absPath))
	if meta == nil {
		return nil
	}
	result := &ComicMetadata{
		Title:       strings.TrimSpace(meta.Title),
		Author:      strings.TrimSpace(meta.Author),
		Publisher:   strings.TrimSpace(meta.Publisher),
		Description: strings.TrimSpace(meta.Description),
		Language:    strings.TrimSpace(meta.Language),
		Genre:       strings.TrimSpace(meta.Genre),
		Source:      "calibre_opf",
	}
	if match := calibreYearRe.FindStringSubmatch(meta.Date); len(match) > 1 {
		if year, err := strconv.Atoi(match[1]); err == nil {
			result.Year = &year
		}
	}
	return result
}

// ResolveImportMetadata 决定入库时使用哪一份本地元数据。
//
// 规则：
//   - 作品目录有 metadata.opf 时，opf 优先；
//   - 没有 opf（或 opf 解析失败）时，完全使用漫画内部元数据（epub 的 OPF / 包内 ComicInfo.xml）；
//   - opf 存在但个别字段为空时，用内部元数据把空字段补齐，已填字段不动。
//
// 返回值 withOPF 表示是否命中 opf：调用方据此决定标题能否直接覆盖
// （Calibre 同一作品目录多文件时标题已拼过卷名，不能被 opf 标题整段覆盖）。
func ResolveImportMetadata(absPath string) (meta *ComicMetadata, withOPF bool) {
	opf := ReadCalibreMetadata(absPath)
	if opf == nil {
		return ReadEmbeddedMetadata(absPath), false
	}
	if embedded := ReadEmbeddedMetadata(absPath); embedded != nil {
		fillMissingMetadataFields(opf, embedded)
	}
	return opf, true
}

// fillMissingMetadataFields 只补空字段，已有值保持 opf 的。
// 标题不参与补齐：标题语义由扫描器控制（作品名 + 卷名），避免多文件作品标题被打平。
func fillMissingMetadataFields(dst, src *ComicMetadata) {
	if dst == nil || src == nil {
		return
	}
	fill := func(to *string, from string) {
		if strings.TrimSpace(*to) == "" {
			*to = strings.TrimSpace(from)
		}
	}
	fill(&dst.Author, src.Author)
	fill(&dst.Publisher, src.Publisher)
	fill(&dst.Description, src.Description)
	fill(&dst.Language, src.Language)
	fill(&dst.Genre, src.Genre)
	if dst.Year == nil && src.Year != nil && *src.Year > 0 {
		year := *src.Year
		dst.Year = &year
	}
}

// FindCalibreCover 返回漫画文件同目录下的 Calibre 封面文件。
// 要求同目录存在 .opf 元数据文件，避免普通漫画目录误用相邻的 cover.jpg。
func FindCalibreCover(absPath string) string {
	dir := filepath.Dir(absPath)
	if !hasCalibreOPF(dir) {
		return ""
	}
	return findCoverInDir(dir)
}

func findCoverInDir(dir string) string {
	for _, name := range []string{"cover.jpg", "cover.jpeg", "cover.png"} {
		candidate := filepath.Join(dir, name)
		if info, err := os.Stat(candidate); err == nil && !info.IsDir() && info.Size() > 0 {
			return candidate
		}
	}
	entries, err := os.ReadDir(dir)
	if err != nil {
		return ""
	}
	for _, entry := range entries {
		if entry.IsDir() {
			continue
		}
		lower := strings.ToLower(entry.Name())
		if lower != "cover.jpg" && lower != "cover.jpeg" && lower != "cover.png" {
			continue
		}
		if info, err := entry.Info(); err == nil && info.Size() > 0 {
			return filepath.Join(dir, entry.Name())
		}
	}
	return ""
}
