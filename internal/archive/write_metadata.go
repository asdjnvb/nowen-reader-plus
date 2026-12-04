package archive

import (
	"archive/zip"
	"encoding/xml"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"time"
)

// ============================================================
// 元数据反向写入原文件（zip/cbz 的 ComicInfo.xml、epub 的 OPF）
// ============================================================

// ComicInfoWrite 是写回 ComicInfo.xml 的字段集合。
// 空字符串 / 0 表示该字段不写入（保留原文件里的值）。
type ComicInfoWrite struct {
	Title       string
	Writer      string
	Publisher   string
	Summary     string
	LanguageISO string
	Genre       string
	Year        int
	PageCount   int
}

// WriteComicInfoXML 把元数据写入 zip/cbz 归档里的 ComicInfo.xml。
// 归档里已有 ComicInfo.xml 时只替换其中已知字段，保留 Series / Number / Manga 等其它字段。
func WriteComicInfoXML(archivePath string, meta ComicInfoWrite) error {
	r, err := zip.OpenReader(archivePath)
	if err != nil {
		return fmt.Errorf("打开归档失败: %w", err)
	}

	entryName := ""
	existing := ""
	for _, f := range r.File {
		lower := strings.ToLower(f.Name)
		if lower == "comicinfo.xml" || strings.HasSuffix(lower, "/comicinfo.xml") {
			entryName = f.Name
			if data, err := readZipEntry(f); err == nil {
				existing = string(data)
			}
			break
		}
	}
	r.Close()

	content := buildComicInfoXML(existing, meta)
	target := entryName
	if target == "" {
		target = "ComicInfo.xml"
	}
	return rewriteZip(archivePath, map[string][]byte{target: []byte(content)}, []zipAppendEntry{})
}

// WriteEpubOPFMetadata 更新 epub 里 OPF 的元数据，保留其它 manifest / spine / 未知标签。
func WriteEpubOPFMetadata(archivePath string, meta EpubOPFMetadata) error {
	r, err := zip.OpenReader(archivePath)
	if err != nil {
		return fmt.Errorf("打开 epub 失败: %w", err)
	}

	opfPath, opfContent, err := locateOPFFromZip(r)
	r.Close()
	if err != nil {
		return err
	}

	fields := []xmlField{
		{Tag: "dc:title", Value: meta.Title},
		{Tag: "dc:creator", Value: meta.Author},
		{Tag: "dc:publisher", Value: meta.Publisher},
		{Tag: "dc:description", Value: meta.Description},
		{Tag: "dc:language", Value: meta.Language},
		{Tag: "dc:date", Value: meta.Date},
		{Tag: "dc:subject", Value: meta.Genre},
	}
	updated := patchXMLFields(opfContent, fields, "</metadata>")

	return rewriteZip(archivePath, map[string][]byte{opfPath: []byte(updated)}, []zipAppendEntry{})
}

// ============================================================
// 内部实现
// ============================================================

type zipAppendEntry struct {
	Name string
	Data []byte
}

type xmlField struct {
	Tag   string
	Value string
}

// buildComicInfoXML 在已有内容上打补丁；没有则生成一份新的 ComicInfo.xml。
func buildComicInfoXML(existing string, meta ComicInfoWrite) string {
	fields := []xmlField{
		{Tag: "Title", Value: meta.Title},
		{Tag: "Writer", Value: meta.Writer},
		{Tag: "Publisher", Value: meta.Publisher},
		{Tag: "Summary", Value: meta.Summary},
		{Tag: "LanguageISO", Value: meta.LanguageISO},
		{Tag: "Genre", Value: meta.Genre},
	}
	if meta.Year > 0 {
		fields = append(fields, xmlField{Tag: "Year", Value: fmt.Sprintf("%d", meta.Year)})
	}
	if meta.PageCount > 0 {
		fields = append(fields, xmlField{Tag: "PageCount", Value: fmt.Sprintf("%d", meta.PageCount)})
	}

	trimmed := strings.TrimSpace(existing)
	if trimmed == "" {
		var b strings.Builder
		b.WriteString("<?xml version=\"1.0\" encoding=\"utf-8\"?>\n")
		b.WriteString("<ComicInfo xmlns:xsi=\"http://www.w3.org/2001/XMLSchema-instance\" xmlns:xsd=\"http://www.w3.org/2001/XMLSchema\">\n")
		for _, f := range fields {
			if f.Value == "" {
				continue
			}
			b.WriteString("  <" + f.Tag + ">" + xmlEscapeText(f.Value) + "</" + f.Tag + ">\n")
		}
		b.WriteString("</ComicInfo>\n")
		return b.String()
	}

	// 已有文件：没有结束标签时直接重建，避免写坏原文件
	if !strings.Contains(trimmed, "</ComicInfo>") {
		return buildComicInfoXML("", meta)
	}
	return patchXMLFields(trimmed, fields, "</ComicInfo>")
}

// patchXMLFields 替换已存在标签的内容，缺失的标签插到 insertBefore 之前。
func patchXMLFields(content string, fields []xmlField, insertBefore string) string {
	for _, f := range fields {
		if strings.TrimSpace(f.Value) == "" {
			continue
		}
		escaped := xmlEscapeText(f.Value)
		re := regexp.MustCompile(`(?is)(<` + regexp.QuoteMeta(f.Tag) + `(\s[^>]*)?>)(.*?)(</` + regexp.QuoteMeta(f.Tag) + `>)`)
		if re.MatchString(content) {
			content = re.ReplaceAllStringFunc(content, func(m string) string {
				sub := re.FindStringSubmatch(m)
				if len(sub) < 5 {
					return m
				}
				return sub[1] + escaped + sub[4]
			})
			continue
		}
		if idx := strings.LastIndex(content, insertBefore); idx >= 0 {
			content = content[:idx] + "<" + f.Tag + ">" + escaped + "</" + f.Tag + ">" + content[idx:]
		}
	}
	return content
}

func xmlEscapeText(value string) string {
	var b strings.Builder
	if err := xml.EscapeText(&b, []byte(value)); err != nil {
		return value
	}
	return b.String()
}

// locateOPFFromZip 找到 OPF 条目并返回其路径与原文。
func locateOPFFromZip(r *zip.ReadCloser) (string, string, error) {
	opfPath := ""
	for _, f := range r.File {
		if f.Name == "META-INF/container.xml" {
			if data, err := readZipEntry(f); err == nil {
				var container epubContainer
				if err := xml.Unmarshal(data, &container); err == nil {
					for _, rf := range container.RootFiles {
						if rf.MediaType == "application/oebps-package+xml" || strings.HasSuffix(rf.FullPath, ".opf") {
							opfPath = rf.FullPath
							break
						}
					}
					if opfPath == "" && len(container.RootFiles) > 0 {
						opfPath = container.RootFiles[0].FullPath
					}
				}
			}
			break
		}
	}
	if opfPath == "" {
		for _, f := range r.File {
			if strings.HasSuffix(strings.ToLower(f.Name), ".opf") {
				opfPath = f.Name
				break
			}
		}
	}
	if opfPath == "" {
		return "", "", fmt.Errorf("epub 里找不到 OPF 文件")
	}
	for _, f := range r.File {
		if f.Name == opfPath {
			data, err := readZipEntry(f)
			if err != nil {
				return "", "", fmt.Errorf("读取 OPF 失败: %w", err)
			}
			return opfPath, string(data), nil
		}
	}
	return "", "", fmt.Errorf("OPF 条目缺失: %s", opfPath)
}

// rewriteZip 重写整个 zip：replaces 里的条目替换内容（或新增），其余条目原样复制。
// 先写同目录临时文件再 rename，避免写坏原文件。
func rewriteZip(archivePath string, replaces map[string][]byte, appends []zipAppendEntry) error {
	r, err := zip.OpenReader(archivePath)
	if err != nil {
		return err
	}

	dir := filepath.Dir(archivePath)
	tmp, err := os.CreateTemp(dir, ".nowen-meta-*")
	if err != nil {
		return fmt.Errorf("创建临时文件失败: %w", err)
	}
	tmpName := tmp.Name()
	committed := false
	defer func() {
		if !committed {
			tmp.Close()
			os.Remove(tmpName)
		}
	}()

	writer := zip.NewWriter(tmp)
	replaced := make(map[string]bool, len(replaces))

	for _, f := range r.File {
		if payload, ok := replaces[f.Name]; ok {
			if err := writeZipBytes(writer, f.Name, payload, f.Modified); err != nil {
				writer.Close()
				return err
			}
			replaced[f.Name] = true
			continue
		}
		// OpenRaw 拿到的是压缩后的原始字节，配合 CreateRaw 可以原样搬运，
		// 既保证内容一致也不重复压缩。
		rc, err := f.OpenRaw()
		if err != nil {
			writer.Close()
			return fmt.Errorf("读取 %s 失败: %w", f.Name, err)
		}
		dst, err := writer.CreateRaw(&f.FileHeader)
		if err != nil {
			writer.Close()
			return fmt.Errorf("复制 %s 失败: %w", f.Name, err)
		}
		if _, err := io.Copy(dst, rc); err != nil {
			writer.Close()
			return fmt.Errorf("复制 %s 内容失败: %w", f.Name, err)
		}
	}

	for name, payload := range replaces {
		if replaced[name] {
			continue
		}
		if err := writeZipBytes(writer, name, payload, time.Now()); err != nil {
			writer.Close()
			return err
		}
	}
	for _, a := range appends {
		if err := writeZipBytes(writer, a.Name, a.Data, time.Now()); err != nil {
			writer.Close()
			return err
		}
	}

	// Windows 下只要还有读句柄，rename 覆盖原文件就会 Access is denied，
	// 所以复制完成后必须先关闭 zip reader。
	r.Close()
	if err := writer.Close(); err != nil {
		return fmt.Errorf("写入压缩包失败: %w", err)
	}
	if err := tmp.Close(); err != nil {
		return err
	}
	if info, err := os.Stat(archivePath); err == nil {
		_ = os.Chmod(tmpName, info.Mode())
	}
	if err := os.Rename(tmpName, archivePath); err != nil {
		return fmt.Errorf("替换原文件失败: %w", err)
	}
	committed = true
	return nil
}

func writeZipBytes(w *zip.Writer, name string, data []byte, modified time.Time) error {
	if modified.IsZero() {
		modified = time.Now()
	}
	header := &zip.FileHeader{Name: name, Method: zip.Deflate, Modified: modified}
	header.SetMode(0o644)
	fw, err := w.CreateHeader(header)
	if err != nil {
		return fmt.Errorf("写入 %s 失败: %w", name, err)
	}
	if _, err := fw.Write(data); err != nil {
		return fmt.Errorf("写入 %s 内容失败: %w", name, err)
	}
	return nil
}
