package service

import (
	"archive/zip"
	"crypto/md5"
	"encoding/hex"
	"fmt"
	"html"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/nowen-reader/nowen-reader/internal/archive"
	"github.com/nowen-reader/nowen-reader/internal/store"
)

// ExportFormat 是单本导出的目标格式。
type ExportFormat string

const (
	ExportAuto     ExportFormat = "auto"
	ExportOriginal ExportFormat = "original"
	ExportCBZ      ExportFormat = "cbz"
	ExportEPUB     ExportFormat = "epub"
	ExportTXT      ExportFormat = "txt"
)

// ExportPlan 描述一次导出的产物。
// Temp 为 true 时，调用方发完文件必须调用 Cleanup 删除临时文件。
type ExportPlan struct {
	Path string
	Name string
	Kind ExportFormat
	Temp bool
}

// Cleanup 删除本次导出的临时文件。
func (p *ExportPlan) Cleanup() {
	if p != nil && p.Temp && p.Path != "" {
		_ = os.Remove(p.Path)
	}
}

// BuildComicExport 根据目标格式生成导出计划。
//
// auto 的规则：
//   - 图片目录 / zip / cbz → CBZ
//   - epub → 原文件
//   - txt → 现场生成 EPUB（保留章节）
//   - 其它（pdf/mobi/azw3 等）→ 原文件，避免不可靠的转换
func BuildComicExport(comicID, format string) (*ExportPlan, error) {
	comic, err := store.GetComicByID(comicID)
	if err != nil || comic == nil {
		return nil, fmt.Errorf("comic not found")
	}
	resolved, err := GlobalFileResolver.ResolveContentPath(comicID)
	if err != nil {
		return nil, err
	}

	title := sanitizeExportName(comic.Title)
	if title == "" {
		title = sanitizeExportName(strings.TrimSuffix(filepath.Base(resolved.AbsolutePath), filepath.Ext(resolved.AbsolutePath)))
	}
	if title == "" {
		title = "export"
	}

	want := ExportFormat(strings.ToLower(strings.TrimSpace(format)))
	if want == "" {
		want = ExportAuto
	}

	isDir := resolved.IsFolder || strings.HasSuffix(resolved.AbsolutePath, string(os.PathSeparator))
	if isDir {
		if want != ExportAuto && want != ExportOriginal && want != ExportCBZ {
			return nil, fmt.Errorf("图片目录只能导出为 CBZ")
		}
		path, err := buildCBZFromDir(resolved.AbsolutePath)
		if err != nil {
			return nil, err
		}
		return &ExportPlan{Path: path, Name: title + ".cbz", Kind: ExportCBZ, Temp: true}, nil
	}

	at := archive.DetectType(resolved.AbsolutePath)
	base := filepath.Base(resolved.AbsolutePath)

	switch want {
	case ExportOriginal:
		return &ExportPlan{Path: resolved.AbsolutePath, Name: base, Kind: ExportOriginal}, nil

	case ExportCBZ:
		if at != archive.TypeZip {
			return nil, fmt.Errorf("当前文件不是图片压缩包，无法导出 CBZ")
		}
		return &ExportPlan{Path: resolved.AbsolutePath, Name: title + ".cbz", Kind: ExportCBZ}, nil

	case ExportTXT:
		if at != archive.TypeTxt {
			return nil, fmt.Errorf("只有 TXT 书籍可以直接导出 TXT")
		}
		return &ExportPlan{Path: resolved.AbsolutePath, Name: title + ".txt", Kind: ExportTXT}, nil

	case ExportEPUB:
		if at == archive.TypeEpub {
			return &ExportPlan{Path: resolved.AbsolutePath, Name: title + ".epub", Kind: ExportEPUB}, nil
		}
		if at == archive.TypeTxt {
			path, err := buildEPUBFromTxt(resolved.AbsolutePath, epubMetaFromComic(comicID, comic, title))
			if err != nil {
				return nil, err
			}
			return &ExportPlan{Path: path, Name: title + ".epub", Kind: ExportEPUB, Temp: true}, nil
		}
		return nil, fmt.Errorf("该格式暂不支持转换为 EPUB，请使用原文件导出")
	}

	// auto
	if !archive.IsNovelType(at) {
		if at != archive.TypeZip {
			return nil, fmt.Errorf("暂不支持导出该格式：%s", filepath.Ext(base))
		}
		return &ExportPlan{Path: resolved.AbsolutePath, Name: title + ".cbz", Kind: ExportCBZ}, nil
	}
	switch at {
	case archive.TypeEpub:
		return &ExportPlan{Path: resolved.AbsolutePath, Name: title + ".epub", Kind: ExportEPUB}, nil
	case archive.TypeTxt:
		path, err := buildEPUBFromTxt(resolved.AbsolutePath, epubMetaFromComic(comicID, comic, title))
		if err != nil {
			return nil, err
		}
		return &ExportPlan{Path: path, Name: title + ".epub", Kind: ExportEPUB, Temp: true}, nil
	default:
		return &ExportPlan{Path: resolved.AbsolutePath, Name: base, Kind: ExportOriginal}, nil
	}
}

// epubMetaFromComic 把作品记录映射成 OPF 字段。
// 封面用缩略图（已有缓存或现场生成）：转换出来的 EPUB 里带封面，
// 导到别的阅读器不用再手动配图。
func epubMetaFromComic(comicID string, comic *store.ComicListItem, title string) epubMeta {
	meta := newEPUBMeta(title, comic.Author)
	meta.publisher = comic.Publisher
	meta.description = comic.Description
	if strings.TrimSpace(comic.Language) != "" {
		meta.language = comic.Language
	}
	if comic.Year != nil {
		meta.year = fmt.Sprintf("%d", *comic.Year)
	}
	for _, tag := range comic.Tags {
		meta.subjects = append(meta.subjects, tag.Name)
	}
	if data, _, _, err := GetComicThumbnail(comicID); err == nil && len(data) > 0 {
		meta.cover = data
	}
	return meta
}

// buildCBZFromDir 把图片目录打包成临时 CBZ。
func buildCBZFromDir(dir string) (string, error) {
	reader, err := archive.NewReader(strings.TrimRight(dir, "/\\") + string(os.PathSeparator))
	if err != nil {
		return "", fmt.Errorf("打开图片目录失败: %w", err)
	}
	defer reader.Close()

	tmp, err := os.CreateTemp("", "nowen-export-*.cbz")
	if err != nil {
		return "", err
	}
	path := tmp.Name()
	zw := zip.NewWriter(tmp)

	ok := true
	for _, entry := range reader.ListEntries() {
		if entry.IsDirectory {
			continue
		}
		data, readErr := reader.ExtractEntry(entry.Name)
		if readErr != nil {
			ok = false
			break
		}
		header := &zip.FileHeader{
			Name:     filepath.ToSlash(entry.Name),
			Method:   zip.Store, // 图片已是压缩格式，再 deflate 只费 CPU
			Modified: time.Now(),
		}
		writer, createErr := zw.CreateHeader(header)
		if createErr != nil {
			ok = false
			break
		}
		if _, writeErr := writer.Write(data); writeErr != nil {
			ok = false
			break
		}
	}

	closeErr := zw.Close()
	tmp.Close()
	if !ok || closeErr != nil {
		_ = os.Remove(path)
		if closeErr != nil {
			return "", closeErr
		}
		return "", fmt.Errorf("打包图片目录失败")
	}
	return path, nil
}

// epubChapter 是生成 EPUB 时的单章内容。
type epubChapter struct {
	title string
	body  string
}

// epubMeta 是写进 OPF 的元数据。字段留空时对应标签整条省略，
// 这样最小 EPUB（只有标题）和完整 EPUB 共用同一条生成路径。
type epubMeta struct {
	title       string
	author      string
	publisher   string
	description string
	language    string
	year        string
	subjects    []string
	cover       []byte
}

// newEPUBMeta 建一份默认中文的元数据，只填标题和作者。
func newEPUBMeta(title, author string) epubMeta {
	return epubMeta{title: title, author: author, language: "zh-CN"}
}

// epubCoverExtension 按文件头判断封面格式。EPUB 阅读器对 webp/avif 支持不一致，
// 只写 jpeg/png/gif，其它格式直接不带封面，避免整本书在某些阅读器里打不开。
func epubCoverExtension(data []byte) string {
	switch archive.ThumbnailMimeType(data) {
	case "image/jpeg":
		return ".jpg"
	case "image/png":
		return ".png"
	case "image/gif":
		return ".gif"
	}
	return ""
}

// epubCoverMimeType 把扩展名翻回 manifest 需要的 media-type。
func epubCoverMimeType(ext string) string {
	switch ext {
	case ".png":
		return "image/png"
	case ".gif":
		return "image/gif"
	default:
		return "image/jpeg"
	}
}

// epubSubjects 清洗标签：去空、去重、限量，避免标签特别多的作品把 OPF 撑爆。
func epubSubjects(subjects []string) []string {
	seen := make(map[string]bool, len(subjects))
	out := make([]string, 0, len(subjects))
	for _, subject := range subjects {
		trimmed := strings.TrimSpace(subject)
		if trimmed == "" || seen[trimmed] {
			continue
		}
		seen[trimmed] = true
		out = append(out, trimmed)
		if len(out) >= 20 {
			break
		}
	}
	return out
}

// buildEPUBFromTxt 把 TXT 按章节转成 EPUB（够用即可，不追求排版还原）。
func buildEPUBFromTxt(txtPath string, meta epubMeta) (string, error) {
	reader, err := archive.NewReader(txtPath)
	if err != nil {
		return "", fmt.Errorf("打开 TXT 失败: %w", err)
	}
	defer reader.Close()

	titles := archive.GetTxtChapterTitles(reader)
	var chapters []epubChapter
	if len(titles) > 0 {
		for index := range titles {
			content, chapterTitle, ok := archive.ExtractTxtChapterByIndex(reader, index)
			if !ok || strings.TrimSpace(content) == "" {
				continue
			}
			if strings.TrimSpace(chapterTitle) == "" {
				chapterTitle = fmt.Sprintf("第 %d 章", index+1)
			}
			chapters = append(chapters, epubChapter{chapterTitle, content})
		}
	}
	if len(chapters) == 0 {
		for _, entry := range reader.ListEntries() {
			if entry.IsDirectory {
				continue
			}
			data, readErr := reader.ExtractEntry(entry.Name)
			if readErr != nil {
				continue
			}
			chapters = append(chapters, epubChapter{"正文", string(data)})
		}
	}
	if len(chapters) == 0 {
		return "", fmt.Errorf("TXT 没有可导出的正文")
	}

	tmp, err := os.CreateTemp("", "nowen-export-*.epub")
	if err != nil {
		return "", err
	}
	path := tmp.Name()
	if err := writeEPUB(tmp, chapters, meta); err != nil {
		tmp.Close()
		_ = os.Remove(path)
		return "", err
	}
	if err := tmp.Close(); err != nil {
		_ = os.Remove(path)
		return "", err
	}
	return path, nil
}

// writeEPUB 生成 EPUB 3 文件（mimetype + container + OPF + NAV + NCX + 章节 + 封面）。
// OPF 里能填的元数据都填上，Calibre / Apple Books / KOReader 直接读得到，
// 不必等本项目的扫描器再补一遍。
func writeEPUB(out *os.File, chapters []epubChapter, meta epubMeta) error {
	zw := zip.NewWriter(out)

	// mimetype 必须是第一个条目且不压缩。
	header := &zip.FileHeader{Name: "mimetype", Method: zip.Store}
	header.SetModTime(time.Now())
	mimetype, err := zw.CreateHeader(header)
	if err != nil {
		return err
	}
	if _, err := mimetype.Write([]byte("application/epub+zip")); err != nil {
		return err
	}

	container := `<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>`
	if err := writeZipEntry(zw, "META-INF/container.xml", container); err != nil {
		return err
	}

	title := strings.TrimSpace(meta.title)
	if title == "" {
		title = "未命名作品"
	}
	language := strings.TrimSpace(meta.language)
	if language == "" {
		language = "zh-CN"
	}
	uid := epubUID(title)

	var manifest strings.Builder
	// 封面页要排在正文前面，所以单独一个 builder，最后拼在 spine 最前。
	var spineHead strings.Builder
	var spine strings.Builder
	var navItems strings.Builder
	var navPoints strings.Builder
	for i := range chapters {
		name := fmt.Sprintf("chapter-%04d.xhtml", i+1)
		manifest.WriteString(fmt.Sprintf(`    <item id="chap%d" href="%s" media-type="application/xhtml+xml"/>`+"\n", i+1, name))
		spine.WriteString(fmt.Sprintf(`    <itemref idref="chap%d"/>`+"\n", i+1))
		navItems.WriteString(fmt.Sprintf(`      <li><a href="%s">%s</a></li>`+"\n", name, xmlEscape(chapters[i].title)))
		navPoints.WriteString(fmt.Sprintf(`    <navPoint id="nav%d" playOrder="%d"><navLabel><text>%s</text></navLabel><content src="%s"/></navPoint>`+"\n",
			i+1, i+1, xmlEscape(chapters[i].title), name))
		doc := fmt.Sprintf(`<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" lang="%s">
<head><meta charset="utf-8"/><title>%s</title><link rel="stylesheet" type="text/css" href="style.css"/></head>
<body><h1>%s</h1>
%s
</body></html>`, xmlEscape(language), xmlEscape(chapters[i].title), xmlEscape(chapters[i].title), textToParagraphs(chapters[i].body))
		if err := writeZipEntry(zw, "OEBPS/"+name, doc); err != nil {
			return err
		}
	}

	// 封面单独一页放在正文最前：认 cover-image 的阅读器用它做书脊封面，
	// 不认的老阅读器也至少能在正文里看到一张图。
	coverMeta := ""
	if ext := epubCoverExtension(meta.cover); ext != "" {
		coverName := "cover" + ext
		header := &zip.FileHeader{Name: "OEBPS/" + coverName, Method: zip.Store}
		header.SetModTime(time.Now())
		writer, createErr := zw.CreateHeader(header)
		if createErr != nil {
			return createErr
		}
		if _, writeErr := writer.Write(meta.cover); writeErr != nil {
			return writeErr
		}
		coverPage := fmt.Sprintf(`<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" lang="%s">
<head><meta charset="utf-8"/><title>%s</title><link rel="stylesheet" type="text/css" href="style.css"/></head>
<body class="cover"><img src="%s" alt="%s"/></body>
</html>`, xmlEscape(language), xmlEscape(title), coverName, xmlEscape(title))
		if err := writeZipEntry(zw, "OEBPS/cover.xhtml", coverPage); err != nil {
			return err
		}
		manifest.WriteString(fmt.Sprintf(`    <item id="cover-image" href="%s" media-type="%s" properties="cover-image"/>`+"\n", coverName, epubCoverMimeType(ext)))
		manifest.WriteString(`    <item id="cover" href="cover.xhtml" media-type="application/xhtml+xml"/>` + "\n")
		spineHead.WriteString(`    <itemref idref="cover"/>` + "\n")
		coverMeta = `    <meta name="cover" content="cover-image"/>` + "\n"
	}

	// EPUB3 要求必须有 nav 文档，缺了 EPUBCheck 直接报错。
	nav := fmt.Sprintf(`<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" lang="%s">
<head><meta charset="utf-8"/><title>目录</title><link rel="stylesheet" type="text/css" href="style.css"/></head>
<body>
<nav epub:type="toc" id="toc">
  <h1>目录</h1>
  <ol>
%s  </ol>
</nav>
</body>
</html>`, xmlEscape(language), navItems.String())
	if err := writeZipEntry(zw, "OEBPS/nav.xhtml", nav); err != nil {
		return err
	}
	manifest.WriteString(`    <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>` + "\n")

	var metadata strings.Builder
	metadata.WriteString(fmt.Sprintf("    <dc:identifier id=\"bookid\">urn:uuid:%s</dc:identifier>\n", uid))
	metadata.WriteString(fmt.Sprintf("    <dc:title>%s</dc:title>\n", xmlEscape(title)))
	if author := strings.TrimSpace(meta.author); author != "" {
		metadata.WriteString(fmt.Sprintf("    <dc:creator id=\"creator\">%s</dc:creator>\n", xmlEscape(author)))
		metadata.WriteString("    <meta refines=\"#creator\" property=\"role\" scheme=\"marc:relators\">aut</meta>\n")
	}
	metadata.WriteString(fmt.Sprintf("    <dc:language>%s</dc:language>\n", xmlEscape(language)))
	if publisher := strings.TrimSpace(meta.publisher); publisher != "" {
		metadata.WriteString(fmt.Sprintf("    <dc:publisher>%s</dc:publisher>\n", xmlEscape(publisher)))
	}
	if description := strings.TrimSpace(meta.description); description != "" {
		metadata.WriteString(fmt.Sprintf("    <dc:description>%s</dc:description>\n", xmlEscape(description)))
	}
	if year := strings.TrimSpace(meta.year); year != "" {
		metadata.WriteString(fmt.Sprintf("    <dc:date>%s</dc:date>\n", xmlEscape(year)))
	}
	for _, subject := range epubSubjects(meta.subjects) {
		metadata.WriteString(fmt.Sprintf("    <dc:subject>%s</dc:subject>\n", xmlEscape(subject)))
	}
	metadata.WriteString(fmt.Sprintf("    <meta property=\"dcterms:modified\">%s</meta>\n", time.Now().UTC().Format("2006-01-02T15:04:05Z")))
	metadata.WriteString(coverMeta)

	opf := fmt.Sprintf(`<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="bookid" xml:lang="%s">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
%s  </metadata>
  <manifest>
    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
    <item id="css" href="style.css" media-type="text/css"/>
%s  </manifest>
  <spine toc="ncx">
%s%s  </spine>
</package>`, xmlEscape(language), metadata.String(), manifest.String(), spineHead.String(), spine.String())

	ncx := fmt.Sprintf(`<?xml version="1.0" encoding="UTF-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
  <head><meta name="dtb:uid" content="urn:uuid:%s"/></head>
  <docTitle><text>%s</text></docTitle>
  <navMap>
%s  </navMap>
</ncx>`, uid, xmlEscape(title), navPoints.String())

	if err := writeZipEntry(zw, "OEBPS/content.opf", opf); err != nil {
		return err
	}
	if err := writeZipEntry(zw, "OEBPS/toc.ncx", ncx); err != nil {
		return err
	}
	if err := writeZipEntry(zw, "OEBPS/style.css", "body{line-height:1.7;margin:1.2em;}h1{font-size:1.3em;margin:1em 0;}p{text-indent:2em;margin:0.6em 0;}body.cover{margin:0;padding:0;text-align:center;}body.cover img{max-width:100%;height:auto;}"); err != nil {
		return err
	}
	return zw.Close()
}

func writeZipEntry(zw *zip.Writer, name, content string) error {
	header := &zip.FileHeader{Name: name, Method: zip.Deflate}
	header.SetModTime(time.Now())
	writer, err := zw.CreateHeader(header)
	if err != nil {
		return err
	}
	_, err = writer.Write([]byte(content))
	return err
}

func epubUID(seed string) string {
	sum := md5.Sum([]byte(fmt.Sprintf("%s|%d", seed, time.Now().UnixNano())))
	raw := hex.EncodeToString(sum[:])
	return fmt.Sprintf("%s-%s-%s-%s-%s", raw[0:8], raw[8:12], raw[12:16], raw[16:20], raw[20:32])
}

func xmlEscape(s string) string {
	return html.EscapeString(s)
}

// textToParagraphs 把纯文本按空行/换行拆成段落，保留阅读节奏。
func textToParagraphs(text string) string {
	text = strings.ReplaceAll(text, "\r\n", "\n")
	text = strings.ReplaceAll(text, "\r", "\n")
	var builder strings.Builder
	for _, line := range strings.Split(text, "\n") {
		line = strings.TrimSpace(line)
		if line == "" {
			continue
		}
		builder.WriteString("<p>")
		builder.WriteString(html.EscapeString(line))
		builder.WriteString("</p>\n")
	}
	return builder.String()
}

// sanitizeExportName 生成安全的下载文件名（保留中文，去掉路径分隔符与控制字符）。
func sanitizeExportName(name string) string {
	name = strings.TrimSpace(name)
	replacer := strings.NewReplacer("/", "_", "\\", "_", ":", "_", "*", "_", "?", "_", "\"", "_", "<", "_", ">", "_", "|", "_", "\x00", "")
	name = replacer.Replace(name)
	if len([]rune(name)) > 120 {
		name = string([]rune(name)[:120])
	}
	return strings.Trim(name, " .")
}
