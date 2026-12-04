"use client";

import { useCallback, useEffect, useMemo, useRef, useState, type ChangeEvent } from "react";
import Link from "next/link";
import { useParams, useRouter } from "next/navigation";
import { authorFilterHref, tagFilterHref, stripAuthorLabel } from "@/lib/tag-navigation";
import {
  ArrowLeft,
  BookOpen,
  Check,
  CheckCheck,
  CheckSquare,
  ChevronDown,
  ChevronUp,
  Calendar,
  Database,
  Eye,
  FileText,
  Globe,
  Grid2X2,
  Languages,
  Layers,
  Layers3,
  List,
  Loader2,
  Lock,
  Pencil,
  Plus,
  RefreshCw,
  Save,
  Sparkles,
  Tag,
  Trash2,
  Unlock,
  User,
  X,
} from "lucide-react";
import { deleteSeriesContent, fetchSeriesDetail, redetectSeries, setSeriesTags, setSeriesCategories, updateSeries, updateSeriesStructure } from "@/api/series";
import { batchOperation, updateComicMetadata } from "@/api/comics";
import type { ComicMetadataUpdate } from "@/api/comics";
import { useAIStatus } from "@/hooks/useAIStatus";
import { apiPath } from "@/lib/base-path";
import { useLocale } from "@/lib/i18n";
import { invalidateComicsCache } from "@/hooks/useComics";
import WorkCategories from "@/components/WorkCategories";
import DetailAmbientBackdrop from "@/components/DetailAmbientBackdrop";
import { useToast } from "@/components/Toast";
import { GroupMetadataSearch } from "@/components/GroupMetadataSearch";
import type { SeriesDetail, SeriesItem } from "@/types/series";
import { useAuth } from "@/lib/auth-context";
import { calculateStoredReadingProgress, isStoredReadingFinished } from "@/lib/progress";
import { formatDuration, formatFileSize, isNovelFile } from "@/lib/comic-utils";
import { getTagColorStyle } from "@/lib/tag-color";

function readerURLFor(comicId: string, filename?: string, type?: string): string {
  if (type === "comic") return `/reader/${comicId}`;
  if (type === "novel" || isNovelFile(filename || "")) {
    return `/novel/${comicId}`;
  }
  return `/reader/${comicId}`;
}

function readerURL(item: SeriesItem): string {
  return readerURLFor(item.comic.id, item.comic.filename, item.comic.type);
}

function itemProgress(item: SeriesItem): number {
  return item.comic.pageCount && item.comic.pageCount > 0
    ? calculateStoredReadingProgress(
        item.comic.lastReadPage || 0,
        item.comic.pageCount,
        item.comic.lastReadAt,
        item.comic.readingStatus,
      )
    : 0;
}

function isFinished(item: SeriesItem): boolean {
  return isStoredReadingFinished(
    item.comic.lastReadPage || 0,
    item.comic.pageCount || 0,
    item.comic.lastReadAt,
    item.comic.readingStatus,
  );
}

export default function SeriesDetailPage() {
  const params = useParams();
  const router = useRouter();
  const { user } = useAuth();
  const toast = useToast();
  const isAdmin = user?.role === "admin";
  const id = String(params?.id || "");
  const [detail, setDetail] = useState<SeriesDetail | null>(null);
  const [loading, setLoading] = useState(true);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const [activeSection, setActiveSection] = useState("all");
  const [viewMode, setViewMode] = useState<"list" | "grid">(() => {
    if (typeof window === "undefined") return "list";
    return localStorage.getItem("series:itemView") === "grid" ? "grid" : "list";
  });
  const [editing, setEditing] = useState(false);
  const [title, setTitle] = useState("");
  const { locale } = useLocale();
  const { aiConfigured } = useAIStatus();

  // 系列元数据（取自第一部作品）的编辑 / 翻译 / AI 状态
  const [editingMetadata, setEditingMetadata] = useState(false);
  const [metaForm, setMetaForm] = useState<ComicMetadataUpdate>({});
  const [metaSaving, setMetaSaving] = useState(false);
  const [genreDraft, setGenreDraft] = useState("");
  const [metadataTranslating, setMetadataTranslating] = useState(false);
  const [translateEngine, setTranslateEngine] = useState("");
  const [showEngineMenu, setShowEngineMenu] = useState(false);
  const [translateEngines, setTranslateEngines] = useState<{ id: string; name: string; available: boolean; speed: string; quality: string }[]>([]);
  const [lastTranslateEngine, setLastTranslateEngine] = useState("");
  const [aiSummaryLoading, setAiSummaryLoading] = useState(false);
  const [aiParseLoading, setAiParseLoading] = useState(false);
  const [aiParsedResult, setAiParsedResult] = useState<Record<string, unknown> | null>(null);
  const [aiCoverLoading, setAiCoverLoading] = useState(false);
  const [aiCoverResult, setAiCoverResult] = useState<Record<string, unknown> | null>(null);
  const [aiCompleteMetaLoading, setAiCompleteMetaLoading] = useState(false);
  const [aiCategoryLoading, setAiCategoryLoading] = useState(false);
  const [manageStructure, setManageStructure] = useState(false);
  const [showScraper, setShowScraper] = useState(false);
  const [newTag, setNewTag] = useState("");
  const [tagSaving, setTagSaving] = useState(false);
  const [draftItems, setDraftItems] = useState<Record<string, { sectionId: string; sortIndex: number }>>({});
  const [chapterBatchMode, setChapterBatchMode] = useState(false);
  const [selectedChapterIds, setSelectedChapterIds] = useState<Set<string>>(new Set());
  const lastSelectedChapterIdRef = useRef<string | null>(null);
  const [deleteConfirmMode, setDeleteConfirmMode] = useState<"series" | "chapters" | null>(null);
  const [deleteFilesOption, setDeleteFilesOption] = useState(false);
  const [deleting, setDeleting] = useState(false);

  const load = useCallback(async () => {
    if (!id) return;
    setLoading(true);
    setError("");
    try {
      const data = await fetchSeriesDetail(id);
      setDetail(data);
      setTitle(data.series.title);
      const draft: Record<string, { sectionId: string; sortIndex: number }> = {};
      [...data.unsectioned, ...data.sections.flatMap((section) => section.items)].forEach((item) => {
        draft[item.comic.id] = { sectionId: item.sectionId || "", sortIndex: item.sortIndex };
      });
      setDraftItems(draft);
    } catch (err) {
      setError(err instanceof Error ? err.message : "作品加载失败");
    } finally {
      setLoading(false);
    }
  }, [id]);

  useEffect(() => {
    load();
  }, [load]);

  useEffect(() => {
    localStorage.setItem("series:itemView", viewMode);
  }, [viewMode]);

  const allItems = useMemo(() => {
    if (!detail) return [];
    return [...detail.unsectioned, ...detail.sections.flatMap((section) => section.items)]
      .sort((a, b) => a.sortIndex - b.sortIndex);
  }, [detail]);

  const visibleItems = useMemo(() => {
    if (!detail || activeSection === "all") return allItems;
    if (activeSection === "unsectioned") return detail.unsectioned;
    return detail.sections.find((section) => section.id === activeSection)?.items || [];
  }, [activeSection, allItems, detail]);

  const continueItem = useMemo(() => {
    const inProgress = allItems.find((item) => itemProgress(item) > 0 && !isFinished(item));
    if (inProgress) return inProgress;
    const firstUnread = allItems.find((item) => !isFinished(item));
    return firstUnread || allItems[0];
  }, [allItems]);

  // 系列元数据统一取自第一部作品（按 sortIndex 排序后的第一个阅读单元）
  const firstItem = allItems[0] || null;
  const firstComic = firstItem?.comic || null;
  const firstComicId = firstComic?.id || "";
  const canManageMeta = !!detail?.series.canManage;

  // 类型（标签）草稿：回车/逗号即把当前输入并入已选类型
  const genreTokens = useMemo(
    () => (metaForm.genre || "").split(/[,，]/).map((g) => g.trim()).filter(Boolean),
    [metaForm.genre],
  );

  const startEditMetadata = () => {
    if (!firstComic) return;
    setMetaForm({
      author: firstComic.author || "",
      publisher: firstComic.publisher || "",
      year: firstComic.year ?? undefined,
      description: firstComic.description || "",
      language: firstComic.language || "",
      genre: firstComic.genre || "",
    });
    setGenreDraft("");
    setEditingMetadata(true);
  };

  // 把草稿里的类型（可一次多个，逗号分隔）并入已选列表并去重
  const commitGenreDraft = (raw?: string) => {
    const parts = (raw ?? genreDraft).split(/[,，]/).map((g) => g.trim()).filter(Boolean);
    if (parts.length === 0) return;
    const next = [...genreTokens];
    for (const part of parts) {
      if (!next.includes(part)) next.push(part);
    }
    setMetaForm((prev) => ({ ...prev, genre: next.join(", ") }));
    setGenreDraft("");
  };

  const removeGenreToken = (token: string) => {
    setMetaForm((prev) => ({
      ...prev,
      genre: (prev.genre || "")
        .split(/[,，]/)
        .map((g) => g.trim())
        .filter((g) => g && g !== token)
        .join(", "),
    }));
  };

  // 保存元数据（未回车提交的类型草稿会一并保存），写回第一部作品
  const handleSaveMetadata = async () => {
    if (!firstComicId) return;
    let form = metaForm;
    const pending = genreDraft.split(/[,，]/).map((g) => g.trim()).filter(Boolean);
    if (pending.length > 0) {
      const merged = [...genreTokens];
      for (const part of pending) {
        if (!merged.includes(part)) merged.push(part);
      }
      form = { ...metaForm, genre: merged.join(", ") };
      setMetaForm(form);
    }
    setGenreDraft("");
    setMetaSaving(true);
    try {
      const ok = await updateComicMetadata(firstComicId, form);
      if (ok) {
        await load();
        setEditingMetadata(false);
        toast.success("元数据已保存到第一部作品");
      } else {
        toast.error("保存元数据失败");
      }
    } finally {
      setMetaSaving(false);
    }
  };

  // 翻译元数据（作用于第一部作品）
  const handleTranslateMetadata = async (engine?: string) => {
    if (!firstComicId || metadataTranslating) return;
    setMetadataTranslating(true);
    setShowEngineMenu(false);
    try {
      const res = await fetch(apiPath(`/api/comics/${firstComicId}/translate-metadata`), {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ targetLang: locale, engine: engine || translateEngine || "" }),
      });
      if (res.ok) {
        const data = await res.json();
        if (data.engine) setLastTranslateEngine(data.engine);
        await load();
      } else {
        toast.error("翻译元数据失败");
      }
    } catch {
      toast.error("翻译元数据失败");
    } finally {
      setMetadataTranslating(false);
    }
  };

  // AI 生成简介
  const handleAiSummary = async () => {
    if (!firstComicId || aiSummaryLoading) return;
    setAiSummaryLoading(true);
    try {
      const res = await fetch(apiPath(`/api/comics/${firstComicId}/ai-summary`), {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ targetLang: locale }),
      });
      if (res.ok) await load();
      else toast.error("AI 生成简介失败");
    } catch {
      toast.error("AI 生成简介失败");
    } finally {
      setAiSummaryLoading(false);
    }
  };

  // AI 解析文件名（先预览）
  const handleAiParseFilename = async () => {
    if (!firstComicId || aiParseLoading) return;
    setAiParseLoading(true);
    setAiParsedResult(null);
    try {
      const res = await fetch(apiPath(`/api/comics/${firstComicId}/ai-parse-filename`), {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ apply: false }),
      });
      if (res.ok) {
        const data = await res.json();
        setAiParsedResult(data.parsed || null);
      } else {
        toast.error("AI 解析文件名失败");
      }
    } catch {
      toast.error("AI 解析文件名失败");
    } finally {
      setAiParseLoading(false);
    }
  };

  const handleAiParseApply = async () => {
    if (!firstComicId) return;
    try {
      const res = await fetch(apiPath(`/api/comics/${firstComicId}/ai-parse-filename`), {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ apply: true }),
      });
      if (res.ok) {
        setAiParsedResult(null);
        await load();
      } else {
        toast.error("应用解析结果失败");
      }
    } catch {
      toast.error("应用解析结果失败");
    }
  };

  // AI 封面分析（先预览）
  const handleAiAnalyzeCover = async () => {
    if (!firstComicId || aiCoverLoading) return;
    setAiCoverLoading(true);
    setAiCoverResult(null);
    try {
      const res = await fetch(apiPath(`/api/comics/${firstComicId}/ai-analyze-cover`), {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ targetLang: locale, apply: false }),
      });
      if (res.ok) {
        const data = await res.json();
        setAiCoverResult(data.analysis || null);
      } else {
        toast.error("AI 封面分析失败");
      }
    } catch {
      toast.error("AI 封面分析失败");
    } finally {
      setAiCoverLoading(false);
    }
  };

  const handleAiCoverApply = async () => {
    if (!firstComicId) return;
    try {
      const res = await fetch(apiPath(`/api/comics/${firstComicId}/ai-analyze-cover`), {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ targetLang: locale, apply: true }),
      });
      if (res.ok) {
        setAiCoverResult(null);
        await load();
      } else {
        toast.error("应用封面分析失败");
      }
    } catch {
      toast.error("应用封面分析失败");
    }
  };

  // AI 元数据补全
  const handleAiCompleteMetadata = async () => {
    if (!firstComicId || aiCompleteMetaLoading) return;
    setAiCompleteMetaLoading(true);
    try {
      const res = await fetch(apiPath(`/api/comics/${firstComicId}/ai-complete-metadata`), {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ targetLang: locale, apply: true }),
      });
      if (res.ok) await load();
      else toast.error("AI 元数据补全失败");
    } catch {
      toast.error("AI 元数据补全失败");
    } finally {
      setAiCompleteMetaLoading(false);
    }
  };

  // AI 自动分类（作用于第一部作品）
  const handleAiSuggestCategory = async () => {
    if (!firstComicId || aiCategoryLoading) return;
    setAiCategoryLoading(true);
    try {
      const res = await fetch(apiPath("/api/ai/suggest-category"), {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ comicId: firstComicId, targetLang: locale, apply: true }),
      });
      if (res.ok) await load();
      else toast.error("AI 自动分类失败");
    } catch {
      toast.error("AI 自动分类失败");
    } finally {
      setAiCategoryLoading(false);
    }
  };

  // 加载可用翻译引擎
  useEffect(() => {
    fetch(apiPath("/api/translate/engines"))
      .then((r) => r.json())
      .then((data) => { if (data.engines) setTranslateEngines(data.engines); })
      .catch(() => {});
  }, []);

  const moveDraft = (comicId: string, direction: -1 | 1) => {
    const ordered = [...visibleItems].sort((a, b) => (draftItems[a.comic.id]?.sortIndex ?? a.sortIndex) - (draftItems[b.comic.id]?.sortIndex ?? b.sortIndex));
    const index = ordered.findIndex((item) => item.comic.id === comicId);
    const target = index + direction;
    if (index < 0 || target < 0 || target >= ordered.length) return;
    const current = ordered[index];
    const other = ordered[target];
    setDraftItems((previous) => ({
      ...previous,
      [current.comic.id]: { ...(previous[current.comic.id] || { sectionId: current.sectionId || "" }), sortIndex: previous[other.comic.id]?.sortIndex ?? other.sortIndex },
      [other.comic.id]: { ...(previous[other.comic.id] || { sectionId: other.sectionId || "" }), sortIndex: previous[current.comic.id]?.sortIndex ?? current.sortIndex },
    }));
  };

  const saveTitle = async () => {
    if (!detail || !title.trim()) return;
    setBusy(true);
    try {
      await updateSeries(detail.series.id, { title: title.trim(), manualLocked: true });
      await load();
      setEditing(false);
    } finally {
      setBusy(false);
    }
  };

  const toggleLock = async () => {
    if (!detail) return;
    setBusy(true);
    try {
      await updateSeries(detail.series.id, { manualLocked: !detail.series.manualLocked });
      await load();
    } finally {
      setBusy(false);
    }
  };

  const saveStructure = async () => {
    if (!detail) return;
    setBusy(true);
    try {
      await updateSeriesStructure(
        detail.series.id,
        allItems.map((item) => ({
          comicId: item.comic.id,
          sectionId: draftItems[item.comic.id]?.sectionId || undefined,
          sortIndex: draftItems[item.comic.id]?.sortIndex ?? item.sortIndex,
        })),
      );
      await load();
      setManageStructure(false);
    } finally {
      setBusy(false);
    }
  };

  const handleRedetect = async () => {
    if (!detail) return;
    setBusy(true);
    try {
      await redetectSeries(detail.series.id);
      await load();
    } finally {
      setBusy(false);
    }
  };

  const saveTags = async (names: string[], clearInput = false) => {
    if (!detail?.series.canManage || tagSaving) return;
    setTagSaving(true);
    try {
      const tags = await setSeriesTags(detail.series.id, names);
      setDetail((previous) => previous ? { ...previous, series: { ...previous.series, tags } } : previous);
      if (clearInput) setNewTag("");
      toast.success("标签已更新");
    } catch (err) {
      toast.error(err instanceof Error ? err.message : "保存标签失败，请重试");
    } finally {
      setTagSaving(false);
    }
  };

  const addTags = () => {
    const names = newTag.split(/[,，\n]/).map((name) => name.trim()).filter(Boolean);
    if (!detail || names.length === 0) return;
    void saveTags([...new Set([...detail.series.tags.map((tag) => tag.name), ...names])], true);
  };

  const toggleChapterSelect = useCallback((comicId: string, shiftKey?: boolean) => {
    setSelectedChapterIds((prev) => {
      const next = new Set(prev);
      if (shiftKey && lastSelectedChapterIdRef.current && lastSelectedChapterIdRef.current !== comicId) {
        const anchorIdx = visibleItems.findIndex((i) => i.comic.id === lastSelectedChapterIdRef.current);
        const targetIdx = visibleItems.findIndex((i) => i.comic.id === comicId);
        if (anchorIdx !== -1 && targetIdx !== -1) {
          const [start, end] = anchorIdx < targetIdx ? [anchorIdx, targetIdx] : [targetIdx, anchorIdx];
          for (let i = start; i <= end; i++) {
            next.add(visibleItems[i].comic.id);
          }
          return next;
        }
      }
      if (next.has(comicId)) next.delete(comicId);
      else next.add(comicId);
      return next;
    });
    lastSelectedChapterIdRef.current = comicId;
  }, [visibleItems]);

  const selectAllVisibleChapters = () => {
    const visibleIds = visibleItems.map((item) => item.comic.id);
    const allSelected = visibleIds.length > 0 && visibleIds.every((cid) => selectedChapterIds.has(cid));
    setSelectedChapterIds((prev) => {
      const next = new Set(prev);
      if (allSelected) {
        visibleIds.forEach((cid) => next.delete(cid));
      } else {
        visibleIds.forEach((cid) => next.add(cid));
      }
      return next;
    });
    lastSelectedChapterIdRef.current = null;
  };

  const invertVisibleChapters = () => {
    const visibleIds = visibleItems.map((item) => item.comic.id);
    setSelectedChapterIds((prev) => {
      const next = new Set(prev);
      visibleIds.forEach((cid) => {
        if (next.has(cid)) next.delete(cid);
        else next.add(cid);
      });
      return next;
    });
    lastSelectedChapterIdRef.current = null;
  };

  const handleConfirmDelete = async () => {
    if (!detail || !isAdmin || !deleteConfirmMode || deleting) return;
    setDeleting(true);
    try {
      if (deleteConfirmMode === "series") {
        const res = await deleteSeriesContent(detail.series.id, {
          deleteContent: true,
          deleteFiles: deleteFilesOption,
          deleteEditions: true,
        });
        if (!res.success) {
          toast.error(res.error || "删除作品失败");
          return;
        }
        invalidateComicsCache();
        setDeleteConfirmMode(null);
        setDeleteFilesOption(false);
        toast.success("已删除整部作品");
        router.replace("/books");
        return;
      }

      const ids = Array.from(selectedChapterIds);
      if (ids.length === 0) return;
      const res = await batchOperation("delete", ids, {
        deleteFiles: deleteFilesOption,
        deleteEditions: true,
      });
      if (!res.success) {
        toast.error(res.error || "批量删除章节失败");
        return;
      }
      invalidateComicsCache();
      setDeleteConfirmMode(null);
      setDeleteFilesOption(false);
      setSelectedChapterIds(new Set());
      setChapterBatchMode(false);
      toast.success(`已删除 ${ids.length} 个阅读单元`);
      if (ids.length >= allItems.length) {
        router.replace("/books");
      } else {
        await load();
      }
    } finally {
      setDeleting(false);
    }
  };

  // 元数据操作按钮（编辑 / 翻译 / AI 系列）：全部作用于系列第一部作品
  const metadataActions =
    !editingMetadata && canManageMeta && firstComicId ? (
      <div className="flex flex-wrap items-center gap-1.5 sm:gap-2">
        <button
          onClick={startEditMetadata}
          className="flex items-center gap-1 rounded-md border border-border/40 bg-card/50 px-1.5 py-0.5 text-[10px] font-medium text-muted transition-all hover:border-border hover:text-foreground"
          title="编辑元数据"
        >
          <Pencil className="h-3 w-3" />
          <span>编辑</span>
        </button>
        <div className="relative">
          <div className="flex items-center gap-0">
            <button
              onClick={() => handleTranslateMetadata()}
              disabled={metadataTranslating}
              className="flex items-center gap-1 rounded-l-md border border-r-0 border-border/40 bg-card/50 px-1.5 py-0.5 text-[10px] font-medium text-muted transition-all hover:border-border hover:text-foreground disabled:pointer-events-none disabled:opacity-50"
              title="翻译元数据"
            >
              <Languages className="h-3 w-3" />
              <span>{metadataTranslating ? "翻译中..." : (lastTranslateEngine ? `翻译元数据 (${lastTranslateEngine})` : "翻译元数据")}</span>
            </button>
            <button
              onClick={() => setShowEngineMenu(!showEngineMenu)}
              disabled={metadataTranslating}
              className="flex items-center rounded-r-md border border-border/40 bg-card/50 px-1 py-0.5 text-[10px] text-muted transition-all hover:border-border hover:text-foreground disabled:opacity-50"
            >
              <ChevronDown className="h-3 w-3" />
            </button>
          </div>
          {showEngineMenu && (
            <div className="absolute left-0 top-full z-50 mt-1 min-w-[180px] rounded-lg border border-border bg-card shadow-lg">
              <div className="p-1.5">
                <div className="px-2 py-1 text-[10px] font-medium uppercase tracking-wider text-muted">翻译引擎</div>
                {translateEngines.map((eng) => (
                  <button
                    key={eng.id}
                    onClick={() => { setTranslateEngine(eng.id); handleTranslateMetadata(eng.id); }}
                    disabled={!eng.available}
                    className="flex w-full items-center gap-2 rounded-md px-2 py-1.5 text-[11px] text-foreground transition-colors hover:bg-card-hover disabled:pointer-events-none disabled:opacity-40"
                  >
                    <span className="flex-1 text-left">{eng.name}</span>
                    <span className={`rounded px-1 py-0.5 text-[9px] ${eng.speed === "instant" ? "bg-green-500/15 text-green-400" : eng.speed === "fast" ? "bg-blue-500/15 text-blue-400" : "bg-yellow-500/15 text-yellow-400"}`}>
                      {eng.speed === "instant" ? "极快" : eng.speed === "fast" ? "快" : "慢"}
                    </span>
                    {!eng.available && <span className="text-[9px] text-muted">未配置</span>}
                  </button>
                ))}
                <div className="mt-1 border-t border-border/40 pt-1">
                  <button
                    onClick={() => handleTranslateMetadata("")}
                    className="flex w-full items-center gap-2 rounded-md px-2 py-1.5 text-[11px] text-muted transition-colors hover:bg-card-hover"
                  >
                    <span>自动选择最优引擎</span>
                  </button>
                </div>
              </div>
            </div>
          )}
        </div>
        {aiConfigured && (
          <button
            onClick={handleAiSummary}
            disabled={aiSummaryLoading}
            className="flex items-center gap-1 rounded-md border border-purple-500/30 bg-purple-500/10 px-1.5 py-0.5 text-[10px] font-medium text-purple-400 transition-all hover:border-purple-500/50 hover:bg-purple-500/20 disabled:pointer-events-none disabled:opacity-50"
            title="AI 简介"
          >
            {aiSummaryLoading ? <Loader2 className="h-3 w-3 animate-spin" /> : <Sparkles className="h-3 w-3" />}
            <span>{aiSummaryLoading ? "生成中..." : "AI 简介"}</span>
          </button>
        )}
        {aiConfigured && (
          <button
            onClick={handleAiParseFilename}
            disabled={aiParseLoading}
            className="flex items-center gap-1 rounded-md border border-purple-500/30 bg-purple-500/10 px-1.5 py-0.5 text-[10px] font-medium text-purple-400 transition-all hover:border-purple-500/50 hover:bg-purple-500/20 disabled:pointer-events-none disabled:opacity-50"
            title="AI 解析文件名"
          >
            {aiParseLoading ? <Loader2 className="h-3 w-3 animate-spin" /> : <FileText className="h-3 w-3" />}
            <span>{aiParseLoading ? "解析中..." : "AI 解析"}</span>
          </button>
        )}
        {aiConfigured && (
          <button
            onClick={handleAiAnalyzeCover}
            disabled={aiCoverLoading}
            className="flex items-center gap-1 rounded-md border border-purple-500/30 bg-purple-500/10 px-1.5 py-0.5 text-[10px] font-medium text-purple-400 transition-all hover:border-purple-500/50 hover:bg-purple-500/20 disabled:pointer-events-none disabled:opacity-50"
            title="AI 封面分析"
          >
            {aiCoverLoading ? <Loader2 className="h-3 w-3 animate-spin" /> : <Eye className="h-3 w-3" />}
            <span>{aiCoverLoading ? "分析中..." : "AI 封面"}</span>
          </button>
        )}
        {aiConfigured && (
          <button
            onClick={handleAiCompleteMetadata}
            disabled={aiCompleteMetaLoading}
            className="flex items-center gap-1 rounded-md border border-amber-500/30 bg-amber-500/10 px-1.5 py-0.5 text-[10px] font-medium text-amber-400 transition-all hover:border-amber-500/50 hover:bg-amber-500/20 disabled:pointer-events-none disabled:opacity-50"
            title="AI 元数据补全"
          >
            {aiCompleteMetaLoading ? <Loader2 className="h-3 w-3 animate-spin" /> : <Sparkles className="h-3 w-3" />}
            <span>{aiCompleteMetaLoading ? "补全中..." : "AI 补全"}</span>
          </button>
        )}
        {aiConfigured && (
          <button
            onClick={handleAiSuggestCategory}
            disabled={aiCategoryLoading}
            className="flex items-center gap-1 rounded-md border border-emerald-500/30 bg-emerald-500/10 px-1.5 py-0.5 text-[10px] font-medium text-emerald-400 transition-all hover:border-emerald-500/50 hover:bg-emerald-500/20 disabled:pointer-events-none disabled:opacity-50"
            title="AI 自动分类"
          >
            {aiCategoryLoading ? <Loader2 className="h-3 w-3 animate-spin" /> : <Layers className="h-3 w-3" />}
            <span>{aiCategoryLoading ? "分析中..." : "AI 分类"}</span>
          </button>
        )}
      </div>
    ) : null;

  if (loading) {
    return <main className="flex min-h-screen items-center justify-center"><Loader2 className="h-8 w-8 animate-spin text-accent" /></main>;
  }

  if (!detail || error) {
    return (
      <main className="flex min-h-screen flex-col items-center justify-center gap-4 px-6 text-center">
        <Layers3 className="h-12 w-12 text-muted/40" />
        <p className="text-sm text-muted">{error || "作品不存在"}</p>
        <button onClick={() => router.back("/books")} className="rounded-lg bg-accent px-4 py-2 text-sm text-white">返回书架</button>
      </main>
    );
  }

  const { series } = detail;
  const overallProgress = series.itemCount > 0 ? Math.round((series.completedItemCount / series.itemCount) * 100) : 0;
  return (
    <main className="detail-ambient-page relative isolate min-h-screen bg-background pb-24">
      <DetailAmbientBackdrop cover={series} />
      <header className="ambient-topbar sticky top-0 z-30 border-b border-border/50 backdrop-blur-xl">
        <div className="mx-auto flex max-w-6xl items-center gap-3 px-4 py-3 sm:px-6">
          <button onClick={() => router.back("/books")} className="flex h-9 w-9 items-center justify-center rounded-full border border-border/60 text-muted hover:text-foreground">
            <ArrowLeft className="h-4 w-4" />
          </button>
          <div className="min-w-0 flex-1">
            <p className="truncate text-sm font-semibold text-foreground">{series.title}</p>
            <p className="truncate text-[11px] text-muted">{series.rootRelativePath}</p>
          </div>
          <div className="flex rounded-lg border border-border/60 bg-card/60 p-0.5">
            <button onClick={() => setViewMode("list")} className={`flex h-8 w-8 items-center justify-center rounded-md ${viewMode === "list" ? "bg-accent text-white" : "text-muted"}`}><List className="h-4 w-4" /></button>
            <button onClick={() => setViewMode("grid")} className={`flex h-8 w-8 items-center justify-center rounded-md ${viewMode === "grid" ? "bg-accent text-white" : "text-muted"}`}><Grid2X2 className="h-4 w-4" /></button>
          </div>
        </div>
      </header>

      <div className="relative z-10 mx-auto max-w-6xl px-4 py-6 sm:px-6 sm:py-8">
        <section className="overflow-hidden rounded-3xl border border-border/50 bg-card/55 shadow-xl shadow-black/5">
          <div className="grid gap-6 p-5 sm:grid-cols-[180px_1fr] sm:p-7">
            <div className="mx-auto flex w-full max-w-[180px] flex-col gap-2">
              <div className="relative aspect-[5/7] w-full overflow-hidden rounded-2xl bg-card shadow-lg">
                {series.coverUrl ? <img src={series.coverUrl} alt={series.title} className="h-full w-full object-cover" /> : <div className="flex h-full items-center justify-center"><BookOpen className="h-12 w-12 text-muted/30" /></div>}
                <div className="absolute inset-x-0 bottom-0 h-1.5 bg-black/30"><div className="h-full bg-accent" style={{ width: `${overallProgress}%` }} /></div>
              </div>
              {continueItem && (
                <Link href={readerURL(continueItem)} className="flex h-10 w-full items-center justify-center gap-2 rounded-xl bg-accent px-3 text-sm font-medium text-white shadow-lg shadow-accent/20">
                  <BookOpen className="h-4 w-4" />
                  {itemProgress(continueItem) > 0 ? "继续阅读" : "开始阅读"}
                </Link>
              )}
              {isAdmin && (
                <button
                  onClick={() => {
                    setDeleteFilesOption(false);
                    setDeleteConfirmMode("series");
                  }}
                  className="flex h-10 w-full items-center justify-center gap-2 rounded-xl border border-red-500/30 px-3 text-sm text-red-400 transition-colors hover:bg-red-500/10"
                >
                  <Trash2 className="h-4 w-4" />
                  删除整部作品
                </button>
              )}
            </div>

            <div className="flex min-w-0 flex-col justify-center">
              <div className="flex flex-wrap items-center gap-2 text-xs text-muted">
                <span className="rounded-full bg-accent/10 px-2.5 py-1 text-accent">目录作品</span>
                <span>{series.itemCount} 个阅读单元</span>
                {series.sectionCount > 0 && <span>{series.sectionCount} 季/篇</span>}
                {series.manualLocked && <span className="inline-flex items-center gap-1"><Lock className="h-3 w-3" />手动结构</span>}
              </div>

              {editing ? (
                <div className="mt-3 flex max-w-xl gap-2">
                  <input value={title} onChange={(event: ChangeEvent<HTMLInputElement>) => setTitle(event.target.value)} className="h-11 flex-1 rounded-xl border border-border bg-background px-3 text-lg font-semibold outline-none focus:border-accent" autoFocus />
                  <button onClick={saveTitle} disabled={busy} className="flex h-11 items-center gap-1.5 rounded-xl bg-accent px-4 text-sm font-medium text-white"><Save className="h-4 w-4" />保存</button>
                </div>
              ) : (
                <div className="mt-3 flex items-start gap-2">
                  <h1 className="text-2xl font-bold tracking-tight text-foreground sm:text-3xl">{series.title}</h1>
                  {series.canManage && <button onClick={() => setEditing(true)} className="mt-1 rounded-lg p-1.5 text-muted hover:bg-card hover:text-foreground"><Pencil className="h-4 w-4" /></button>}
                </div>
              )}

              <div className="mt-5 grid max-w-2xl grid-cols-2 gap-3 sm:grid-cols-4">
                <div className="rounded-xl bg-background/70 p-3"><p className="text-[11px] text-muted">整部进度</p><p className="mt-1 text-lg font-semibold">{series.completedItemCount}/{series.itemCount}</p></div>
                <div className="rounded-xl bg-background/70 p-3"><p className="text-[11px] text-muted">完成比例</p><p className="mt-1 text-lg font-semibold">{overallProgress}%</p></div>
                <div className="rounded-xl bg-background/70 p-3"><p className="text-[11px] text-muted">总大小</p><p className="mt-1 text-lg font-semibold">{formatFileSize(series.fileSize)}</p></div>
                <div className="rounded-xl bg-background/70 p-3"><p className="text-[11px] text-muted">阅读时长</p><p className="mt-1 text-lg font-semibold">{formatDuration(series.totalReadTime)}</p></div>
              </div>

              <div className="mt-5 flex flex-wrap gap-2">
                {series.canManage && <button onClick={() => setManageStructure((value) => !value)} className="flex h-10 items-center gap-2 rounded-xl border border-border px-4 text-sm text-foreground hover:bg-background"><Layers3 className="h-4 w-4" />调整结构</button>}
                {isAdmin && <button onClick={() => setShowScraper(true)} className="flex h-10 items-center gap-2 rounded-xl border border-border px-4 text-sm text-foreground hover:bg-background"><Sparkles className="h-4 w-4 text-purple-400" />刮削元数据</button>}
                {series.canManage && <button onClick={toggleLock} disabled={busy} className="flex h-10 items-center gap-2 rounded-xl border border-border px-4 text-sm text-muted hover:text-foreground">{series.manualLocked ? <Unlock className="h-4 w-4" /> : <Lock className="h-4 w-4" />}{series.manualLocked ? "恢复自动" : "锁定结构"}</button>}
                {series.canManage && <button onClick={handleRedetect} disabled={busy || series.manualLocked} className="flex h-10 items-center gap-2 rounded-xl border border-border px-4 text-sm text-muted hover:text-foreground disabled:opacity-40"><RefreshCw className={`h-4 w-4 ${busy ? "animate-spin" : ""}`} />重新识别</button>}
              </div>

              <div className="mt-5 max-w-3xl border-t border-border/50 pt-5">
                <div className="mb-3 flex flex-wrap items-center justify-between gap-2">
                  <h2 className="text-xs font-medium text-muted">元数据</h2>
                  {firstComic && (
                    <Link href={`/comic/${firstComic.id}`} className="text-[11px] text-muted/80 transition-colors hover:text-accent">
                      取自第一部作品：{firstItem?.displayLabel || firstComic.title}
                    </Link>
                  )}
                </div>

                {!firstComic ? (
                  <div className="rounded-xl border border-border/30 p-6 text-center text-sm text-muted">
                    该系列暂无阅读单元，无法读取元数据
                  </div>
                ) : editingMetadata ? (
                  /* 元数据编辑表单（写回第一部作品） */
                  <div className="space-y-3 rounded-xl bg-card p-4">
                    <div className="grid gap-3 sm:grid-cols-2">
                      <div>
                        <label className="mb-1 block text-xs text-muted">作者</label>
                        <input type="text" value={metaForm.author || ""} onChange={(e) => setMetaForm({ ...metaForm, author: e.target.value })} onKeyDown={(e) => { if (e.key === "Enter") { e.preventDefault(); handleSaveMetadata(); } }} className="w-full rounded-lg bg-background px-3 py-1.5 text-sm text-foreground outline-none ring-1 ring-border/60 focus:ring-accent/50" />
                      </div>
                      <div>
                        <label className="mb-1 block text-xs text-muted">出版社</label>
                        <input type="text" value={metaForm.publisher || ""} onChange={(e) => setMetaForm({ ...metaForm, publisher: e.target.value })} onKeyDown={(e) => { if (e.key === "Enter") { e.preventDefault(); handleSaveMetadata(); } }} className="w-full rounded-lg bg-background px-3 py-1.5 text-sm text-foreground outline-none ring-1 ring-border/60 focus:ring-accent/50" />
                      </div>
                      <div>
                        <label className="mb-1 block text-xs text-muted">年份</label>
                        <input type="number" value={metaForm.year ?? ""} onChange={(e) => setMetaForm({ ...metaForm, year: e.target.value ? Number(e.target.value) : undefined })} onKeyDown={(e) => { if (e.key === "Enter") { e.preventDefault(); handleSaveMetadata(); } }} className="w-full rounded-lg bg-background px-3 py-1.5 text-sm text-foreground outline-none ring-1 ring-border/60 focus:ring-accent/50" />
                      </div>
                      <div>
                        <label className="mb-1 block text-xs text-muted">语言</label>
                        <input type="text" value={metaForm.language || ""} onChange={(e) => setMetaForm({ ...metaForm, language: e.target.value })} onKeyDown={(e) => { if (e.key === "Enter") { e.preventDefault(); handleSaveMetadata(); } }} className="w-full rounded-lg bg-background px-3 py-1.5 text-sm text-foreground outline-none ring-1 ring-border/60 focus:ring-accent/50" />
                      </div>
                    </div>
                    <div>
                      <label className="mb-1 block text-xs text-muted">类型</label>
                      <input
                        type="text"
                        value={genreDraft}
                        onChange={(e) => setGenreDraft(e.target.value)}
                        onKeyDown={(e) => {
                          if (e.key === "Enter" || e.key === "," || e.key === "，") {
                            e.preventDefault();
                            if (genreDraft.trim()) {
                              commitGenreDraft();
                            } else if (e.key === "Enter") {
                              handleSaveMetadata();
                            }
                          }
                        }}
                        placeholder="Action, Fantasy, ..."
                        className="w-full rounded-lg bg-background px-3 py-1.5 text-sm text-foreground outline-none ring-1 ring-border/60 focus:ring-accent/50"
                      />
                      {genreTokens.length > 0 && (
                        <div className="mt-2 flex flex-wrap gap-1.5">
                          {genreTokens.map((token) => (
                            <span key={token} className="flex items-center gap-1 rounded bg-accent/10 px-1.5 py-0.5 text-xs text-accent">
                              {token}
                              <button type="button" onClick={() => removeGenreToken(token)} aria-label={`删除 ${token}`} className="rounded-full p-0.5 transition-colors hover:bg-white/10">
                                <X className="h-3 w-3" />
                              </button>
                            </span>
                          ))}
                        </div>
                      )}
                    </div>
                    <div>
                      <label className="mb-1 block text-xs text-muted">简介</label>
                      <textarea value={metaForm.description || ""} onChange={(e) => setMetaForm({ ...metaForm, description: e.target.value })} rows={4} className="w-full resize-none rounded-lg bg-background px-3 py-1.5 text-sm text-foreground outline-none ring-1 ring-border/60 focus:ring-accent/50" />
                    </div>
                    <div className="flex justify-end gap-2 pt-1">
                      <button onClick={() => setEditingMetadata(false)} className="rounded-lg bg-card px-3 py-1.5 text-xs font-medium text-muted transition-colors hover:text-foreground">取消</button>
                      <button onClick={handleSaveMetadata} disabled={metaSaving} className="flex items-center gap-1.5 rounded-lg bg-accent px-3 py-1.5 text-xs font-medium text-white transition-colors hover:bg-accent-hover disabled:opacity-50">
                        <Save className="h-3.5 w-3.5" />
                        {metaSaving ? "..." : "保存"}
                      </button>
                    </div>
                  </div>
                ) : (firstComic.author || firstComic.description || firstComic.publisher || firstComic.year || firstComic.genre) ? (
                  /* 元数据只读展示 */
                  <div className="space-y-2 rounded-xl bg-card p-4">
                    {firstComic.author && (
                      <div className="flex items-center gap-2 text-sm">
                        <User className="h-4 w-4 text-muted" />
                        <span className="text-muted">作者:</span>
                        <span className="flex flex-wrap items-center gap-1 text-foreground">
                          {firstComic.author.split(/[,，]/).map((name) => stripAuthorLabel(name)).filter(Boolean).map((name) => (
                            <Link key={name} href={authorFilterHref(name)} className="rounded-sm transition-colors hover:text-accent focus-visible:outline-2 focus-visible:outline-offset-2">
                              {name}
                            </Link>
                          ))}
                        </span>
                      </div>
                    )}
                    {firstComic.publisher && (
                      <div className="flex items-center gap-2 text-sm">
                        <Database className="h-4 w-4 text-muted" />
                        <span className="text-muted">出版社:</span>
                        <span className="text-foreground">{firstComic.publisher}</span>
                      </div>
                    )}
                    {firstComic.year && (
                      <div className="flex items-center gap-2 text-sm">
                        <Calendar className="h-4 w-4 text-muted" />
                        <span className="text-muted">年份:</span>
                        <span className="text-foreground">{firstComic.year}</span>
                      </div>
                    )}
                    {firstComic.language && (
                      <div className="flex items-center gap-2 text-sm">
                        <Globe className="h-4 w-4 text-muted" />
                        <span className="text-muted">语言:</span>
                        <span className="text-foreground">{firstComic.language}</span>
                      </div>
                    )}
                    {firstComic.genre && (
                      <div className="flex items-start gap-2 text-sm">
                        <Tag className="mt-0.5 h-4 w-4 text-muted" />
                        <span className="text-muted">类型:</span>
                        <div className="flex flex-wrap gap-1">
                          {firstComic.genre.split(/[,，]/).map((g: string) => g.trim()).filter(Boolean).map((g: string) => (
                            <Link
                              key={g}
                              href={tagFilterHref(g)}
                              title={g}
                              className="rounded bg-accent/10 px-1.5 py-0.5 text-xs text-accent transition-opacity hover:opacity-75 focus-visible:outline-2 focus-visible:outline-offset-2"
                            >
                              {g}
                            </Link>
                          ))}
                        </div>
                      </div>
                    )}
                    {firstComic.description && (
                      <div className="mt-3 text-sm leading-relaxed text-foreground/80">
                        {firstComic.description}
                      </div>
                    )}
                    <div className="mt-1 flex flex-wrap items-center gap-2">
                      {firstComic.metadataSource ? (
                        <span className="text-xs text-muted/60">
                          {`数据来源: ${firstComic.metadataSource}`}
                        </span>
                      ) : null}
                      {metadataActions}
                    </div>
                  </div>
                ) : (
                  /* 无元数据时显示提示 */
                  <div className="rounded-xl border border-border/30 p-6 text-center text-sm text-muted">
                    暂无元数据
                    {canManageMeta && (
                      <button onClick={startEditMetadata} className="ml-2 text-accent hover:underline">编辑</button>
                    )}
                  </div>
                )}
                {!editingMetadata && firstComic && !(firstComic.author || firstComic.description || firstComic.publisher || firstComic.year || firstComic.genre) && (
                  <div className="mt-2 flex flex-wrap items-center justify-end gap-1.5 sm:gap-2">
                    {metadataActions}
                  </div>
                )}

                {/* AI 解析结果展示 */}
                {aiParsedResult && (
                  <div className="mt-3 rounded-xl border-purple-500/20 bg-card p-4">
                    <div className="mb-3 flex items-center justify-between">
                      <div className="flex items-center gap-2 text-sm font-medium text-purple-400">
                        <FileText className="h-4 w-4" />
                        AI 解析文件名
                      </div>
                      <div className="flex gap-2">
                        <button onClick={handleAiParseApply} className="rounded-md bg-purple-500/20 px-3 py-1 text-xs font-medium text-purple-300 transition-colors hover:bg-purple-500/30">应用结果</button>
                        <button onClick={() => setAiParsedResult(null)} className="rounded-md px-2 py-1 text-xs text-muted hover:text-foreground"><X className="h-3.5 w-3.5" /></button>
                      </div>
                    </div>
                    <div className="grid gap-1.5 text-xs">
                      {Object.entries(aiParsedResult).filter(([, v]) => v != null && v !== "").map(([key, value]) => (
                        <div key={key} className="flex gap-2">
                          <span className="w-20 shrink-0 text-muted sm:w-24">{key}:</span>
                          <span className="text-foreground">{String(value)}</span>
                        </div>
                      ))}
                    </div>
                  </div>
                )}

                {/* AI 封面分析结果展示 */}
                {aiCoverResult && (
                  <div className="mt-3 rounded-xl border-purple-500/20 bg-card p-4">
                    <div className="mb-3 flex items-center justify-between">
                      <div className="flex items-center gap-2 text-sm font-medium text-purple-400">
                        <Eye className="h-4 w-4" />
                        AI 封面分析
                      </div>
                      <div className="flex gap-2">
                        <button onClick={handleAiCoverApply} className="rounded-md bg-purple-500/20 px-3 py-1 text-xs font-medium text-purple-300 transition-colors hover:bg-purple-500/30">应用结果</button>
                        <button onClick={() => setAiCoverResult(null)} className="rounded-md px-2 py-1 text-xs text-muted hover:text-foreground"><X className="h-3.5 w-3.5" /></button>
                      </div>
                    </div>
                    <div className="grid gap-1.5 text-xs">
                      {Object.entries(aiCoverResult).filter(([, v]) => v != null && v !== "" && !Array.isArray(v)).map(([key, value]) => (
                        <div key={key} className="flex gap-2">
                          <span className="w-20 shrink-0 text-muted sm:w-24">{key}:</span>
                          <span className="text-foreground">{String(value)}</span>
                        </div>
                      ))}
                    </div>
                    {Array.isArray((aiCoverResult as Record<string, unknown>).tags) && ((aiCoverResult as Record<string, unknown>).tags as string[]).length > 0 && (
                      <div className="mt-2 flex flex-wrap gap-1">
                        {((aiCoverResult as Record<string, unknown>).tags as string[]).map((tag: string) => (
                          <span key={tag} className="rounded bg-purple-500/15 px-1.5 py-0.5 text-[10px] text-purple-300">{tag}</span>
                        ))}
                      </div>
                    )}
                  </div>
                )}
              </div>
              <div className="mt-5 max-w-3xl border-t border-border/50 pt-5">
                <WorkCategories key={series.id} categories={series.categories || []} canEdit={!!series.canManage} onSave={async (slugs) => {
                  const categories = await setSeriesCategories(series.id, slugs);
                  setDetail((current) => current?.series.id === series.id ? { ...current, series: { ...current.series, categories } } : current);
                }} />
              </div>
              <div className="mt-5 max-w-3xl space-y-3 border-t border-border/50 pt-5">
                <h2 className="flex items-center gap-1.5 text-xs font-medium text-muted"><Tag className="h-3.5 w-3.5" />标签</h2>
                <div className="flex flex-wrap gap-1.5">
                  {series.tags.map((tag) => (
                    <span key={tag.id} style={getTagColorStyle(tag.color)} className="inline-flex items-center gap-1 rounded-full bg-accent/10 px-2.5 py-1 text-xs text-accent">
                      <Link href={tagFilterHref(tag.name)} className="rounded-sm transition-opacity hover:opacity-75 focus-visible:outline-2 focus-visible:outline-offset-2">{tag.name}</Link>
                      {series.canManage && <button type="button" disabled={tagSaving} aria-label={`移除标签 ${tag.name}`} onClick={() => void saveTags(series.tags.filter((item) => item.id !== tag.id).map((item) => item.name))} className="rounded-full p-0.5 hover:bg-accent/15 disabled:opacity-40"><X className="h-3 w-3" /></button>}
                    </span>
                  ))}
                  {series.tags.length === 0 && <span className="text-xs text-muted/60">暂无标签</span>}
                </div>
                {series.canManage && <form onSubmit={(event) => { event.preventDefault(); addTags(); }} className="flex max-w-xl gap-2">
                  <input aria-label="添加标签" value={newTag} disabled={tagSaving} onChange={(event) => setNewTag(event.target.value)} placeholder="添加标签，多个用逗号分隔" className="min-w-0 flex-1 rounded-lg border border-border bg-background px-3 py-2 text-xs outline-none focus:border-accent disabled:opacity-50" />
                  <button type="submit" disabled={tagSaving || !newTag.trim()} className="inline-flex items-center gap-1 rounded-lg bg-accent px-3 py-2 text-xs text-white disabled:opacity-40">{tagSaving ? <Loader2 className="h-3.5 w-3.5 animate-spin" /> : <Plus className="h-3.5 w-3.5" />}添加</button>
                </form>}
              </div>
            </div>
          </div>
        </section>

        {(detail.sections.length > 0 || detail.unsectioned.length > 0) && (
          <nav className="mt-6 flex gap-2 overflow-x-auto pb-1">
            <button onClick={() => setActiveSection("all")} className={`shrink-0 rounded-full px-4 py-2 text-sm ${activeSection === "all" ? "bg-accent text-white" : "bg-card text-muted"}`}>全部 {allItems.length}</button>
            {detail.unsectioned.length > 0 && <button onClick={() => setActiveSection("unsectioned")} className={`shrink-0 rounded-full px-4 py-2 text-sm ${activeSection === "unsectioned" ? "bg-accent text-white" : "bg-card text-muted"}`}>未分季 {detail.unsectioned.length}</button>}
            {detail.sections.map((section) => <button key={section.id} onClick={() => setActiveSection(section.id)} className={`shrink-0 rounded-full px-4 py-2 text-sm ${activeSection === section.id ? "bg-accent text-white" : "bg-card text-muted"}`}>{section.title} {section.items.length}</button>)}
          </nav>
        )}

        {manageStructure && (
          <div className="mt-5 flex items-center justify-between rounded-2xl border border-accent/30 bg-accent/5 px-4 py-3">
            <div><p className="text-sm font-medium text-foreground">结构管理模式</p><p className="text-xs text-muted">可调整季归属与顺序；保存后自动锁定，后续扫描不会覆盖。</p></div>
            <div className="flex gap-2"><button onClick={() => setManageStructure(false)} className="rounded-lg px-3 py-2 text-sm text-muted">取消</button><button onClick={saveStructure} disabled={busy} className="flex items-center gap-1.5 rounded-lg bg-accent px-3 py-2 text-sm text-white"><Check className="h-4 w-4" />保存结构</button></div>
          </div>
        )}

        <section className="mt-6">
          <div className="mb-3 flex flex-wrap items-center justify-between gap-2">
            <div className="flex items-center gap-2">
              <h2 className="text-base font-semibold">阅读单元</h2>
              <span className="text-xs text-muted">{visibleItems.length} 项</span>
            </div>
            {isAdmin && (
              <div className="flex flex-wrap items-center gap-2">
                {chapterBatchMode ? (
                  <>
                    <span className="text-xs text-muted">
                      已选 <span className="font-semibold text-accent">{selectedChapterIds.size}</span> 项（Shift+点击可连选）
                    </span>
                    <button
                      type="button"
                      onClick={selectAllVisibleChapters}
                      className="flex h-8 items-center gap-1 rounded-lg bg-card px-2.5 text-xs text-foreground hover:bg-card-hover"
                    >
                      <CheckCheck className="h-3.5 w-3.5" />
                      全选本页
                    </button>
                    <button
                      type="button"
                      onClick={invertVisibleChapters}
                      className="flex h-8 items-center gap-1 rounded-lg bg-card px-2.5 text-xs text-foreground hover:bg-card-hover"
                    >
                      反选
                    </button>
                    <button
                      type="button"
                      disabled={selectedChapterIds.size === 0}
                      onClick={() => {
                        setDeleteFilesOption(false);
                        setDeleteConfirmMode("chapters");
                      }}
                      className="flex h-8 items-center gap-1 rounded-lg bg-red-500/90 px-3 text-xs font-medium text-white hover:bg-red-600 disabled:opacity-40"
                    >
                      <Trash2 className="h-3.5 w-3.5" />
                      删除选中 ({selectedChapterIds.size})
                    </button>
                    <button
                      type="button"
                      onClick={() => {
                        setChapterBatchMode(false);
                        setSelectedChapterIds(new Set());
                        lastSelectedChapterIdRef.current = null;
                      }}
                      className="flex h-8 items-center rounded-lg border border-border/60 px-2.5 text-xs text-muted hover:text-foreground"
                    >
                      取消
                    </button>
                  </>
                ) : (
                  <button
                    type="button"
                    onClick={() => {
                      setManageStructure(false);
                      setChapterBatchMode(true);
                    }}
                    className="flex h-8 items-center gap-1.5 rounded-lg border border-border/60 bg-card/60 px-3 text-xs text-muted hover:text-foreground"
                  >
                    <CheckSquare className="h-3.5 w-3.5" />
                    批量管理删除
                  </button>
                )}
              </div>
            )}
          </div>
          <div className={viewMode === "grid" ? "grid grid-cols-2 gap-3 sm:grid-cols-3 md:grid-cols-4 lg:grid-cols-5" : "space-y-2"}>
            {visibleItems.map((item, index) => {
              const progress = itemProgress(item);
              const finished = isFinished(item);
              const isSelected = selectedChapterIds.has(item.comic.id);
              const draft = draftItems[item.comic.id] || { sectionId: item.sectionId || "", sortIndex: item.sortIndex };
              const editions = item.editions && item.editions.length > 1 ? item.editions : [];
              const formatSummary = item.formats && item.formats.length > 1
                ? `${item.formats[0]} +${item.formats.length - 1}`
                : (item.format || "");
              if (viewMode === "grid") {
                return (
                  <div
                    key={item.comic.id}
                    onClick={(e) => {
                      if (!chapterBatchMode) return;
                      e.preventDefault();
                      toggleChapterSelect(item.comic.id, e.shiftKey);
                    }}
                    className={`overflow-hidden rounded-2xl border bg-card/65 transition-all ${
                      chapterBatchMode ? "cursor-pointer select-none" : ""
                    } ${isSelected ? "border-accent ring-2 ring-accent/60" : "border-border/50"}`}
                  >
                    <Link
                      href={readerURL(item)}
                      onClick={(e) => {
                        if (chapterBatchMode) e.preventDefault();
                      }}
                      className="group block"
                    >
                      <div className="relative aspect-[5/7] overflow-hidden bg-background">
                        <img src={item.comic.coverUrl} alt={item.comic.title} className="h-full w-full object-cover transition-transform duration-300 group-hover:scale-[1.03]" />
                        {chapterBatchMode ? (
                          <span className={`absolute left-2 top-2 flex h-5 w-5 items-center justify-center rounded-md border ${isSelected ? "border-accent bg-accent text-white" : "border-white/70 bg-black/50 text-transparent"}`}>
                            <Check className="h-3.5 w-3.5" />
                          </span>
                        ) : (
                          <span className="absolute left-2 top-2 rounded-full bg-black/65 px-2 py-1 text-[10px] text-white">{finished ? "已读" : progress > 0 ? `${Math.round(progress)}%` : "未读"}</span>
                        )}
                        {formatSummary && (
                          <span className="absolute right-2 top-2 rounded-md bg-black/65 px-1.5 py-0.5 text-[10px] font-medium text-white backdrop-blur-sm">
                            {formatSummary}
                          </span>
                        )}
                        <div className="absolute inset-x-0 bottom-0 h-1 bg-black/35"><div className="h-full bg-accent" style={{ width: `${progress}%` }} /></div>
                      </div>
                      <div className="p-3"><p className="line-clamp-2 text-sm font-medium text-foreground">{item.displayLabel || item.comic.title}</p><p className="mt-1 text-[11px] text-muted">{item.comic.pageCount || 0} 页</p></div>
                    </Link>
                    {editions.length > 1 && (
                      <div className="flex flex-wrap gap-1 border-t border-border/40 px-2.5 py-2">
                        {editions.map((ed) => (
                          <Link
                            key={ed.comicId}
                            href={readerURLFor(ed.comicId, ed.fileLocation?.filename, item.comic.type)}
                            className={`rounded-md px-1.5 py-0.5 text-[10px] font-medium transition-colors ${
                              ed.isPreferred || ed.isCurrent
                                ? "bg-accent/15 text-accent ring-1 ring-accent/30"
                                : "bg-background/80 text-muted hover:text-foreground"
                            }`}
                            title={ed.editionLabel ? `${ed.format} (${ed.editionLabel})` : ed.format}
                          >
                            {ed.format}{ed.editionLabel ? ` · ${ed.editionLabel}` : ""}
                          </Link>
                        ))}
                      </div>
                    )}
                    {manageStructure && <div className="border-t border-border/50 p-2"><select value={draft.sectionId} onChange={(event: ChangeEvent<HTMLSelectElement>) => setDraftItems((previous) => ({ ...previous, [item.comic.id]: { ...draft, sectionId: event.target.value } }))} className="h-8 w-full rounded-lg bg-background px-2 text-xs"><option value="">未分季</option>{detail.sections.map((section) => <option key={section.id} value={section.id}>{section.title}</option>)}</select></div>}
                  </div>
                );
              }
              return (
                <div
                  key={item.comic.id}
                  onClick={(e) => {
                    if (!chapterBatchMode) return;
                    e.preventDefault();
                    toggleChapterSelect(item.comic.id, e.shiftKey);
                  }}
                  className={`flex items-center gap-3 rounded-2xl border bg-card/60 p-2.5 sm:p-3 transition-all ${
                    chapterBatchMode ? "cursor-pointer select-none" : ""
                  } ${isSelected ? "border-accent ring-2 ring-accent/60" : "border-border/50"}`}
                >
                  {chapterBatchMode && (
                    <span className={`flex h-5 w-5 shrink-0 items-center justify-center rounded-md border ${isSelected ? "border-accent bg-accent text-white" : "border-muted/60 bg-background text-transparent"}`}>
                      <Check className="h-3.5 w-3.5" />
                    </span>
                  )}
                  <Link
                    href={readerURL(item)}
                    onClick={(e) => {
                      if (chapterBatchMode) e.preventDefault();
                    }}
                    className="relative h-20 w-14 shrink-0 overflow-hidden rounded-lg bg-background"
                  >
                    <img src={item.comic.coverUrl} alt={item.comic.title} className="h-full w-full object-cover" /><div className="absolute inset-x-0 bottom-0 h-1 bg-black/35"><div className="h-full bg-accent" style={{ width: `${progress}%` }} /></div>
                  </Link>
                  <div className="min-w-0 flex-1">
                    <Link
                      href={readerURL(item)}
                      onClick={(e) => {
                        if (chapterBatchMode) e.preventDefault();
                      }}
                      className="block"
                    >
                      <p className="truncate text-sm font-medium text-foreground">{item.displayLabel || item.comic.title}</p>
                      <p className="mt-1 text-xs text-muted">{item.comic.pageCount || 0} 页 · {formatFileSize(item.comic.fileSize || 0)} · {finished ? "已读" : progress > 0 ? `阅读至 ${Math.round(progress)}%` : "未读"}</p>
                    </Link>
                    {editions.length > 1 && (
                      <div className="mt-1.5 flex flex-wrap items-center gap-1.5">
                        {editions.map((ed) => (
                          <Link
                            key={ed.comicId}
                            href={readerURLFor(ed.comicId, ed.fileLocation?.filename, item.comic.type)}
                            className={`inline-flex items-center gap-1 rounded-md px-2 py-0.5 text-[11px] font-medium transition-colors ${
                              ed.isPreferred || ed.isCurrent
                                ? "bg-accent/15 text-accent ring-1 ring-accent/30"
                                : "bg-background/80 text-muted hover:bg-card hover:text-foreground"
                            }`}
                          >
                            <span>{ed.format}</span>
                            {ed.editionLabel && <span className="opacity-75">· {ed.editionLabel}</span>}
                          </Link>
                        ))}
                      </div>
                    )}
                  </div>
                  {manageStructure ? <div className="flex items-center gap-1"><select value={draft.sectionId} onChange={(event: ChangeEvent<HTMLSelectElement>) => setDraftItems((previous) => ({ ...previous, [item.comic.id]: { ...draft, sectionId: event.target.value } }))} className="h-8 max-w-32 rounded-lg bg-background px-2 text-xs"><option value="">未分季</option>{detail.sections.map((section) => <option key={section.id} value={section.id}>{section.title}</option>)}</select><button onClick={() => moveDraft(item.comic.id, -1)} disabled={index === 0} className="rounded-md p-1.5 text-muted disabled:opacity-30"><ChevronUp className="h-4 w-4" /></button><button onClick={() => moveDraft(item.comic.id, 1)} disabled={index === visibleItems.length - 1} className="rounded-md p-1.5 text-muted disabled:opacity-30"><ChevronDown className="h-4 w-4" /></button></div> : <div className="flex items-center gap-1.5"><Link href={`/comic/${item.comic.id}`} className="rounded-xl border border-border/50 px-2.5 py-2 text-xs text-muted hover:text-foreground">详情</Link><Link href={readerURL(item)} className="rounded-xl bg-accent/10 px-3 py-2 text-xs font-medium text-accent">阅读</Link></div>}
                </div>
              );
            })}
          </div>
        </section>
      </div>

      {isAdmin && showScraper && (
        <div className="fixed inset-0 z-[60] flex items-center justify-center bg-black/60 px-4" onClick={() => setShowScraper(false)}>
          <div className="max-h-[85vh] w-full max-w-2xl overflow-y-auto rounded-lg border border-border bg-card shadow-2xl" onClick={(event) => event.stopPropagation()}>
            <div className="sticky top-0 z-10 flex items-center justify-between border-b border-border bg-card px-5 py-3">
              <div className="flex items-center gap-2">
                <Sparkles className="h-4 w-4 text-purple-400" />
                <h2 className="text-base font-semibold text-foreground">目录作品元数据刮削</h2>
              </div>
              <button onClick={() => setShowScraper(false)} className="flex h-8 w-8 items-center justify-center rounded-lg text-muted hover:bg-card-hover" title="关闭">
                <X className="h-4 w-4" />
              </button>
            </div>
            <div className="p-5">
              <GroupMetadataSearch
                key={series.id}
                seriesId={series.id}
                groupName={series.title}
                contentType={series.contentType}
                onApplied={async (success) => {
                  if (success) await load();
                }}
              />
            </div>
          </div>
        </div>
      )}

      {isAdmin && deleteConfirmMode && (
        <>
          <div
            className="fixed inset-0 z-[70] bg-black/60 backdrop-blur-sm animate-backdrop-in"
            onClick={() => {
              if (!deleting) setDeleteConfirmMode(null);
            }}
          />
          <div className="fixed left-1/2 top-1/2 z-[70] w-[calc(100%-2rem)] max-w-md -translate-x-1/2 -translate-y-1/2 rounded-2xl border border-border bg-card p-6 shadow-2xl animate-modal-in">
            <h3 className="text-lg font-semibold text-foreground">
              {deleteConfirmMode === "series" ? "删除整部作品" : `删除选中的 ${selectedChapterIds.size} 个阅读单元`}
            </h3>
            <p className="mt-2 text-sm text-muted">
              {deleteConfirmMode === "series"
                ? `即将删除《${series.title}》（共 ${series.itemCount} 个阅读单元）。请选择删除方式：`
                : `即将从《${series.title}》中删除已选中的 ${selectedChapterIds.size} 个文件/章节。请选择删除方式：`}
            </p>
            <div className="mt-4 space-y-2">
              <label
                className="flex cursor-pointer items-center gap-3 rounded-lg border border-border/60 p-3 transition-colors hover:bg-card/80"
                onClick={() => setDeleteFilesOption(false)}
              >
                <div className={`flex h-4 w-4 items-center justify-center rounded-full border-2 ${!deleteFilesOption ? "border-accent" : "border-muted/50"}`}>
                  {!deleteFilesOption && <div className="h-2 w-2 rounded-full bg-accent" />}
                </div>
                <div>
                  <div className="text-sm font-medium text-foreground">仅移除记录</div>
                  <div className="text-xs text-muted">从书库移除并忽略自动扫描，保留磁盘文件</div>
                </div>
              </label>
              <label
                className="flex cursor-pointer items-center gap-3 rounded-lg border border-red-500/30 p-3 transition-colors hover:bg-red-500/5"
                onClick={() => setDeleteFilesOption(true)}
              >
                <div className={`flex h-4 w-4 items-center justify-center rounded-full border-2 ${deleteFilesOption ? "border-red-500" : "border-muted/50"}`}>
                  {deleteFilesOption && <div className="h-2 w-2 rounded-full bg-red-500" />}
                </div>
                <div>
                  <div className="text-sm font-medium text-red-400">同时删除磁盘源文件</div>
                  <div className="text-xs text-muted">彻底删除对应磁盘源文件，并自动清理变空的子目录（不可恢复）</div>
                </div>
              </label>
            </div>
            <div className="mt-5 flex justify-end gap-3">
              <button
                type="button"
                disabled={deleting}
                onClick={() => {
                  setDeleteConfirmMode(null);
                  setDeleteFilesOption(false);
                }}
                className="rounded-lg bg-card px-4 py-2 text-sm text-foreground disabled:opacity-50"
              >
                取消
              </button>
              <button
                type="button"
                disabled={deleting}
                onClick={handleConfirmDelete}
                className={`rounded-lg px-4 py-2 text-sm font-medium text-white disabled:opacity-50 ${deleteFilesOption ? "bg-red-600 hover:bg-red-700" : "bg-red-500 hover:bg-red-600"}`}
              >
                {deleting ? "删除中..." : deleteFilesOption ? "删除源文件" : "确认删除"}
              </button>
            </div>
          </div>
        </>
      )}
    </main>
  );
}
