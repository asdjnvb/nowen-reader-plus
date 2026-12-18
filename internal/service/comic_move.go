package service

import (
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path"
	"path/filepath"
	"strings"
	"time"

	"github.com/nowen-reader/nowen-reader/internal/archive"
	"github.com/nowen-reader/nowen-reader/internal/model"
	"github.com/nowen-reader/nowen-reader/internal/store"
)

// 冲突处理策略。
const (
	MoveConflictFail   = "fail"   // 默认：遇到冲突返回 409
	MoveConflictSkip   = "skip"   // 批量/系列：跳过冲突项
	MoveConflictRename = "rename" // 自动追加 " (2)" 等后缀重命名
)

// MoveComicToLibraryResult 单本漫画转移书库成功后的新身份。
type MoveComicToLibraryResult struct {
	ID           string `json:"id"`
	OldID        string `json:"oldId"`
	LibraryID    string `json:"libraryId"`
	Filename     string `json:"filename"`
	RelativePath string `json:"relativePath"`
	IsFolder     bool   `json:"isFolder"`
}

// SkippedMoveItem 批量转移中被跳过的条目。
type SkippedMoveItem struct {
	OldID  string `json:"oldId"`
	Title  string `json:"title,omitempty"`
	Reason string `json:"reason"`
}

// BatchMoveResult 批量转移书库结果；整批原子：任一项失败则全部回滚并返回错误。
type BatchMoveResult struct {
	TargetLibraryID string                     `json:"targetLibraryId"`
	Moved           []MoveComicToLibraryResult `json:"moved"`
	Skipped         []SkippedMoveItem          `json:"skipped"`
}

// SeriesMoveResult 整个系列转移书库结果（seriesId 不变，各卷 ID 变为新 ID）。
type SeriesMoveResult struct {
	SeriesID         string                     `json:"seriesId"`
	LibraryID        string                     `json:"libraryId"`
	RootRelativePath string                     `json:"rootRelativePath"`
	CoverComicID     string                     `json:"coverComicId"`
	Moved            []MoveComicToLibraryResult `json:"moved"`
}

// comicMovePlan 单本漫画转移的完整计划（磁盘路径 + 新旧身份）。
type comicMovePlan struct {
	oldID     string
	newID     string
	oldRel    string
	newRel    string
	oldLib    string
	targetLib string
	comicType string
	oldAbs    string
	newAbs    string
	oldRoot   string
	isFolder  bool
	samePath  bool
	seriesID  string
}

// title 用于批量结果与错误信息。
func (p *comicMovePlan) title() string {
	if p == nil {
		return ""
	}
	if c, err := store.GetComicByID(p.oldID); err == nil && c != nil {
		return c.Title
	}
	return ""
}

// skippedMoveError 表示按 skip 策略跳过该条目（由 batch 捕获并记录）。
type skippedMoveError struct{ reason string }

func (e *skippedMoveError) Error() string { return e.reason }

// MoveComicToLibrary 把单本漫画（或图片文件夹漫画）从当前书库物理移动到目标书库。
// 默认冲突策略为 fail；语义详见 MoveComicToLibraryWithStrategy。
func MoveComicToLibrary(comicID, targetLibraryID string) (*MoveComicToLibraryResult, error) {
	return MoveComicToLibraryWithStrategy(comicID, targetLibraryID, "")
}

// MoveComicToLibraryWithStrategy 单本转移书库：
// 同盘 os.Rename；跨盘自动回退为「复制到临时路径 → 校验大小/结构 → 落位 → 删除源」；
// 冲突策略支持 fail / rename（skip 对单本无意义，返回 400）。
// 保持原相对路径（只换书库根目录），目标书库多根目录取首个可用根目录。
// 通过 store.ApplyComicMoves 单事务迁移身份与全部关联数据；写库失败回滚磁盘。
func MoveComicToLibraryWithStrategy(comicID, targetLibraryID, strategy string) (*MoveComicToLibraryResult, error) {
	targetLibraryID = strings.TrimSpace(targetLibraryID)
	if targetLibraryID == "" {
		return nil, renameFileErr(http.StatusBadRequest, "目标书库不能为空")
	}
	if strings.HasPrefix(comicID, "online:") {
		return nil, renameFileErr(http.StatusBadRequest, "在线书源条目没有本地文件，无法转移书库")
	}
	mode, err := normalizeConflictStrategy(strategy)
	if err != nil {
		return nil, err
	}
	if mode == MoveConflictSkip {
		return nil, renameFileErr(http.StatusBadRequest, "单本转移不支持跳过冲突策略，请使用 fail 或 rename")
	}

	comic, err := store.GetComicByID(comicID)
	if err != nil {
		return nil, renameFileErr(http.StatusInternalServerError, "读取漫画信息失败: %v", err)
	}
	if comic == nil {
		return nil, renameFileErr(http.StatusNotFound, "漫画不存在")
	}
	if comic.LibraryID == targetLibraryID {
		return nil, renameFileErr(http.StatusBadRequest, "漫画已在目标书库中")
	}

	targetLib, targetRoot, err := resolveMoveTarget(targetLibraryID)
	if err != nil {
		return nil, err
	}

	// 系列内单本转移被禁止（系列绑定书库，须走系列转移保持系列与卷同库）。
	if seriesID, seriesTitle, inSeries, sErr := store.GetSeriesBriefByComicID(comicID); sErr != nil {
		return nil, renameFileErr(http.StatusInternalServerError, "检查系列归属失败: %v", sErr)
	} else if inSeries {
		name := strings.TrimSpace(seriesTitle)
		if name == "" {
			name = "未命名系列"
		}
		return nil, renameFileErr(http.StatusConflict, "该漫画属于系列《%s》（%s），请使用「转移书库」整部系列转移", name, seriesID)
	}

	if err := acquireMoveSyncLock(); err != nil {
		return nil, err
	}
	defer releaseMoveSyncLock()

	plan, err := planComicMove(comic, targetLib, targetRoot, mode)
	if err != nil {
		var skipErr *skippedMoveError
		if errors.As(err, &skipErr) {
			return nil, renameFileErr(http.StatusConflict, "%s", skipErr.reason)
		}
		return nil, err
	}
	if err := executeDiskMove(plan); err != nil {
		return nil, err
	}
	if err := store.ApplyComicMoves([]store.MoveIdentitySpec{specFromPlan(plan)}, nil); err != nil {
		rollbackErrs := revertDiskMoves([]*comicMovePlan{plan})
		if len(rollbackErrs) > 0 {
			return nil, renameFileErr(http.StatusInternalServerError, "更新数据库失败: %v；且回滚磁盘移动失败: %s", err, strings.Join(rollbackErrs, "; "))
		}
		return nil, renameFileErr(http.StatusInternalServerError, "更新数据库失败，已回滚文件移动: %v", err)
	}
	finalizeMovedPlans([]*comicMovePlan{plan})
	return &MoveComicToLibraryResult{
		ID:           plan.newID,
		OldID:        plan.oldID,
		LibraryID:    plan.targetLib,
		Filename:     plan.newRel,
		RelativePath: plan.newRel,
		IsFolder:     plan.isFolder,
	}, nil
}

// MoveComicsToLibrary 批量转移书库（整批原子）：
//   - 支持传漫画 ID 与书架系列虚拟 ID（"series-<seriesId>"，会展开为系列全部卷）；
//   - 系列必须整部一起转移（选中全部卷）——系列记录与全部卷在同一事务内迁移；
//   - 冲突策略：fail（默认，遇冲突整批失败）/ skip（跳过冲突项并继续）/ rename（自动加后缀）；
//   - 任一条目失败时：回滚已移动的磁盘文件，数据库尚未提交（或在提交前失败），保证整批一致；
//   - 全部成功：一次事务提交全部身份迁移 + 系列记录迁移，随后清理空目录、迁移缓存。
func MoveComicsToLibrary(comicIDs []string, targetLibraryID, strategy string) (*BatchMoveResult, error) {
	targetLibraryID = strings.TrimSpace(targetLibraryID)
	if targetLibraryID == "" {
		return nil, renameFileErr(http.StatusBadRequest, "目标书库不能为空")
	}
	mode, err := normalizeConflictStrategy(strategy)
	if err != nil {
		return nil, err
	}

	// 去重并展开系列虚拟 ID。
	seen := make(map[string]struct{}, len(comicIDs))
	ordered := make([]string, 0, len(comicIDs))
	addID := func(id string) {
		id = strings.TrimSpace(id)
		if id == "" {
			return
		}
		if _, ok := seen[id]; ok {
			return
		}
		seen[id] = struct{}{}
		ordered = append(ordered, id)
	}
	for _, raw := range comicIDs {
		id := strings.TrimSpace(raw)
		if id == "" {
			continue
		}
		if strings.HasPrefix(id, "series-") {
			seriesID := strings.TrimPrefix(id, "series-")
			if seriesID == "" {
				return nil, renameFileErr(http.StatusBadRequest, "无效的系列选中项: %s", raw)
			}
			members, mErr := store.GetSeriesMemberComicIDs(seriesID)
			if mErr != nil {
				return nil, renameFileErr(http.StatusInternalServerError, "读取系列卷列表失败: %v", mErr)
			}
			if len(members) == 0 {
				return nil, renameFileErr(http.StatusNotFound, "系列不存在或没有可转移的卷: %s", seriesID)
			}
			for _, m := range members {
				addID(m)
			}
			continue
		}
		addID(id)
	}
	if len(ordered) == 0 {
		return nil, renameFileErr(http.StatusBadRequest, "请选择要转移的漫画")
	}
	if len(ordered) > 2000 {
		return nil, renameFileErr(http.StatusBadRequest, "一次最多转移 2000 项")
	}

	targetLib, targetRoot, err := resolveMoveTarget(targetLibraryID)
	if err != nil {
		return nil, err
	}
	if err := acquireMoveSyncLock(); err != nil {
		return nil, err
	}
	defer releaseMoveSyncLock()

	// 加载全部漫画，分组系列。
	comics := make(map[string]*store.ComicListItem, len(ordered))
	seriesGroups := make(map[string][]string) // seriesId -> comicIds（按选中顺序）
	seriesTitles := make(map[string]string)
	for _, id := range ordered {
		if strings.HasPrefix(id, "online:") {
			return nil, renameFileErr(http.StatusBadRequest, "包含在线书源条目（%s），无法转移书库", id)
		}
		comic, err := store.GetComicByID(id)
		if err != nil {
			return nil, renameFileErr(http.StatusInternalServerError, "读取漫画信息失败: %v", err)
		}
		if comic == nil {
			return nil, renameFileErr(http.StatusNotFound, "漫画不存在: %s", id)
		}
		if comic.LibraryID == targetLibraryID {
			return nil, renameFileErr(http.StatusBadRequest, "《%s》已在目标书库中", comic.Title)
		}
		comics[id] = comic
		if seriesID, seriesTitle, inSeries, sErr := store.GetSeriesBriefByComicID(id); sErr != nil {
			return nil, renameFileErr(http.StatusInternalServerError, "检查系列归属失败: %v", sErr)
		} else if inSeries {
			seriesGroups[seriesID] = append(seriesGroups[seriesID], id)
			seriesTitles[seriesID] = seriesTitle
		}
	}

	// 系列完整性校验：必须选中系列全部卷。
	for seriesID, selected := range seriesGroups {
		allMembers, mErr := store.GetSeriesMemberComicIDs(seriesID)
		if mErr != nil {
			return nil, renameFileErr(http.StatusInternalServerError, "读取系列卷列表失败: %v", mErr)
		}
		if len(allMembers) != len(selected) {
			name := strings.TrimSpace(seriesTitles[seriesID])
			if name == "" {
				name = "未命名系列"
			}
			return nil, renameFileErr(http.StatusConflict, "系列《%s》只选中了部分卷，请整部系列一起转移", name)
		}
	}

	var plans []*comicMovePlan
	var skipped []SkippedMoveItem
	var seriesUpdates []store.SeriesIdentityUpdate

	// 先规划系列（整部一起）：对冲突走 fail/skip（rename 不适用于保持结构的系列）。
	for seriesID, memberIDs := range seriesGroups {
		loc, lErr := store.GetSeriesLocation(seriesID)
		if lErr != nil {
			return nil, renameFileErr(http.StatusInternalServerError, "读取系列信息失败: %v", lErr)
		}
		if loc == nil {
			return nil, renameFileErr(http.StatusNotFound, "系列不存在: %s", seriesID)
		}
		if loc.LibraryID == targetLibraryID {
			return nil, renameFileErr(http.StatusBadRequest, "系列已在目标书库中")
		}
		taken, tErr := store.SeriesRootTaken(targetLibraryID, loc.RootRelativePath, seriesID)
		if tErr != nil {
			return nil, renameFileErr(http.StatusInternalServerError, "检查目标书库系列冲突失败: %v", tErr)
		}
		if taken {
			msg := fmt.Sprintf("目标书库已存在相同目录的系列: %s", loc.RootRelativePath)
			if mode == MoveConflictSkip {
				for _, cid := range memberIDs {
					skipped = append(skipped, SkippedMoveItem{OldID: cid, Title: comics[cid].Title, Reason: msg})
				}
				continue
			}
			return nil, renameFileErr(http.StatusConflict, "%s", msg)
		}

		var groupPlans []*comicMovePlan
		skipSeries := false
		for _, cid := range memberIDs {
			comic := comics[cid]
			if comic.LibraryID != loc.LibraryID {
				return nil, renameFileErr(http.StatusConflict, "系列卷《%s》不在系列所属书库中，无法整部转移", comic.Title)
			}
			plan, pErr := planComicMove(comic, targetLib, targetRoot, MoveConflictFail)
			if pErr != nil {
				var skipErr *skippedMoveError
				if errors.As(pErr, &skipErr) && mode == MoveConflictSkip {
					skipSeries = true
					break
				}
				var re *RenameFileError
				if errors.As(pErr, &re) && re.Status == http.StatusConflict && mode == MoveConflictSkip {
					skipSeries = true
					break
				}
				return nil, pErr
			}
			plan.seriesID = seriesID
			groupPlans = append(groupPlans, plan)
		}
		if skipSeries {
			for _, cid := range memberIDs {
				skipped = append(skipped, SkippedMoveItem{OldID: cid, Title: comics[cid].Title, Reason: "系列内卷与目标路径冲突，已跳过"})
			}
			continue
		}

		newCover := ""
		for _, p := range groupPlans {
			if p.oldID == loc.CoverComicID {
				newCover = p.newID
				break
			}
		}
		if newCover == "" && len(groupPlans) > 0 {
			newCover = groupPlans[0].newID
		}
		plans = append(plans, groupPlans...)
		seriesUpdates = append(seriesUpdates, store.SeriesIdentityUpdate{
			SeriesID:            seriesID,
			TargetLibraryID:     targetLibraryID,
			NewRootRelativePath: loc.RootRelativePath,
			CoverComicID:        newCover,
		})
	}

	// 再规划非系列单本。
	inSeriesSet := make(map[string]struct{}, len(seriesGroups))
	for _, memberIDs := range seriesGroups {
		for _, cid := range memberIDs {
			inSeriesSet[cid] = struct{}{}
		}
	}
	for _, id := range ordered {
		if _, inSeries := inSeriesSet[id]; inSeries {
			continue
		}
		comic := comics[id]
		plan, pErr := planComicMove(comic, targetLib, targetRoot, mode)
		if pErr != nil {
			var skipErr *skippedMoveError
			if errors.As(pErr, &skipErr) {
				skipped = append(skipped, SkippedMoveItem{OldID: id, Title: comic.Title, Reason: skipErr.reason})
				continue
			}
			return nil, pErr
		}
		plans = append(plans, plan)
	}

	if len(plans) == 0 {
		return &BatchMoveResult{TargetLibraryID: targetLibraryID, Moved: []MoveComicToLibraryResult{}, Skipped: skipped}, nil
	}

	// 依次执行磁盘移动；任一失败则回滚已移动项。
	movedPlans := make([]*comicMovePlan, 0, len(plans))
	for _, plan := range plans {
		if err := executeDiskMove(plan); err != nil {
			rollbackErrs := revertDiskMoves(movedPlans)
			if len(rollbackErrs) > 0 {
				return nil, renameFileErr(http.StatusInternalServerError, "移动《%s》失败: %v；且回滚已移动文件失败: %s", plan.title(), err, strings.Join(rollbackErrs, "; "))
			}
			return nil, err
		}
		movedPlans = append(movedPlans, plan)
	}

	specs := make([]store.MoveIdentitySpec, 0, len(plans))
	for _, plan := range plans {
		specs = append(specs, specFromPlan(plan))
	}
	if err := store.ApplyComicMoves(specs, seriesUpdates); err != nil {
		rollbackErrs := revertDiskMoves(movedPlans)
		if len(rollbackErrs) > 0 {
			return nil, renameFileErr(http.StatusInternalServerError, "更新数据库失败: %v；且回滚磁盘移动失败: %s", err, strings.Join(rollbackErrs, "; "))
		}
		return nil, renameFileErr(http.StatusInternalServerError, "更新数据库失败，已回滚全部文件移动: %v", err)
	}

	finalizeMovedPlans(plans)

	moved := make([]MoveComicToLibraryResult, 0, len(plans))
	for _, plan := range plans {
		moved = append(moved, MoveComicToLibraryResult{
			ID:           plan.newID,
			OldID:        plan.oldID,
			LibraryID:    plan.targetLib,
			Filename:     plan.newRel,
			RelativePath: plan.newRel,
			IsFolder:     plan.isFolder,
		})
	}
	return &BatchMoveResult{TargetLibraryID: targetLibraryID, Moved: moved, Skipped: skipped}, nil
}

// MoveSeriesToLibrary 把整个系列（全部卷 + 系列记录）转移到目标书库。
// 系列 ID 保持不变（标签、分类、收藏、分享继续有效），卷 ID 随 libraryId 变化；
// 磁盘结构与相对路径整体保留；系列记录、封面 ID 与全部卷在同一数据库事务内迁移。
// 目标库已有相同 rootRelativePath 的系列或同名文件时返回 409，整部原样回滚。
func MoveSeriesToLibrary(seriesID, targetLibraryID, strategy string) (*SeriesMoveResult, error) {
	seriesID = strings.TrimSpace(seriesID)
	targetLibraryID = strings.TrimSpace(targetLibraryID)
	if seriesID == "" {
		return nil, renameFileErr(http.StatusBadRequest, "系列 ID 不能为空")
	}
	if targetLibraryID == "" {
		return nil, renameFileErr(http.StatusBadRequest, "目标书库不能为空")
	}
	mode, err := normalizeConflictStrategy(strategy)
	if err != nil {
		return nil, err
	}
	if mode != MoveConflictFail {
		return nil, renameFileErr(http.StatusBadRequest, "系列转移仅支持冲突即失败策略（fail）")
	}

	loc, err := store.GetSeriesLocation(seriesID)
	if err != nil {
		return nil, renameFileErr(http.StatusInternalServerError, "读取系列信息失败: %v", err)
	}
	if loc == nil {
		return nil, renameFileErr(http.StatusNotFound, "系列不存在")
	}
	if loc.LibraryID == targetLibraryID {
		return nil, renameFileErr(http.StatusBadRequest, "系列已在目标书库中")
	}
	if store.IsLibraryLocked(loc.LibraryID) {
		return nil, renameFileErr(http.StatusForbidden, "源书库已锁定，不会移动原文件")
	}
	targetLib, targetRoot, err := resolveMoveTarget(targetLibraryID)
	if err != nil {
		return nil, err
	}

	if err := acquireMoveSyncLock(); err != nil {
		return nil, err
	}
	defer releaseMoveSyncLock()

	takenRoot, err := store.SeriesRootTaken(targetLibraryID, loc.RootRelativePath, seriesID)
	if err != nil {
		return nil, renameFileErr(http.StatusInternalServerError, "检查目标书库系列冲突失败: %v", err)
	}
	if takenRoot {
		return nil, renameFileErr(http.StatusConflict, "目标书库已存在相同目录的系列: %s", loc.RootRelativePath)
	}

	memberIDs, err := store.GetSeriesMemberComicIDs(seriesID)
	if err != nil {
		return nil, renameFileErr(http.StatusInternalServerError, "读取系列卷列表失败: %v", err)
	}
	if len(memberIDs) == 0 {
		return nil, renameFileErr(http.StatusBadRequest, "系列没有可转移的卷")
	}

	plans := make([]*comicMovePlan, 0, len(memberIDs))
	for _, cid := range memberIDs {
		comic, cErr := store.GetComicByID(cid)
		if cErr != nil {
			return nil, renameFileErr(http.StatusInternalServerError, "读取漫画信息失败: %v", cErr)
		}
		if comic == nil {
			return nil, renameFileErr(http.StatusNotFound, "系列卷不存在: %s", cid)
		}
		if comic.LibraryID != loc.LibraryID {
			return nil, renameFileErr(http.StatusConflict, "系列卷《%s》不在系列所属书库中，无法整部转移", comic.Title)
		}
		plan, pErr := planComicMove(comic, targetLib, targetRoot, MoveConflictFail)
		if pErr != nil {
			var re *RenameFileError
			if errors.As(pErr, &re) && re.Status == http.StatusConflict {
				return nil, renameFileErr(http.StatusConflict, "《%s》转移冲突: %s", comic.Title, re.Message)
			}
			return nil, pErr
		}
		plan.seriesID = seriesID
		plans = append(plans, plan)
	}

	movedPlans := make([]*comicMovePlan, 0, len(plans))
	for _, plan := range plans {
		if err := executeDiskMove(plan); err != nil {
			rollbackErrs := revertDiskMoves(movedPlans)
			if len(rollbackErrs) > 0 {
				return nil, renameFileErr(http.StatusInternalServerError, "移动系列卷《%s》失败: %v；且回滚已移动文件失败: %s", plan.title(), err, strings.Join(rollbackErrs, "; "))
			}
			return nil, err
		}
		movedPlans = append(movedPlans, plan)
	}

	newCover := ""
	for _, plan := range plans {
		if plan.oldID == loc.CoverComicID {
			newCover = plan.newID
			break
		}
	}
	if newCover == "" {
		newCover = plans[0].newID
	}

	specs := make([]store.MoveIdentitySpec, 0, len(plans))
	for _, plan := range plans {
		specs = append(specs, specFromPlan(plan))
	}
	update := store.SeriesIdentityUpdate{
		SeriesID:            seriesID,
		TargetLibraryID:     targetLibraryID,
		NewRootRelativePath: loc.RootRelativePath,
		CoverComicID:        newCover,
	}
	if err := store.ApplyComicMoves(specs, []store.SeriesIdentityUpdate{update}); err != nil {
		rollbackErrs := revertDiskMoves(movedPlans)
		if len(rollbackErrs) > 0 {
			return nil, renameFileErr(http.StatusInternalServerError, "更新数据库失败: %v；且回滚磁盘移动失败: %s", err, strings.Join(rollbackErrs, "; "))
		}
		return nil, renameFileErr(http.StatusInternalServerError, "更新数据库失败，已回滚全部文件移动: %v", err)
	}

	finalizeMovedPlans(plans)

	moved := make([]MoveComicToLibraryResult, 0, len(plans))
	for _, plan := range plans {
		moved = append(moved, MoveComicToLibraryResult{
			ID:           plan.newID,
			OldID:        plan.oldID,
			LibraryID:    plan.targetLib,
			Filename:     plan.newRel,
			RelativePath: plan.newRel,
			IsFolder:     plan.isFolder,
		})
	}
	return &SeriesMoveResult{
		SeriesID:         seriesID,
		LibraryID:        targetLibraryID,
		RootRelativePath: loc.RootRelativePath,
		CoverComicID:     newCover,
		Moved:            moved,
	}, nil
}

// normalizeConflictStrategy 归一化冲突策略字符串。
func normalizeConflictStrategy(raw string) (string, error) {
	switch strings.ToLower(strings.TrimSpace(raw)) {
	case "", "fail", "error", "reject":
		return MoveConflictFail, nil
	case "skip":
		return MoveConflictSkip, nil
	case "rename", "suffix", "auto-rename", "autorename":
		return MoveConflictRename, nil
	default:
		return "", renameFileErr(http.StatusBadRequest, "无效的冲突处理策略: %s", raw)
	}
}

// resolveMoveTarget 校验目标书库（存在、未锁定）并返回首个可用根目录。
func resolveMoveTarget(targetLibraryID string) (*model.Library, string, error) {
	targetLib, err := store.GetLibraryByID(targetLibraryID)
	if err != nil {
		return nil, "", renameFileErr(http.StatusInternalServerError, "读取目标书库失败: %v", err)
	}
	if targetLib == nil {
		return nil, "", renameFileErr(http.StatusNotFound, "目标书库不存在")
	}
	if targetLib.Locked {
		return nil, "", renameFileErr(http.StatusForbidden, "目标书库已锁定，无法转入")
	}
	targetRoot := pickTargetLibraryRoot(targetLib)
	if targetRoot == "" {
		return nil, "", renameFileErr(http.StatusBadRequest, "目标书库根目录不存在或不可用，无法转移")
	}
	return targetLib, targetRoot, nil
}

// acquireMoveSyncLock / releaseMoveSyncLock 与扫描、身份修复互斥。
func acquireMoveSyncLock() error {
	syncMu.Lock()
	if syncInProgress {
		syncMu.Unlock()
		return renameFileErr(http.StatusConflict, "扫描正在运行，请稍后再试")
	}
	syncInProgress = true
	syncMu.Unlock()
	return nil
}

func releaseMoveSyncLock() {
	syncMu.Lock()
	syncInProgress = false
	syncMu.Unlock()
}

// planComicMove 校验单本漫画并生成转移计划（含冲突检测与策略处理），不修改任何文件。
func planComicMove(comic *store.ComicListItem, targetLib *model.Library, targetRoot, strategy string) (*comicMovePlan, error) {
	comicID := comic.ID
	if comic.LibraryID == "" {
		return nil, renameFileErr(http.StatusBadRequest, "漫画未归属书库，无法转移")
	}
	if comic.LibraryID == targetLib.ID {
		return nil, renameFileErr(http.StatusBadRequest, "漫画已在目标书库中")
	}
	if store.IsLibraryLocked(comic.LibraryID) {
		return nil, renameFileErr(http.StatusForbidden, "源书库已锁定，不会移动原文件")
	}
	resolved, err := GlobalFileResolver.ResolveContentPath(comicID)
	if err != nil {
		return nil, renameFileErr(http.StatusNotFound, "找不到原文件，无法转移: %v", err)
	}
	if resolved.RootPath == "" || resolved.AbsolutePath == "" {
		return nil, renameFileErr(http.StatusBadRequest, "无法定位书库根目录，无法转移")
	}
	oldRel := normalizeScanRelPath(comic.RelativePath)
	if oldRel == "" {
		oldRel = normalizeScanRelPath(comic.Filename)
	}
	if oldRel == "" {
		return nil, renameFileErr(http.StatusBadRequest, "漫画缺少相对路径，无法转移")
	}
	isFolder := resolved.IsFolder || strings.HasSuffix(oldRel, "/")

	comicType := strings.TrimSpace(comic.ComicType)
	switch targetLib.Type {
	case "novel":
		comicType = "novel"
	case "comic":
		comicType = "comic"
	}
	if comicType == "" {
		comicType = "comic"
	}

	// 冲突检测循环：rename 时从 "名称 (2)" 起依次试探。
	oldAbs := resolved.AbsolutePath
	for attempt := 1; attempt <= 200; attempt++ {
		newRel := oldRel
		if attempt > 1 {
			newRel = addNameSuffix(oldRel, attempt)
		}
		newID := store.PathToID(targetLib.ID, newRel)
		conflict := ""

		if newID != comicID {
			existing, cErr := store.GetComicByID(newID)
			if cErr != nil {
				return nil, renameFileErr(http.StatusInternalServerError, "检查目标记录失败: %v", cErr)
			}
			if existing != nil {
				conflict = fmt.Sprintf("目标书库中已存在相同路径的记录: %s", newRel)
			}
			if conflict == "" {
				exists, eErr := store.ComicRelativePathExists(targetLib.ID, newRel, comicID)
				if eErr != nil {
					return nil, renameFileErr(http.StatusInternalServerError, "检查目标路径失败: %v", eErr)
				}
				if exists {
					conflict = fmt.Sprintf("目标书库中已存在相同路径: %s", newRel)
				}
			}
		}

		targetAbs := filepath.Join(targetRoot, filepath.FromSlash(strings.TrimSuffix(newRel, "/")))
		samePath := sameDiskPath(oldAbs, targetAbs)
		if conflict == "" && !samePath && pathExists(targetAbs) {
			conflict = fmt.Sprintf("目标书库磁盘已存在同名文件或目录: %s", targetAbs)
		}
		if conflict == "" && isFolder && !samePath && wouldMoveIntoItself(oldAbs, targetAbs) {
			return nil, renameFileErr(http.StatusBadRequest, "目标路径位于原目录内部，无法转移")
		}
		if conflict == "" {
			return &comicMovePlan{
				oldID:     comicID,
				newID:     newID,
				oldRel:    oldRel,
				newRel:    newRel,
				oldLib:    comic.LibraryID,
				targetLib: targetLib.ID,
				comicType: comicType,
				oldAbs:    oldAbs,
				newAbs:    targetAbs,
				oldRoot:   resolved.RootPath,
				isFolder:  isFolder,
				samePath:  samePath,
			}, nil
		}

		switch strategy {
		case MoveConflictRename:
			continue
		case MoveConflictSkip:
			return nil, &skippedMoveError{reason: conflict}
		default:
			return nil, renameFileErr(http.StatusConflict, "%s", conflict)
		}
	}
	return nil, renameFileErr(http.StatusConflict, "目标书库同名冲突过多，无法自动重命名: %s", oldRel)
}

// addNameSuffix 为冲突的相对路径追加 " (n)" 后缀（目录保留尾部 "/"，文件保留扩展名）。
func addNameSuffix(rel string, n int) string {
	isDir := strings.HasSuffix(rel, "/")
	trimmed := strings.TrimSuffix(rel, "/")
	dir := path.Dir(trimmed)
	base := path.Base(trimmed)
	var newBase string
	if isDir {
		newBase = fmt.Sprintf("%s (%d)", base, n)
	} else {
		ext := path.Ext(base)
		stem := strings.TrimSuffix(base, ext)
		newBase = fmt.Sprintf("%s (%d)%s", stem, n, ext)
	}
	if isDir {
		newBase += "/"
	}
	if dir == "." || dir == "/" || dir == "" {
		return newBase
	}
	return dir + "/" + newBase
}

func specFromPlan(plan *comicMovePlan) store.MoveIdentitySpec {
	return store.MoveIdentitySpec{
		OldID:           plan.oldID,
		NewID:           plan.newID,
		NewRelativePath: plan.newRel,
		TargetLibraryID: plan.targetLib,
		ComicType:       plan.comicType,
	}
}

// executeDiskMove 执行单本计划中的磁盘移动；失败返回 RenameFileError。
func executeDiskMove(plan *comicMovePlan) error {
	if plan == nil || plan.samePath {
		return nil
	}
	if !pathExists(plan.oldAbs) {
		return renameFileErr(http.StatusNotFound, "找不到原文件，无法转移: %s", plan.oldAbs)
	}
	if pathExists(plan.newAbs) {
		return renameFileErr(http.StatusConflict, "目标路径已存在: %s", plan.newAbs)
	}
	if err := os.MkdirAll(filepath.Dir(plan.newAbs), 0o755); err != nil {
		return renameFileErr(http.StatusInternalServerError, "创建目标目录失败: %v", err)
	}
	if err := movePathCompat(plan.oldAbs, plan.newAbs); err != nil {
		return renameFileErr(http.StatusInternalServerError, "移动文件失败: %v", err)
	}
	return nil
}

// revertDiskMoves 逆序撤销已执行的磁盘移动；返回失败描述列表。
func revertDiskMoves(plans []*comicMovePlan) []string {
	var errs []string
	for i := len(plans) - 1; i >= 0; i-- {
		plan := plans[i]
		if plan == nil || plan.samePath {
			continue
		}
		if !pathExists(plan.newAbs) {
			continue
		}
		if err := os.MkdirAll(filepath.Dir(plan.oldAbs), 0o755); err != nil {
			errs = append(errs, fmt.Sprintf("%s: %v", plan.oldID, err))
			continue
		}
		if err := movePathCompat(plan.newAbs, plan.oldAbs); err != nil {
			errs = append(errs, fmt.Sprintf("%s: %v", plan.oldID, err))
		}
	}
	return errs
}

// finalizeMovedPlans 全部提交成功后：清理源侧空目录、迁移缓存、失效内存缓存。
func finalizeMovedPlans(plans []*comicMovePlan) {
	for _, plan := range plans {
		if plan == nil {
			continue
		}
		if !plan.samePath {
			pruneEmptyParentDirs(filepath.Dir(plan.oldAbs), plan.oldRoot)
		}
		if plan.oldID != plan.newID {
			archive.MigrateThumbnailCache(plan.oldID, plan.newID)
			migratePageCache(plan.oldID, plan.newID)
		}
	}
	InvalidateAllCaches()
}

// movePathCompat 同盘 os.Rename；跨盘（或 rename 失败）时回退为
// 「复制到目标同目录临时路径 → 校验大小与目录结构 → 原子落位 → 删除源」。
// 任一步失败都会清理临时产物，源文件保持不动。
func movePathCompat(src, dst string) error {
	if pathExists(dst) {
		return fmt.Errorf("目标路径已存在: %s", dst)
	}
	if err := os.Rename(src, dst); err == nil {
		return nil
	}
	tmp := filepath.Join(filepath.Dir(dst), fmt.Sprintf(".nowen-move-tmp-%d-%d", os.Getpid(), time.Now().UnixNano()))
	if err := copyPathRecursive(src, tmp); err != nil {
		_ = os.RemoveAll(tmp)
		return err
	}
	if err := verifyCopiedPath(src, tmp); err != nil {
		_ = os.RemoveAll(tmp)
		return err
	}
	if err := os.Rename(tmp, dst); err != nil {
		_ = os.RemoveAll(tmp)
		return err
	}
	if err := os.RemoveAll(src); err != nil {
		// 源删除失败：撤销落位，保持原状。
		_ = os.RemoveAll(dst)
		return fmt.Errorf("删除源文件失败: %w", err)
	}
	return nil
}

// copyPathRecursive 复制文件或整个目录（保留权限位）。
func copyPathRecursive(src, dst string) error {
	info, err := os.Stat(src)
	if err != nil {
		return err
	}
	if !info.IsDir() {
		return copyFileCompat(src, dst, info.Mode().Perm())
	}
	if err := os.MkdirAll(dst, info.Mode().Perm()|0o700); err != nil {
		return err
	}
	entries, err := os.ReadDir(src)
	if err != nil {
		return err
	}
	for _, entry := range entries {
		if err := copyPathRecursive(filepath.Join(src, entry.Name()), filepath.Join(dst, entry.Name())); err != nil {
			return err
		}
	}
	return nil
}

func copyFileCompat(src, dst string, perm os.FileMode) error {
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()
	out, err := os.OpenFile(dst, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, perm)
	if err != nil {
		return err
	}
	if _, err := io.Copy(out, in); err != nil {
		_ = out.Close()
		return err
	}
	if err := out.Sync(); err != nil {
		_ = out.Close()
		return err
	}
	return out.Close()
}

// verifyCopiedPath 递归校验复制结果：每个文件大小一致、目录项数量一致。
func verifyCopiedPath(src, dst string) error {
	si, err := os.Stat(src)
	if err != nil {
		return err
	}
	di, err := os.Stat(dst)
	if err != nil {
		return err
	}
	if si.IsDir() != di.IsDir() {
		return fmt.Errorf("复制类型不一致: %s", dst)
	}
	if !si.IsDir() {
		if si.Size() != di.Size() {
			return fmt.Errorf("复制大小不一致: %s (%d != %d)", dst, di.Size(), si.Size())
		}
		return nil
	}
	srcEntries, err := os.ReadDir(src)
	if err != nil {
		return err
	}
	dstEntries, err := os.ReadDir(dst)
	if err != nil {
		return err
	}
	if len(srcEntries) != len(dstEntries) {
		return fmt.Errorf("复制目录项数量不一致: %s (%d != %d)", dst, len(dstEntries), len(srcEntries))
	}
	for _, entry := range srcEntries {
		if err := verifyCopiedPath(filepath.Join(src, entry.Name()), filepath.Join(dst, entry.Name())); err != nil {
			return err
		}
	}
	return nil
}

// pickTargetLibraryRoot 多根目录书库取首个存在的根目录（优先主 RootPath）；
// 没有可用根目录时返回空串。
func pickTargetLibraryRoot(lib *model.Library) string {
	if lib == nil {
		return ""
	}
	candidates := make([]string, 0, 4)
	if p := strings.TrimSpace(lib.RootPath); p != "" {
		candidates = append(candidates, p)
	}
	if extra, err := store.GetLibraryRootPaths(lib.ID); err == nil {
		for _, p := range extra {
			if p = strings.TrimSpace(p); p != "" {
				candidates = append(candidates, p)
			}
		}
	}
	for _, root := range candidates {
		if info, err := os.Stat(root); err == nil && info.IsDir() {
			return root
		}
	}
	return ""
}

// pruneEmptyParentDirs 从 dir 向上删除空目录，直到 root（不含 root）；遇到非空目录或失败即停止。
func pruneEmptyParentDirs(dir, root string) {
	cleanRoot := filepath.Clean(root)
	cur := filepath.Clean(dir)
	for {
		if cur == "" || cur == "." || cur == string(filepath.Separator) || sameDiskPath(cur, cleanRoot) {
			return
		}
		if !pathExists(cur) {
			next := filepath.Dir(cur)
			if next == cur {
				return
			}
			cur = next
			continue
		}
		if err := os.Remove(cur); err != nil {
			return
		}
		next := filepath.Dir(cur)
		if next == cur {
			return
		}
		cur = next
	}
}
