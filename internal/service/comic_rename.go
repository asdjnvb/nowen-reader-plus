package service

import (
	"fmt"
	"net/http"
	"os"
	"path"
	"path/filepath"
	"strings"
	"unicode"
	"unicode/utf8"

	"github.com/nowen-reader/nowen-reader/internal/archive"
	"github.com/nowen-reader/nowen-reader/internal/store"
)

// RenameFileError 携带 HTTP 状态码的改名错误，handler 直接据此响应。
type RenameFileError struct {
	Status  int
	Message string
}

func (e *RenameFileError) Error() string { return e.Message }

func renameFileErr(status int, format string, args ...interface{}) error {
	return &RenameFileError{Status: status, Message: fmt.Sprintf(format, args...)}
}

// RenameComicFileResult 修改文件名成功后的新身份。
type RenameComicFileResult struct {
	ID           string `json:"id"`
	OldID        string `json:"oldId"`
	Filename     string `json:"filename"`
	RelativePath string `json:"relativePath"`
	IsFolder     bool   `json:"isFolder"`
}

// RenameComicFile 只修改漫画/小说在磁盘上的文件名（不含目录，文件须保留原扩展名；
// 图片文件夹漫画则重命名整个文件夹），同时迁移数据库身份，保留阅读进度、书签、
// 标签、分类、系列、分享、阅读偏好与缩略图/页缓存等全部关联数据。
func RenameComicFile(comicID, newName string) (*RenameComicFileResult, error) {
	if strings.HasPrefix(comicID, "online:") {
		return nil, renameFileErr(http.StatusBadRequest, "在线书源条目没有本地文件，无法重命名")
	}

	comic, err := store.GetComicByID(comicID)
	if err != nil {
		return nil, renameFileErr(http.StatusInternalServerError, "读取漫画信息失败: %v", err)
	}
	if comic == nil {
		return nil, renameFileErr(http.StatusNotFound, "漫画不存在")
	}
	if store.IsComicLibraryLocked(comicID) {
		return nil, renameFileErr(http.StatusForbidden, "书库已锁定，不会修改原文件")
	}
	if comic.LibraryID == "" {
		return nil, renameFileErr(http.StatusBadRequest, "漫画未归属书库，无法重命名文件")
	}

	// 与扫描/身份修复互斥：避免扫描在磁盘已改名、数据库尚未迁移的窗口内运行。
	syncMu.Lock()
	if syncInProgress {
		syncMu.Unlock()
		return nil, renameFileErr(http.StatusConflict, "扫描正在运行，请稍后再试")
	}
	syncInProgress = true
	syncMu.Unlock()
	defer func() {
		syncMu.Lock()
		syncInProgress = false
		syncMu.Unlock()
	}()

	resolved, err := GlobalFileResolver.ResolveContentPath(comicID)
	if err != nil {
		return nil, renameFileErr(http.StatusNotFound, "找不到原文件，无法重命名: %v", err)
	}
	if resolved.RootPath == "" || resolved.AbsolutePath == "" {
		return nil, renameFileErr(http.StatusBadRequest, "无法定位书库根目录，无法重命名")
	}

	oldRel := normalizeScanRelPath(comic.RelativePath)
	if oldRel == "" {
		oldRel = normalizeScanRelPath(comic.Filename)
	}
	if oldRel == "" {
		return nil, renameFileErr(http.StatusBadRequest, "漫画缺少相对路径，无法重命名")
	}
	isFolder := resolved.IsFolder || strings.HasSuffix(oldRel, "/")
	oldRelNoSlash := strings.TrimSuffix(oldRel, "/")
	oldBase := path.Base(oldRelNoSlash)
	oldDir := path.Dir(oldRelNoSlash)

	cleanName, err := validateRenameFileName(newName, isFolder, oldRel)
	if err != nil {
		return nil, err
	}
	if cleanName == oldBase {
		return nil, renameFileErr(http.StatusBadRequest, "文件名未发生变化")
	}

	newRel := cleanName
	if oldDir != "." && oldDir != "/" && oldDir != "" {
		newRel = oldDir + "/" + cleanName
	}
	if isFolder {
		newRel += "/"
	}

	libraryID := comic.LibraryID
	newID := store.PathToID(libraryID, newRel)
	if newID != comicID {
		existing, err := store.GetComicByID(newID)
		if err != nil {
			return nil, renameFileErr(http.StatusInternalServerError, "检查目标记录失败: %v", err)
		}
		if existing != nil {
			return nil, renameFileErr(http.StatusConflict, "目标文件名的记录已存在: %s", newRel)
		}
	}
	if exists, err := store.ComicRelativePathExists(libraryID, newRel, comicID); err != nil {
		return nil, renameFileErr(http.StatusInternalServerError, "检查目标路径失败: %v", err)
	} else if exists {
		return nil, renameFileErr(http.StatusConflict, "书库中已存在相同路径: %s", newRel)
	}

	sourceAbs := resolved.AbsolutePath
	targetAbs := filepath.Join(resolved.RootPath, filepath.FromSlash(strings.TrimSuffix(newRel, "/")))
	if sourceAbs == targetAbs {
		return nil, renameFileErr(http.StatusBadRequest, "文件名未发生变化")
	}
	// sameDiskPath 忽略大小写（Windows），大小写互换式改名时目标路径就是原文件本身，跳过磁盘存在性检查。
	if !sameDiskPath(sourceAbs, targetAbs) && pathExists(targetAbs) {
		return nil, renameFileErr(http.StatusConflict, "目标路径已存在同名文件: %s", targetAbs)
	}
	if isFolder && wouldMoveIntoItself(sourceAbs, targetAbs) {
		return nil, renameFileErr(http.StatusBadRequest, "目标路径位于原目录内部，无法重命名")
	}

	if err := os.Rename(sourceAbs, targetAbs); err != nil {
		return nil, renameFileErr(http.StatusInternalServerError, "重命名文件失败: %v", err)
	}
	if err := store.RenameComicIdentity(comicID, newID, newRel); err != nil {
		if rollbackErr := os.Rename(targetAbs, sourceAbs); rollbackErr != nil {
			return nil, renameFileErr(http.StatusInternalServerError, "更新数据库失败，且回滚磁盘改名失败: %v（回滚: %v）", err, rollbackErr)
		}
		return nil, renameFileErr(http.StatusInternalServerError, "更新数据库失败，已回滚文件改名: %v", err)
	}

	if comicID != newID {
		archive.MigrateThumbnailCache(comicID, newID)
		migratePageCache(comicID, newID)
	}
	InvalidateAllCaches()

	return &RenameComicFileResult{
		ID:           newID,
		OldID:        comicID,
		Filename:     newRel,
		RelativePath: newRel,
		IsFolder:     isFolder,
	}, nil
}

// validateRenameFileName 校验并返回去空白后的新文件名（仅文件名部分，不含目录分隔符）。
func validateRenameFileName(rawName string, isFolder bool, oldRel string) (string, error) {
	name := strings.TrimSpace(rawName)
	if name == "" {
		return "", renameFileErr(http.StatusBadRequest, "文件名不能为空")
	}
	if name == "." || name == ".." {
		return "", renameFileErr(http.StatusBadRequest, "文件名无效")
	}
	if strings.ContainsAny(name, `/\`) {
		return "", renameFileErr(http.StatusBadRequest, "只能修改文件名，不能包含路径分隔符")
	}
	for _, r := range name {
		if r < 32 || unicode.IsControl(r) {
			return "", renameFileErr(http.StatusBadRequest, "文件名包含不可见控制字符")
		}
	}
	if strings.ContainsAny(name, `<>:"|?*`) {
		return "", renameFileErr(http.StatusBadRequest, `文件名不能包含 < > : " | ? * 等字符`)
	}
	if strings.HasSuffix(name, ".") || strings.HasSuffix(name, " ") {
		return "", renameFileErr(http.StatusBadRequest, "文件名不能以空格或点结尾")
	}
	if utf8.RuneCountInString(name) > 200 {
		return "", renameFileErr(http.StatusBadRequest, "文件名过长（最多 200 个字符）")
	}

	if !isFolder {
		oldBase := path.Base(strings.TrimSuffix(normalizeScanRelPath(oldRel), "/"))
		oldExt := path.Ext(oldBase)
		newExt := path.Ext(name)
		if oldExt != "" {
			if !strings.EqualFold(newExt, oldExt) {
				return "", renameFileErr(http.StatusBadRequest, "不能修改文件扩展名（须保留 %s）", oldExt)
			}
		} else if newExt != "" {
			return "", renameFileErr(http.StatusBadRequest, "不能修改文件扩展名")
		}
		stem := strings.TrimSuffix(name, newExt)
		if strings.Trim(stem, " .") == "" {
			return "", renameFileErr(http.StatusBadRequest, "文件名不能为空")
		}
	}

	return name, nil
}
