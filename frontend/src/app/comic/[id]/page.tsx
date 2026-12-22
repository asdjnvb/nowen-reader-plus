"use client";

import { useState, useCallback, useEffect, useMemo, useRef } from "react";
import { useParams, useRouter } from "next/navigation";
import Image from "next/image";
import LazyImage from "@/components/LazyImage";
import DetailAmbientBackdrop from "@/components/DetailAmbientBackdrop";
import Link from "next/link";
import {
  useComicDetail,
  setReadingStatus,
  toggleComicFavorite,
  updateComicRating,
  deleteComicById,
  useCategories,
  addComicCategories,
  removeComicCategory,
  clearAllComicCategories,
  updateComicMetadata,
  renameComicFile,
  moveComicToLibrary,
  ApiCategory,
} from "@/hooks/useComics";
import type { ComicMetadataUpdate } from "@/hooks/useComics";
import { useAuth } from "@/lib/auth-context";
import { calculateStoredReadingProgress, getReadingPageNumber, isStoredReadingFinished } from "@/lib/progress";
import {
  ArrowLeft,
  Heart,
  Star,
  Tag,
  X,
  Plus,
  BookOpen,
  Clock,
  HardDrive,
  Calendar,
  Layers,
  Trash2,
  Play,
  User,
  Globe,
  Database,
  ImagePlus,
  RefreshCw,
  Download,
  Share2,
  Languages,
  Pencil,
  Check,
  Save,
  FolderOpen,
  FolderInput,
  Loader2,
  ChevronDown,
} from "lucide-react";
import { useTranslation, useLocale } from "@/lib/i18n";
import ForbiddenPage from "@/components/ForbiddenPage";
import OnlineImportDialog from "@/components/OnlineImportDialog";
import ComicShareDialog from "@/components/ComicShareDialog";
import ModalDialog from "@/components/ModalDialog";
import PublisherPickerDialog, { type PublisherOption } from "@/components/PublisherPickerDialog";
import { fetchAccessibleLibraries, type Library as ApiLibrary } from "@/api/libraries";
import { useToast } from "@/components/Toast";
import { MetadataScrapePanel } from "@/components/MetadataScrapePanel";
import { SimilarComics } from "@/components/Recommendations";
import { fetchGroupedComicMap, fetchGroupDetail } from "@/api/groups";
import type { ComicGroupDetail, GroupComicItem } from "@/hooks/useComicTypes";
import { invalidateSwCache } from "@/lib/pwa";
import { invalidateComicsCache } from "@/hooks/useComicList";
import { useSyncEvent } from "@/hooks/useSyncEvent";
import PdfRendererBanner from "@/components/PdfRendererBanner";
import CategoryCreateInput from "@/components/CategoryCreateInput";
import {
  emitMetadataUpdated,
  emitCategoriesUpdated,
  emitScrapeApplied,
} from "@/lib/sync-event";
import { formatFileSize, getReaderUrl, getDetailUrl, isNovelComic } from "@/lib/comic-utils";
import { apiPath } from "@/lib/base-path";
import { tagFilterHref, authorFilterHref, publisherFilterHref, categoryFilterHref, genreFilterHref, stripAuthorLabel } from "@/lib/tag-navigation";
import { isOnlineComicId, onlineComicId, onlineInstanceId } from "@/lib/online-id";
import SourceAlternativesList from "@/components/SourceAlternativesList";
import {
  cancelChapterCache,
  fetchAlternativeChapters,
  fetchChapterCacheStatus,
  fetchOnlineAlternatives,
  fetchOnlineBook,
  startChapterCache,
  type ChapterCacheStatus,
  type OnlineBookMeta,
  type SourceHit,
} from "@/api/sources";
import {
  clearAlternativesCache,
  loadAlternativesCache,
  needsChapterInfo,
  saveAlternativesCache,
  shouldEnrichChapters,
} from "@/lib/source-alternatives-cache";

// 把相对路径拆成 目录 / 文件名主体 / 扩展名；图片文件夹漫画以 "/" 结尾，整体作为文件夹名。
function splitComicFileName(relPath: string) {
  const rel = (relPath || "").replace(/\\/g, "/");
  const isFolder = rel.endsWith("/");
  const clean = rel.replace(/\/+$/, "");
  const slash = clean.lastIndexOf("/");
  const dir = slash >= 0 ? clean.slice(0, slash) : "";
  const base = slash >= 0 ? clean.slice(slash + 1) : clean;
  const dot = isFolder ? -1 : base.lastIndexOf(".");
  const stem = dot > 0 ? base.slice(0, dot) : base;
  const ext = dot > 0 ? base.slice(dot) : "";
  return { rel, isFolder, dir, base, stem, ext };
}

export default function ComicDetailPage() {
  const params = useParams();
  const router = useRouter();
  const comicId = params.id as string;
  const t = useTranslation();
  const { locale } = useLocale();
  const { user } = useAuth();
  const isAdmin = user?.role === "admin";
  const toast = useToast();

  function formatDuration(seconds: number) {
    if (seconds < 60) return t.duration.seconds.replace("{n}", String(seconds));
    if (seconds < 3600) return t.duration.minutes.replace("{m}", String(Math.floor(seconds / 60))).replace("{s}", String(seconds % 60));
    const h = Math.floor(seconds / 3600);
    const m = Math.floor((seconds % 3600) / 60);
    return t.duration.hours.replace("{h}", String(h)).replace("{m}", String(m));
  }

  const { comic, loading, error: comicError, statusCode, refetch } = useComicDetail(comicId);
  const canManage = isAdmin || !!(comic as any)?.canManage; // use as any to suppress TS error for now, since it might not be in ComicData yet
  const { categories: allCategories, loaded: categoriesLoaded, refetch: refetchCategories, initCategories } = useCategories();

  // 监听来自刮削页面/其他标签页的同步事件，自动刷新数据
  useSyncEvent(comicId, (event) => {
    // 收到同步事件时自动刷新详情数据
    refetch();
    if (event.type === "categories_updated") {
      refetchCategories();
    }
  }, { ignoreSource: "detail" });

  // 查询当前漫画所属的合集
  useEffect(() => {
    if (!comicId) return;
    let cancelled = false;
    const loadGroups = async () => {
      setGroupsLoading(true);
      try {
        const map = await fetchGroupedComicMap();
        const groupIds = map[comicId];
        if (!groupIds || groupIds.length === 0) {
          setComicGroups([]);
          return;
        }
        // 并行获取所有分组详情
        const details = await Promise.all(groupIds.map(id => fetchGroupDetail(id)));
        if (!cancelled) {
          setComicGroups(
            details.filter((d): d is ComicGroupDetail => d !== null).map(d => ({
              id: d.id,
              name: d.name,
              coverUrl: d.coverUrl,
              comicCount: d.comicCount,
              comics: d.comics,
            }))
          );
        }
      } catch {
        // ignore
      } finally {
        if (!cancelled) setGroupsLoading(false);
      }
    };
    loadGroups();
    return () => { cancelled = true; };
  }, [comicId]);

  const [showDeleteConfirm, setShowDeleteConfirm] = useState(false);
  const [deleteFilesOption, setDeleteFilesOption] = useState(false);
  const [showCategoryPicker, setShowCategoryPicker] = useState(false);
  const [showCoverMenu, setShowCoverMenu] = useState(false);
  const [coverUrlInput, setCoverUrlInput] = useState("");
  const [showCoverUrlInput, setShowCoverUrlInput] = useState(false);
  const [coverLoading, setCoverLoading] = useState(false);
  const [coverKey, setCoverKey] = useState(() => Date.now()); // unique per page load to bust SW cache
  const coverFileRef = useRef<HTMLInputElement>(null);
  const [showCoverPicker, setShowCoverPicker] = useState(false);
  const [coverPickerPages, setCoverPickerPages] = useState<number>(0);
  const [coverPickerMode, setCoverPickerMode] = useState<"page" | "embedded">("page");
  const [embeddedImages, setEmbeddedImages] = useState<{ index: number; path: string }[]>([]);
  const [metadataTranslating, setMetadataTranslating] = useState(false);
  const [translateEngine, setTranslateEngine] = useState<string>("");
  const [showEngineMenu, setShowEngineMenu] = useState(false);
  const [translateEngines, setTranslateEngines] = useState<{id: string; name: string; available: boolean; speed: string; quality: string}[]>([]);
  const [lastTranslateEngine, setLastTranslateEngine] = useState<string>("");

  // ── 在线书源：最新章节 + 切换书源 ────────────────────────────────
  // 在线书没有本地文件，「页数」其实是章节数，删除动作也不涉及磁盘文件。
  const isOnline = isOnlineComicId(comicId);
  const [onlineMeta, setOnlineMeta] = useState<OnlineBookMeta | null>(null);
  const [alternatives, setAlternatives] = useState<SourceHit[]>([]);
  const [sourcesLoading, setSourcesLoading] = useState(false);
  const [sourcesSearched, setSourcesSearched] = useState(false);
  const [chaptersLoading, setChaptersLoading] = useState(false);
  const alternativesRef = useRef<SourceHit[]>([]);

  // 在线书的离线缓存：书库里的在线书同样可以整本缓存，不必回到在线详情页。
  const [cacheStatus, setCacheStatus] = useState<ChapterCacheStatus | null>(null);
  const [cacheBusy, setCacheBusy] = useState(false);
  const [importOpen, setImportOpen] = useState(false);
  const [cacheTick, setCacheTick] = useState(0);

  // 下载原文件（仅本地书籍）。
  const [exporting, setExporting] = useState(false);
  // 只读分享弹窗
  const [shareOpen, setShareOpen] = useState(false);

  useEffect(() => {
    alternativesRef.current = alternatives;
  }, [alternatives]);

  // 「最新章节」来自书源快照；书库里的在线书走持久缓存，不会重新去抓上游。
  useEffect(() => {
    if (!isOnline || !comicId) return;
    let cancelled = false;
    fetchOnlineBook(comicId)
      .then((detail) => {
        if (!cancelled) setOnlineMeta(detail.meta ?? null);
      })
      .catch(() => undefined);
    return () => {
      cancelled = true;
    };
  }, [isOnline, comicId]);

  // 缓存进度：进入页面先取一次；有任务在跑时每 2 秒刷新，任务结束后停止轮询。
  useEffect(() => {
    if (!isOnline || !comicId) return;
    let cancelled = false;
    fetchChapterCacheStatus(comicId)
      .then((status) => {
        if (!cancelled) setCacheStatus(status);
      })
      .catch(() => undefined);
    return () => {
      cancelled = true;
    };
  }, [isOnline, comicId, cacheTick]);

  useEffect(() => {
    if (cacheStatus?.job?.status !== "running") return;
    const timer = window.setInterval(() => setCacheTick((tick) => tick + 1), 2000);
    return () => window.clearInterval(timer);
  }, [cacheStatus?.job?.status]);

  const handleCacheAll = useCallback(async () => {
    if (!comicId || cacheBusy) return;
    if (!isNovelComic(comic ?? {})) {
      const confirmed = window.confirm(
        "漫画全本缓存会下载大量图片，可能占用较多磁盘空间且耗时较长。确定继续吗？",
      );
      if (!confirmed) return;
    }
    setCacheBusy(true);
    try {
      await startChapterCache(comicId, "all");
      setCacheTick((tick) => tick + 1);
      toast.success("已开始后台缓存，可继续浏览其它页面");
    } catch (cacheError) {
      toast.error(cacheError instanceof Error ? cacheError.message : "启动缓存失败");
    } finally {
      setCacheBusy(false);
    }
  }, [comicId, cacheBusy, comic, toast]);

  const handleCancelCache = useCallback(async () => {
    if (!comicId || cacheBusy) return;
    setCacheBusy(true);
    try {
      await cancelChapterCache(comicId);
      setCacheTick((tick) => tick + 1);
      toast.success("已取消缓存任务");
    } catch (cacheError) {
      toast.error(cacheError instanceof Error ? cacheError.message : "取消失败");
    } finally {
      setCacheBusy(false);
    }
  }, [comicId, cacheBusy, toast]);

  /**
   * 下载原文件。先用 1 字节 Range 请求探测权限，
   * 通过后再交给浏览器直接下载，避免大文件在 JS 里堆成 Blob。
   */
  const handleExport = useCallback(
    async () => {
      if (!comic?.id || exporting) return;
      const href = apiPath(`/api/comics/${comic.id}/export?format=original`);
      setExporting(true);
      try {
        const probe = await fetch(href, {
          credentials: "include",
          headers: { Range: "bytes=0-0" },
        });
        if (!probe.ok && probe.status !== 206) {
          let message = `下载失败（HTTP ${probe.status}）`;
          try {
            const body = await probe.json();
            if (body?.error) message = body.error;
          } catch {
            // 非 JSON 响应，保留默认提示。
          }
          toast.error(message);
          return;
        }
        const link = document.createElement("a");
        link.href = href;
        link.rel = "noopener";
        document.body.appendChild(link);
        link.click();
        link.remove();
      } catch (exportError) {
        toast.error(exportError instanceof Error ? exportError.message : "下载失败");
      } finally {
        window.setTimeout(() => setExporting(false), 800);
      }
    },
    [comic?.id, exporting, toast],
  );

  /** 只为候选补「最新章节」，列表本身已经先渲染出来了。 */
  const enrichChapters = useCallback(async () => {
    if (!comicId) return;
    setChaptersLoading(true);
    try {
      const items = await fetchAlternativeChapters(comicId);
      if (items.length === 0) return;
      const byId = new Map(items.map((item) => [item.id, item]));
      const current = alternativesRef.current;
      if (current.length === 0) return;
      const next = current.map((hit) => {
        const extra = byId.get(onlineComicId(hit.instanceId, hit.book.id));
        if (!extra) return hit;
        return {
          ...hit,
          latestChapter: extra.latestChapter || hit.latestChapter,
          chapterCount: extra.chapterCount ?? hit.chapterCount,
        };
      });
      setAlternatives(next);
      saveAlternativesCache({
        bookId: comicId,
        title: comic?.title,
        author: comic?.author,
        hits: next,
        instanceName: onlineMeta?.instanceName,
        chaptersAt: Date.now(),
      });
    } catch {
      // 最新章节只是补充信息，拿不到就保持「—」，不影响换源。
    } finally {
      setChaptersLoading(false);
    }
  }, [comicId, comic?.title, comic?.author, onlineMeta?.instanceName]);

  const findSources = useCallback(
    async (force = false) => {
      if (!comicId || sourcesLoading) return;
      const title = comic?.title || "";
      const author = comic?.author || "";

      // 先用浏览器缓存秒开：详情页/阅读页/其它书源之间共用同一份结果。
      if (!force) {
        const cached = loadAlternativesCache({ bookId: comicId, title, author });
        if (cached) {
          setAlternatives(cached.hits);
          setSourcesSearched(true);
          if (shouldEnrichChapters(cached)) void enrichChapters();
          return;
        }
      } else {
        clearAlternativesCache({ bookId: comicId, title, author });
      }

      setSourcesLoading(true);
      try {
        const response = await fetchOnlineAlternatives(comicId, 8, force);
        const hits = response.alternatives || [];
        setAlternatives(hits);
        setSourcesSearched(true);
        saveAlternativesCache({
          bookId: comicId,
          title,
          author,
          hits,
          origin: response.origin,
          instanceName: response.instanceName,
        });
        if (needsChapterInfo(hits)) void enrichChapters();
      } catch (sourceError) {
        toast.error(sourceError instanceof Error ? sourceError.message : "查找其它书源失败");
      } finally {
        setSourcesLoading(false);
      }
    },
    [comicId, sourcesLoading, comic?.title, comic?.author, enrichChapters, toast],
  );

  // 回到详情页时若有缓存，直接显示上次的换源结果，不再等一次网络往返。
  useEffect(() => {
    if (!isOnline || !comic?.title) return;
    const cached = loadAlternativesCache({ bookId: comicId, title: comic.title, author: comic.author });
    if (!cached) return;
    setAlternatives(cached.hits);
    setSourcesSearched(true);
    if (shouldEnrichChapters(cached)) void enrichChapters();
  }, [isOnline, comicId, comic?.title, comic?.author, enrichChapters]);

  // 合集信息 state
  const [comicGroups, setComicGroups] = useState<{ id: number; name: string; coverUrl: string; comicCount: number; comics: GroupComicItem[] }[]>([]);
  const [groupsLoading, setGroupsLoading] = useState(false);

  // 标题编辑 state
  const [editingTitle, setEditingTitle] = useState(false);
  const [titleInput, setTitleInput] = useState("");
  const [titleSaving, setTitleSaving] = useState(false);

  // 元数据编辑 state
  const [editingMetadata, setEditingMetadata] = useState(false);
  const [metaForm, setMetaForm] = useState<ComicMetadataUpdate>({});
  const [metaSaving, setMetaSaving] = useState(false);
  const [writeBackToFile, setWriteBackToFile] = useState(false);
  // 元数据编辑表单里的「文件名」（文件漫画只编辑主体名、扩展名固定；图片文件夹漫画编辑整个文件夹名）
  const [metaFileName, setMetaFileName] = useState("");

  // 元数据编辑里的「原作」选择器：列表仅作辅助，接口失败不影响编辑与保存
  const [publisherOptions, setPublisherOptions] = useState<PublisherOption[]>([]);
  const [publisherOptionsLoading, setPublisherOptionsLoading] = useState(false);
  const [publisherPickerOpen, setPublisherPickerOpen] = useState(false);
  const [publisherSuggestOpen, setPublisherSuggestOpen] = useState(false);
  const [publisherSuggestIndex, setPublisherSuggestIndex] = useState(-1);

  // 输入「原作」时实时联想：按包含匹配，引用数多的在前，最多 8 项
  const publisherQuery = (metaForm.publisher || "").trim();
  const publisherSuggestions = useMemo(() => {
    const q = publisherQuery.toLowerCase();
    if (!q) return [];
    return publisherOptions
      .filter((item) => item.name.toLowerCase().includes(q) && item.name !== publisherQuery)
      .sort((a, b) => {
        const byCount = b.count - a.count;
        return byCount !== 0 ? byCount : a.name.localeCompare(b.name, "zh-CN");
      })
      .slice(0, 8);
  }, [publisherOptions, publisherQuery]);

  // 转移书库弹窗
  const [moveLibraryOpen, setMoveLibraryOpen] = useState(false);
  const [moveLibraries, setMoveLibraries] = useState<ApiLibrary[]>([]);
  const [moveLibrariesLoading, setMoveLibrariesLoading] = useState(false);
  const [moveTargetId, setMoveTargetId] = useState("");
  const [moveBusy, setMoveBusy] = useState(false);

  // Auto-init categories on first load
  useEffect(() => {
    if (categoriesLoaded && allCategories.length === 0) {
      initCategories(locale);
    }
  }, [categoriesLoaded, allCategories.length, initCategories, locale]);

  // 开始编辑标题
  const startEditTitle = useCallback(() => {
    if (comic) {
      setTitleInput(comic.title);
      setEditingTitle(true);
    }
  }, [comic]);

  // 保存标题
  const handleSaveTitle = useCallback(async () => {
    if (!titleInput.trim() || titleInput.trim() === comic?.title) {
      setEditingTitle(false);
      return;
    }
    setTitleSaving(true);
    try {
      const ok = await updateComicMetadata(comicId, { title: titleInput.trim() });
      if (ok) refetch();
    } finally {
      setTitleSaving(false);
      setEditingTitle(false);
    }
  }, [titleInput, comic?.title, comicId, refetch]);

  // 类型（标签）草稿：回车/逗号即把当前输入并入已选类型
  const [genreDraft, setGenreDraft] = useState("");
  const genreTokens = useMemo(
    () => (metaForm.genre || "").split(/[,，]/).map((g) => g.trim()).filter(Boolean),
    [metaForm.genre],
  );

  // 开始编辑元数据
  const startEditMetadata = useCallback(() => {
    if (comic) {
      setMetaForm({
        title: comic.title || "",
        author: comic.author || "",
        publisher: comic.publisher || "",
        year: comic.year ?? undefined,
        description: comic.description || "",
        language: comic.language || "",
        genre: comic.genre || "",
      });
      setMetaFileName(splitComicFileName(comic.relativePath || comic.filename || "").stem);
      setGenreDraft("");
      setPublisherSuggestOpen(false);
      setPublisherSuggestIndex(-1);
      setEditingMetadata(true);
    }
  }, [comic]);

  // 进入元数据编辑时静默拉取已有原作；列表仅作辅助，失败不影响编辑
  useEffect(() => {
    if (!editingMetadata) return;
    let cancelled = false;
    setPublisherOptionsLoading(true);
    fetch(apiPath("/api/publishers"))
      .then((res) => (res.ok ? res.json() : null))
      .then((data) => {
        if (cancelled || !data) return;
        const raw = (Array.isArray(data.publishers) ? data.publishers : []) as Array<{ name?: unknown; count?: unknown }>;
        const list: PublisherOption[] = raw
          .map((item) => ({
            name: typeof item?.name === "string" ? item.name.trim() : "",
            count: typeof item?.count === "number" ? item.count : 0,
          }))
          .filter((item: PublisherOption) => item.name.length > 0);
        setPublisherOptions(list);
      })
      .catch(() => {
        /* 辅助选择，失败忽略 */
      })
      .finally(() => {
        if (!cancelled) setPublisherOptionsLoading(false);
      });
    return () => {
      cancelled = true;
    };
  }, [editingMetadata]);

  // 把草稿里的类型（可一次多个，逗号分隔）并入已选列表并去重
  const commitGenreDraft = useCallback(
    (raw?: string) => {
      const parts = (raw ?? genreDraft).split(/[,，]/).map((g) => g.trim()).filter(Boolean);
      if (parts.length === 0) return;
      const next = [...genreTokens];
      for (const part of parts) {
        if (!next.includes(part)) next.push(part);
      }
      setMetaForm((prev) => ({ ...prev, genre: next.join(", ") }));
      setGenreDraft("");
    },
    [genreDraft, genreTokens],
  );

  const removeGenreToken = useCallback((token: string) => {
    setMetaForm((prev) => ({
      ...prev,
      genre: (prev.genre || "")
        .split(/[,，]/)
        .map((g) => g.trim())
        .filter((g) => g && g !== token)
        .join(", "),
    }));
  }, []);

  // 只有 zip / cbz / epub 能把元数据写回原文件
  const canWriteBack = useMemo(() => {
    const name = (comic?.filename || "").toLowerCase();
    return name.endsWith(".zip") || name.endsWith(".cbz") || name.endsWith(".epub");
  }, [comic?.filename]);

  // 当前磁盘文件信息（用于元数据表单里的「文件名」编辑）
  const fileInfo = useMemo(
    () => splitComicFileName(comic?.relativePath || comic?.filename || ""),
    [comic?.relativePath, comic?.filename]
  );

  // 保存元数据（未回车提交的类型草稿会一并保存）；文件名有改动时同时改名文件
  const handleSaveMetadata = useCallback(async () => {
    // 文件名校验（在线书源没有本地文件，不参与改名）
    const trimmedName = metaFileName.trim();
    if (!isOnline && trimmedName === "") {
      toast.error("文件名不能为空");
      return;
    }
    const nextFileName = fileInfo.isFolder ? trimmedName : `${trimmedName}${fileInfo.ext}`;
    const renameRequested = !isOnline && nextFileName !== fileInfo.base;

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
      const ok = await updateComicMetadata(comicId, form);
      if (!ok) return;

      // 修改文件名：只改文件名（不改目录），改名后漫画 ID 会变化
      let currentId = comicId;
      let renamedTo = "";
      if (renameRequested) {
        try {
          const renamed = await renameComicFile(comicId, nextFileName);
          currentId = renamed.id || comicId;
          renamedTo = renamed.filename || nextFileName;
          invalidateComicsCache();
        } catch (e: unknown) {
          toast.error((e as { message?: string })?.message || "修改文件名失败");
          refetch();
          return;
        }
      }

      if (writeBackToFile && canWriteBack) {
        try {
          const res = await fetch(apiPath(`/api/comics/${currentId}/metadata/write-back`), { method: "POST" });
          const data = await res.json().catch(() => ({}));
          if (res.ok) {
            toast.success(`已写入原文件${data?.file ? `：${data.file}` : ""}`);
          } else {
            toast.error(data?.error || "写入原文件失败");
          }
        } catch {
          toast.error("写入原文件失败");
        }
      }
      setWriteBackToFile(false);
      setEditingMetadata(false);
      if (renamedTo) {
        toast.success(`已重命名为 ${renamedTo.replace(/\/+$/, "").split("/").pop()}`);
        if (currentId !== comicId) {
          router.replace(`/comic/${encodeURIComponent(currentId)}`);
        } else {
          refetch();
        }
      } else {
        refetch();
      }
    } finally {
      setMetaSaving(false);
    }
  }, [canWriteBack, comicId, fileInfo, genreDraft, genreTokens, isOnline, metaFileName, metaForm, refetch, router, toast, writeBackToFile]);

  // 打开「转移书库」弹窗：加载当前用户可访问的书库列表
  const openMoveLibraryDialog = useCallback(async () => {
    setMoveLibraryOpen(true);
    setMoveTargetId("");
    setMoveLibrariesLoading(true);
    try {
      const libs = await fetchAccessibleLibraries();
      setMoveLibraries(libs);
    } catch {
      setMoveLibraries([]);
      toast.error("加载书库列表失败");
    } finally {
      setMoveLibrariesLoading(false);
    }
  }, [toast]);

  // 需要转移的目标书库：排除当前书库、无管理权限、已锁定或已禁用的书库
  const moveTargetLibraries = useMemo(
    () =>
      moveLibraries.filter(
        (lib) =>
          lib.id !== comic?.libraryId &&
          lib.canManage === true &&
          !lib.locked &&
          lib.enabled !== false
      ),
    [moveLibraries, comic?.libraryId]
  );

  // 确认转移：单本同盘移动到目标书库，ID 会变化，成功后跳转到新 ID
  const handleMoveToLibrary = useCallback(async () => {
    if (!moveTargetId) {
      toast.error("请选择目标书库");
      return;
    }
    setMoveBusy(true);
    try {
      const moved = await moveComicToLibrary(comicId, moveTargetId);
      invalidateComicsCache();
      setMoveLibraryOpen(false);
      const targetName = moveLibraries.find((lib) => lib.id === moveTargetId)?.name || "目标书库";
      toast.success(`已转移到「${targetName}」`);
      const nextId = moved.id || comicId;
      if (nextId !== comicId) {
        router.replace(`/comic/${encodeURIComponent(nextId)}`);
      } else {
        refetch();
      }
    } catch (e: unknown) {
      toast.error((e as { message?: string })?.message || "转移书库失败");
    } finally {
      setMoveBusy(false);
    }
  }, [comicId, moveLibraries, moveTargetId, refetch, router, toast]);

  const handleToggleFavorite = useCallback(async () => {
    try {
      await toggleComicFavorite(comicId);
      invalidateComicsCache();
      refetch();
    } catch (e: unknown) {
      if ((e as { status?: number })?.status === 403) {
        toast.error(t.common.noPermissionAction);
      }
    }
  }, [comicId, refetch, toast, t]);

  const handleRating = useCallback(
    async (newRating: number) => {
      const r = newRating === comic?.rating ? null : newRating;
      try {
        await updateComicRating(comicId, r);
        invalidateComicsCache();
        refetch();
      } catch (e: unknown) {
        if ((e as { status?: number })?.status === 403) {
          toast.error(t.common.noPermissionAction);
        }
      }
    },
    [comicId, comic?.rating, refetch, toast, t]
  );

  const handleReadingStatus = useCallback(
    async (status: string) => {
      try {
        await setReadingStatus(comicId, status);
        invalidateComicsCache();
        refetch();
      } catch (e: unknown) {
        if ((e as { status?: number })?.status === 403) {
          toast.error(t.common.noPermissionAction);
        } else if ((e as { status?: number })?.status === 401) {
          toast.error(t.common.noPermissionAction);
        } else {
          toast.error("Failed to update reading status");
        }
      }
    },
    [comicId, refetch, toast, t]
  );

  const handleAddCategory = useCallback(async (slug: string) => {
    await addComicCategories(comicId, [slug]);
    setShowCategoryPicker(false);
    refetch();
    refetchCategories();
    emitCategoriesUpdated(comicId, "detail", { action: "add", slug });
  }, [comicId, refetch, refetchCategories]);

  const handleRemoveCategory = useCallback(async (slug: string) => {
    await removeComicCategory(comicId, slug);
    refetch();
    refetchCategories();
    emitCategoriesUpdated(comicId, "detail", { action: "remove", slug });
  }, [comicId, refetch, refetchCategories]);

  // 一键清除所有分类
  const handleClearAllCategories = useCallback(async () => {
    if (!comic?.categories || comic.categories.length === 0) return;
    if (!window.confirm(t.comicDetail.clearAllCategoriesConfirm)) return;
    await clearAllComicCategories(comicId);
    refetch();
    refetchCategories();
    emitCategoriesUpdated(comicId, "detail", { action: "clear_all" });
  }, [comic?.categories, comicId, refetch, refetchCategories, t.comicDetail.clearAllCategoriesConfirm]);

  // Cover management handlers
  const handleCoverUpload = useCallback(async (e: React.ChangeEvent<HTMLInputElement>) => {
    const file = e.target.files?.[0];
    if (!file) return;
    setCoverLoading(true);
    try {
      const formData = new FormData();
      formData.append("file", file);
      const res = await fetch(apiPath(`/api/comics/${comicId}/cover`), { method: "POST", body: formData });
      if (res.ok) {
        invalidateSwCache(`/api/comics/${comicId}/thumbnail`);
        invalidateComicsCache();
        setCoverKey(Date.now());
        setShowCoverMenu(false);
      }
    } catch (err) {
      console.error("Cover upload failed:", err);
    } finally {
      setCoverLoading(false);
      if (coverFileRef.current) coverFileRef.current.value = "";
    }
  }, [comicId]);

  const handleCoverFromUrl = useCallback(async () => {
    if (!coverUrlInput.trim()) return;
    setCoverLoading(true);
    try {
      const res = await fetch(apiPath(`/api/comics/${comicId}/cover`), {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ url: coverUrlInput.trim() }),
      });
      if (res.ok) {
        invalidateSwCache(`/api/comics/${comicId}/thumbnail`);
        invalidateComicsCache();
        setCoverKey(Date.now());
        setShowCoverUrlInput(false);
        setCoverUrlInput("");
        setShowCoverMenu(false);
      }
    } catch (err) {
      console.error("Cover fetch failed:", err);
    } finally {
      setCoverLoading(false);
    }
  }, [comicId, coverUrlInput]);

  const handleCoverReset = useCallback(async () => {
    setCoverLoading(true);
    try {
      const res = await fetch(apiPath(`/api/comics/${comicId}/cover`), {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ reset: true }),
      });
      if (res.ok) {
        invalidateSwCache(`/api/comics/${comicId}/thumbnail`);
        invalidateComicsCache();
        setCoverKey(Date.now());
        setShowCoverMenu(false);
      }
    } catch (err) {
      console.error("Cover reset failed:", err);
    } finally {
      setCoverLoading(false);
    }
  }, [comicId]);

  const handleOpenCoverPicker = useCallback(async () => {
    setShowCoverMenu(false);
    // 打开弹框前刷新 coverKey，作为页面缩略图 URL 版本号，避开可能存在的坏 SW 缓存。
    setCoverKey(Date.now());
    const novel = isNovelComic(comic ?? {});
    try {
      if (novel) {
        // 小说类型：拉取内嵌图片列表
        const res = await fetch(apiPath(`/api/comics/${comicId}/embedded-images`));
        if (!res.ok) return;
        const data = await res.json();
        const imgs: { index: number; path: string }[] = data.images || [];
        if (imgs.length === 0) {
          alert((t.comicDetail as any)?.noEmbeddedImages || "该书未检测到内嵌图片");
          return;
        }
        setEmbeddedImages(imgs);
        setCoverPickerPages(imgs.length);
        setCoverPickerMode("embedded");
        setShowCoverPicker(true);
      } else {
        // 漫画/PDF：走页面列表
        const res = await fetch(apiPath(`/api/comics/${comicId}/pages`));
        if (!res.ok) return;
        const data = await res.json();
        setCoverPickerPages(data.totalPages || 0);
        setCoverPickerMode("page");
        setShowCoverPicker(true);
      }
    } catch {
      // ignore
    }
  }, [comicId, comic, t]);

  const handleSelectCoverPage = useCallback(async (pageIndex: number) => {
    setCoverLoading(true);
    try {
      const res = await fetch(apiPath(`/api/comics/${comicId}/cover`), {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ pageIndex }),
      });
      if (res.ok) {
        invalidateSwCache(`/api/comics/${comicId}/thumbnail`);
        invalidateComicsCache();
        setCoverKey(Date.now());
        setShowCoverPicker(false);
      }
    } catch (err) {
      console.error("Cover select failed:", err);
    } finally {
      setCoverLoading(false);
    }
  }, [comicId]);

  const handleSelectEmbeddedImage = useCallback(async (embeddedImageIndex: number) => {
    setCoverLoading(true);
    try {
      const res = await fetch(apiPath(`/api/comics/${comicId}/cover`), {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ embeddedImageIndex }),
      });
      if (res.ok) {
        invalidateSwCache(`/api/comics/${comicId}/thumbnail`);
        invalidateComicsCache();
        setCoverKey(Date.now());
        setShowCoverPicker(false);
      }
    } catch (err) {
      console.error("Cover embedded select failed:", err);
    } finally {
      setCoverLoading(false);
    }
  }, [comicId]);

  const handleCoverFromFirstPage = useCallback(async () => {
    setCoverLoading(true);
    setShowCoverMenu(false);
    try {
      const res = await fetch(apiPath(`/api/comics/${comicId}/cover`), {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ useFirstPage: true }),
      });
      if (res.ok) {
        invalidateSwCache(`/api/comics/${comicId}/thumbnail`);
        invalidateComicsCache();
        setCoverKey(Date.now());
      } else {
        const data = await res.json().catch(() => ({}));
        alert((data && data.error) || ((t.comicDetail as any)?.coverFirstPageFailed || "获取第一张图失败"));
      }
    } catch (err) {
      console.error("Cover first-page failed:", err);
    } finally {
      setCoverLoading(false);
    }
  }, [comicId, t]);

  const handleCoverFromPlatform = useCallback(async () => {
    if (!comic) return;
    setCoverLoading(true);
    setShowCoverMenu(false);
    try {
      // Use metadata search to find cover from platforms
      const res = await fetch(apiPath("/api/metadata/search"), {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          query: comic.title,
          sources: ["anilist", "bangumi", "mangadex", "kitsu"],
        }),
      });
      if (res.ok) {
        const data = await res.json();
        const results = data.results || [];
        // Find the first result with a cover URL
        for (const r of results) {
          if (r.coverUrl) {
            const coverRes = await fetch(apiPath(`/api/comics/${comicId}/cover`), {
              method: "POST",
              headers: { "Content-Type": "application/json" },
              body: JSON.stringify({ url: r.coverUrl }),
            });
            if (coverRes.ok) {
              invalidateSwCache(`/api/comics/${comicId}/thumbnail`);
              invalidateComicsCache();
              setCoverKey(Date.now());
              break;
            }
          }
        }
      }
    } catch (err) {
      console.error("Platform cover fetch failed:", err);
    } finally {
      setCoverLoading(false);
    }
  }, [comic, comicId]);

  const handleTranslateMetadata = useCallback(async (engine?: string) => {
    if (metadataTranslating) return;
    setMetadataTranslating(true);
    setShowEngineMenu(false);
    try {
      const res = await fetch(apiPath(`/api/comics/${comicId}/translate-metadata`), {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ targetLang: locale, engine: engine || translateEngine || "" }),
      });
      if (res.ok) {
        const data = await res.json();
        if (data.engine) setLastTranslateEngine(data.engine);
        refetch();
      }
    } catch {
      // ignore
    } finally {
      setMetadataTranslating(false);
    }
  }, [metadataTranslating, comicId, locale, refetch, translateEngine]);

  // 加载可用翻译引擎
  useEffect(() => {
    fetch(apiPath("/api/translate/engines"))
      .then(r => r.json())
      .then(data => {
        if (data.engines) setTranslateEngines(data.engines);
      })
      .catch(() => {});
  }, []);

  const handleDelete = useCallback(async () => {
    const result = await deleteComicById(comicId, deleteFilesOption, false);
    if (result.success) {
      setShowDeleteConfirm(false);
      setDeleteFilesOption(false);
      invalidateComicsCache();
      router.push("/books");
    } else {
      const msg = t.comicDetail?.deleteError || "删除失败：";
      alert(msg.replace("{{error}}", result.error || "Unknown error"));
    }
  }, [comicId, router, t, deleteFilesOption]);

  // 元数据操作按钮（编辑 / 翻译）：渲染在元数据卡片底部，紧跟「数据来源」之后靠左
  const metadataActions =
    !editingMetadata && canManage ? (
      <div className="flex flex-wrap items-center gap-1.5 sm:gap-2">
        <button
          onClick={startEditMetadata}
          className="flex items-center gap-1 rounded-md border border-border/40 bg-card/50 px-1.5 py-0.5 text-[10px] font-medium text-muted transition-all hover:text-foreground hover:border-border"
          title={t.metadata?.editMetadata || "Edit"}
        >
          <Pencil className="h-3 w-3" />
          <span>{t.metadata?.editMetadata || "Edit"}</span>
        </button>
        {!isOnline && comic?.libraryId && (
          <button
            onClick={() => void openMoveLibraryDialog()}
            className="flex items-center gap-1 rounded-md border border-border/40 bg-card/50 px-1.5 py-0.5 text-[10px] font-medium text-muted transition-all hover:text-foreground hover:border-border"
            title="转移书库"
          >
            <FolderInput className="h-3 w-3" />
            <span>转移书库</span>
          </button>
        )}
        <div className="relative">
          <div className="flex items-center gap-0">
            <button
              onClick={() => handleTranslateMetadata()}
              disabled={metadataTranslating}
              className="flex items-center gap-1 rounded-l-md border border-r-0 border-border/40 bg-card/50 px-1.5 py-0.5 text-[10px] font-medium text-muted transition-all hover:text-foreground hover:border-border disabled:opacity-50 disabled:pointer-events-none"
              title={t.metadata?.translateMetadata || "Translate Metadata"}
            >
              <Languages className="h-3 w-3" />
              <span>{metadataTranslating ? (t.metadata?.translatingMetadata || "Translating...") : (lastTranslateEngine ? `${t.metadata?.translateMetadata || "Translate"} (${lastTranslateEngine})` : (t.metadata?.translateMetadata || "Translate"))}</span>
            </button>
            <button
              onClick={() => setShowEngineMenu(!showEngineMenu)}
              disabled={metadataTranslating}
              className="flex items-center rounded-r-md border border-border/40 bg-card/50 px-1 py-0.5 text-[10px] text-muted transition-all hover:text-foreground hover:border-border disabled:opacity-50"
            >
              <ChevronDown className="h-3 w-3" />
            </button>
          </div>
          {showEngineMenu && (
            <div className="absolute top-full left-0 z-50 mt-1 min-w-[180px] rounded-lg border border-border bg-card shadow-lg">
              <div className="p-1.5">
                <div className="px-2 py-1 text-[10px] font-medium text-muted uppercase tracking-wider">翻译引擎</div>
                {translateEngines.map(eng => (
                  <button
                    key={eng.id}
                    onClick={() => { setTranslateEngine(eng.id); handleTranslateMetadata(eng.id); }}
                    disabled={!eng.available}
                    className="flex w-full items-center gap-2 rounded-md px-2 py-1.5 text-[11px] text-foreground transition-colors hover:bg-card-hover disabled:opacity-40 disabled:pointer-events-none"
                  >
                    <span className="flex-1 text-left">{eng.name}</span>
                    <span className={`text-[9px] px-1 py-0.5 rounded ${eng.speed === 'instant' ? 'bg-green-500/15 text-green-400' : eng.speed === 'fast' ? 'bg-blue-500/15 text-blue-400' : 'bg-yellow-500/15 text-yellow-400'}`}>
                      {eng.speed === 'instant' ? '极快' : eng.speed === 'fast' ? '快' : '慢'}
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
      </div>
    ) : null;

  if (loading) {
    return (
      <div className="min-h-screen bg-background">
        {/* Header skeleton */}
        <div className="sticky top-0 z-50 border-b border-border/50 bg-background/70 backdrop-blur-xl">
          <div className="mx-auto flex h-14 sm:h-16 max-w-5xl items-center gap-3 sm:gap-4 px-3 sm:px-6">
            <div className="skeleton-shimmer h-9 w-9 rounded-lg" />
            <div className="skeleton-shimmer h-5 w-48 rounded-md" />
          </div>
        </div>
        <main className="mx-auto max-w-5xl px-3 sm:px-6 py-4 sm:py-8">
          <div className="grid gap-5 sm:gap-8 md:grid-cols-[280px_1fr]">
            {/* Cover skeleton */}
            <div className="space-y-3 sm:space-y-4 mx-auto w-full max-w-[240px] md:max-w-none">
              <div className="skeleton-shimmer aspect-[5/7] w-full rounded-xl" />
              <div className="skeleton-shimmer h-12 w-full rounded-xl" />
              <div className="skeleton-shimmer h-10 w-full rounded-xl" />
            </div>
            {/* Info skeleton */}
            <div className="space-y-6">
              {/* Title */}
              <div className="space-y-2">
                <div className="skeleton-shimmer h-7 w-3/4 rounded-md" />
                <div className="skeleton-shimmer h-4 w-1/2 rounded-md" />
              </div>
              {/* Rating */}
              <div className="flex gap-1">
                {[1, 2, 3, 4, 5].map((i) => (
                  <div key={i} className="skeleton-shimmer h-7 w-7 rounded-md" />
                ))}
              </div>
              {/* Meta Info Grid */}
              <div className="grid grid-cols-2 gap-2.5 sm:gap-4 sm:grid-cols-3">
                {Array.from({ length: 6 }).map((_, i) => (
                  <div key={i} className="rounded-xl bg-card p-3 sm:p-4 space-y-2">
                    <div className="skeleton-shimmer h-3 w-16 rounded" />
                    <div className="skeleton-shimmer h-5 w-12 rounded" />
                  </div>
                ))}
              </div>
              {/* Tags */}
              <div className="space-y-2">
                <div className="skeleton-shimmer h-3 w-12 rounded" />
                <div className="flex gap-2">
                  {[1, 2, 3].map((i) => (
                    <div key={i} className="skeleton-shimmer h-7 w-16 rounded-lg" />
                  ))}
                </div>
              </div>
              {/* Metadata */}
              <div className="space-y-2 rounded-xl bg-card p-4">
                {[1, 2, 3].map((i) => (
                  <div key={i} className="skeleton-shimmer h-4 w-full rounded" />
                ))}
              </div>
            </div>
          </div>
        </main>
      </div>
    );
  }

  if (statusCode === 403 || (comicError && comicError.includes("403"))) {
    return <ForbiddenPage />;
  }

  if (!comic) {
    return (
      <div className="flex min-h-screen items-center justify-center bg-background">
        <div className="text-center">
          <p className="text-lg font-medium text-foreground">{t.comicDetail.comicNotFound}</p>
          <Link href="/" className="mt-4 inline-block rounded-lg bg-accent px-4 py-2 text-sm text-white">
            {t.comicDetail.backToShelf}
          </Link>
        </div>
      </div>
    );
  }

  const progress = calculateStoredReadingProgress(comic.lastReadPage, comic.pageCount, comic.lastReadAt, comic.readingStatus);

  return (
    <div className="detail-ambient-page relative isolate min-h-screen bg-background overflow-x-hidden">
      <DetailAmbientBackdrop cover={{ ...comic, coverUrl: comic.coverUrl ? apiPath(`/api/comics/${comic.id}/thumbnail?v=${coverKey}`) : "" }} />

      {/* Header */}
      <div className="ambient-topbar sticky top-0 z-50 border-b border-border/50 backdrop-blur-xl">
        <div className="mx-auto flex h-14 sm:h-16 max-w-5xl items-center gap-3 sm:gap-4 px-3 sm:px-6">
          <button
            onClick={() => router.back()}
            className="flex h-9 w-9 items-center justify-center rounded-lg border border-border/60 text-muted transition-colors hover:text-foreground"
          >
            <ArrowLeft className="h-4 w-4" />
          </button>
          <h1 className="truncate text-lg font-bold text-foreground">{comic.title}</h1>
        </div>
      </div>

      <main className="relative z-10 mx-auto max-w-5xl px-3 sm:px-6 py-4 sm:py-8 pb-20 sm:pb-8">
        <div className="grid gap-5 sm:gap-8 md:grid-cols-[280px_1fr] overflow-hidden">
          {/* Cover */}
          <div className="space-y-3 sm:space-y-4 mx-auto w-full max-w-[240px] md:max-w-none">
            <div className="motion-cover group relative aspect-[5/7] w-full overflow-hidden rounded-xl bg-card shadow-2xl shadow-black/20">
              <LazyImage
                src={apiPath(`/api/comics/${comic.id}/thumbnail?v=${coverKey}`)}
                alt={comic.title}
                wrapperClassName="absolute inset-0"
                className="h-full w-full object-cover"
                blurEffect={true}
              />
              {/* Cover overlay buttons */}
              <div className="absolute inset-0 flex items-end justify-center bg-gradient-to-t from-black/70 via-transparent to-transparent opacity-100 sm:opacity-0 transition-opacity sm:group-hover:opacity-100">
                <button
                  onClick={() => setShowCoverMenu(!showCoverMenu)}
                  disabled={coverLoading}
                  className="mb-3 flex items-center gap-1.5 rounded-lg bg-white/20 px-3 py-1.5 text-xs font-medium text-white backdrop-blur-sm transition-colors hover:bg-white/30"
                >
                  {coverLoading ? (
                    <RefreshCw className="h-3.5 w-3.5 animate-spin" />
                  ) : (
                    <ImagePlus className="h-3.5 w-3.5" />
                  )}
                  {t.comicDetail.changeCover || "更换封面"}
                </button>
              </div>

              {/* Cover menu dropdown */}
              {showCoverMenu && (
                <div className="absolute bottom-0 left-0 right-0 z-10 rounded-b-xl bg-zinc-900/95 p-3 backdrop-blur-sm">
                  <div className="space-y-1.5">
                    {/* Upload local image */}
                    <button
                      onClick={() => coverFileRef.current?.click()}
                      disabled={coverLoading}
                      className="flex w-full items-center gap-2 rounded-lg px-3 py-2 text-xs text-zinc-200 transition-colors hover:bg-zinc-700/60"
                    >
                      <ImagePlus className="h-3.5 w-3.5" />
                      {t.comicDetail.uploadCover || "上传本地图片"}
                    </button>

                    {/* Fetch from URL */}
                    <button
                      onClick={() => setShowCoverUrlInput(!showCoverUrlInput)}
                      disabled={coverLoading}
                      className="flex w-full items-center gap-2 rounded-lg px-3 py-2 text-xs text-zinc-200 transition-colors hover:bg-zinc-700/60"
                    >
                      <Globe className="h-3.5 w-3.5" />
                      {t.comicDetail.coverFromUrl || "输入图片URL"}
                    </button>

                    {showCoverUrlInput && (
                      <div className="flex gap-1.5 px-1">
                        <input
                          type="text"
                          value={coverUrlInput}
                          onChange={(e) => setCoverUrlInput(e.target.value)}
                          placeholder="https://..."
                          className="flex-1 rounded-md bg-zinc-800 px-2 py-1.5 text-xs text-white placeholder:text-zinc-500 focus:outline-none focus:ring-1 focus:ring-accent"
                          onKeyDown={(e) => e.key === "Enter" && handleCoverFromUrl()}
                        />
                        <button
                          onClick={handleCoverFromUrl}
                          disabled={coverLoading || !coverUrlInput.trim()}
                          className="rounded-md bg-accent px-2 py-1.5 text-xs text-white disabled:opacity-50"
                        >
                          OK
                        </button>
                      </div>
                    )}

                    {/* Fetch from platform */}
                    <button
                      onClick={handleCoverFromPlatform}
                      disabled={coverLoading}
                      className="flex w-full items-center gap-2 rounded-lg px-3 py-2 text-xs text-zinc-200 transition-colors hover:bg-zinc-700/60"
                    >
                      <Download className="h-3.5 w-3.5" />
                      {t.comicDetail.coverFromPlatform || "从漫画平台获取"}
                    </button>

                    {/* Use first page/image as cover (一键) */}
                    <button
                      onClick={handleCoverFromFirstPage}
                      disabled={coverLoading}
                      className="flex w-full items-center gap-2 rounded-lg px-3 py-2 text-xs text-zinc-200 transition-colors hover:bg-zinc-700/60"
                    >
                      <ImagePlus className="h-3.5 w-3.5" />
                      {(t.comicDetail as any)?.coverUseFirstPage || "使用第一张图"}
                    </button>

                    {/* Select from archive pages / embedded images */}
                    <button
                      onClick={handleOpenCoverPicker}
                      disabled={coverLoading}
                      className="flex w-full items-center gap-2 rounded-lg px-3 py-2 text-xs text-zinc-200 transition-colors hover:bg-zinc-700/60"
                    >
                      <Layers className="h-3.5 w-3.5" />
                      {isNovelComic(comic ?? {})
                        ? ((t.comicDetail as any)?.coverFromEmbedded || "从内嵌图选择")
                        : (t.comicDetail?.coverFromArchive || "从内页选择")}
                    </button>

                    {/* Reset to default */}
                    <button
                      onClick={handleCoverReset}
                      disabled={coverLoading}
                      className="flex w-full items-center gap-2 rounded-lg px-3 py-2 text-xs text-zinc-200 transition-colors hover:bg-zinc-700/60"
                    >
                      <RefreshCw className="h-3.5 w-3.5" />
                      {t.comicDetail.resetCover || "恢复默认封面"}
                    </button>
                  </div>
                  <button
                    onClick={() => { setShowCoverMenu(false); setShowCoverUrlInput(false); }}
                    className="mt-2 w-full rounded-lg py-1.5 text-xs text-zinc-400 transition-colors hover:text-zinc-200"
                  >
                    {t.common.cancel}
                  </button>
                </div>
              )}
            </div>

            {/* Hidden file input */}
            <input
              ref={coverFileRef}
              type="file"
              accept="image/*"
              className="hidden"
              onChange={handleCoverUpload}
            />

            {/* Read Button */}
            <Link
              href={getReaderUrl(comic)}
              className="motion-button flex w-full items-center justify-center gap-2 rounded-xl bg-accent py-3 text-sm font-medium text-white transition-all hover:bg-accent-hover hover:shadow-lg hover:shadow-accent/25 btn-press"
            >
              <Play className="h-4 w-4" />
              {comic.lastReadAt ? t.comicDetail.continueReading.replace("{page}", String(getReadingPageNumber(comic.lastReadPage, comic.pageCount))) : t.comicDetail.startReading}
            </Link>

            {/* Delete */}
            {user?.role === "admin" && (
            <button
              onClick={() => {
                setDeleteFilesOption(false);
                setShowDeleteConfirm(true);
              }}
              className="motion-button flex w-full items-center justify-center gap-2 rounded-xl border border-red-500/30 py-2.5 text-sm text-red-400 transition-all hover:bg-red-500/10 btn-press"
            >
              <Trash2 className="h-4 w-4" />
              {t.comicDetail.deleteComic}
            </button>
            )}
          </div>

          {/* Info */}
          <div className="space-y-6 min-w-0">
            {/* Title & Favorite */}
              <div className="flex items-start justify-between gap-2 sm:gap-4">
              <div className="flex-1 min-w-0">
                {editingTitle ? (
                  <div className="flex items-center gap-2">
                    {canManage ? (
                    <>
                    <input
                      type="text"
                      value={titleInput}
                      onChange={(e) => setTitleInput(e.target.value)}
                      onKeyDown={(e) => {
                        if (e.key === "Enter" && !e.nativeEvent.isComposing && e.keyCode !== 229) handleSaveTitle();
                        if (e.key === "Escape") setEditingTitle(false);
                      }}
                      autoFocus
                      className="flex-1 rounded-lg bg-card px-3 py-1.5 text-2xl font-bold text-foreground outline-none ring-1 ring-accent/50"
                    />
                    <button
                      onClick={handleSaveTitle}
                      disabled={titleSaving}
                      className="flex h-9 w-9 items-center justify-center rounded-lg bg-accent/20 text-accent transition-colors hover:bg-accent/30"
                    >
                      <Check className="h-4 w-4" />
                    </button>
                    <button
                      onClick={() => setEditingTitle(false)}
                      className="flex h-9 w-9 items-center justify-center rounded-lg bg-card text-muted transition-colors hover:text-foreground"
                    >
                      <X className="h-4 w-4" />
                    </button>
                    </>
                    ) : (
                      <h2 className="text-2xl sm:text-3xl font-bold text-foreground break-words line-clamp-2 tracking-tight">{comic.title}</h2>
                    )}
                  </div>
                ) : (
                  <div className="group/title flex items-start gap-2 min-w-0">
                  <h2 className="text-2xl sm:text-3xl font-bold text-foreground break-words line-clamp-2 tracking-tight">{comic.title}</h2>
                    {canManage && (
                    <button
                      onClick={startEditTitle}
                      className="mt-0.5 flex h-8 w-8 flex-shrink-0 items-center justify-center rounded-lg text-muted transition-colors hover:bg-card hover:text-foreground"
                      title={t.comicDetail.editTitle || "编辑标题"}
                      aria-label={t.comicDetail.editTitle || "编辑标题"}
                    >
                      <Pencil className="h-4 w-4" />
                    </button>
                    )}
                  </div>
                )}
                <p className="mt-1 text-sm text-muted truncate">{comic.filename}</p>
              </div>
              {/* Favorite — 仅管理员可操作 */}
              {canManage && (
              <button
                onClick={handleToggleFavorite}
                className={`flex h-10 w-10 flex-shrink-0 items-center justify-center rounded-lg transition-all ${
                  comic.isFavorite
                    ? "bg-rose-500/20 text-rose-400"
                    : "bg-card text-muted hover:text-foreground"
                }`}
              >
                <Heart className={`h-5 w-5 ${comic.isFavorite ? "fill-rose-500" : ""}`} />
              </button>
              )}
            </div>

            {/* Rating — 星星仅管理员可操作；下载原文件图标在星星右侧 */}
            {(canManage || !isOnline) && (
            <div>
              {canManage && (
                <h3 className="mb-2 text-xs font-medium uppercase tracking-wider text-muted">{t.comicDetail.rating}</h3>
              )}
              <div className="flex items-center gap-1">
                {canManage && [1, 2, 3, 4, 5].map((star) => (
                  <button
                    key={star}
                    onClick={() => handleRating(star)}
                    className="motion-button p-0.5 transition-transform hover:scale-110"
                  >
                    <Star
                      className={`h-7 w-7 ${
                        star <= (comic.rating || 0)
                          ? "fill-amber-400 text-amber-400"
                          : "text-muted/30"
                      }`}
                    />
                  </button>
                ))}
                {!isOnline && (
                  <button
                    type="button"
                    onClick={() => void handleExport()}
                    disabled={exporting}
                    aria-label="下载原文件"
                    title="下载原文件"
                    className="motion-button ml-3 flex h-7 w-7 items-center justify-center rounded-lg border border-border text-muted transition-all hover:border-accent hover:text-accent btn-press disabled:opacity-50"
                  >
                    {exporting ? <Loader2 className="h-3.5 w-3.5 animate-spin" /> : <Download className="h-3.5 w-3.5" />}
                  </button>
                )}
                {!isOnline && (
                  <button
                    type="button"
                    onClick={() => setShareOpen(true)}
                    aria-label="分享作品"
                    title="分享作品"
                    className="motion-button ml-1 flex h-7 w-7 items-center justify-center rounded-lg border border-border text-muted transition-all hover:border-accent hover:text-accent btn-press"
                  >
                    <Share2 className="h-3.5 w-3.5" />
                  </button>
                )}
              </div>
            </div>
            )}

            {/* Reading Status */}
            <div>
              <h3 className="mb-2 text-xs font-medium uppercase tracking-wider text-muted">{t.comicDetail.readingStatus}</h3>
              <div className="flex flex-wrap gap-1.5">
                {[{ key: "want", label: t.comicDetail.statusWant },
                  { key: "reading", label: t.comicDetail.statusReading },
                  { key: "finished", label: t.comicDetail.statusFinished }].map((s) => (
                  <button
                    key={s.key}
                    onClick={() => handleReadingStatus(s.key)}
                    className={`px-3 py-1.5 rounded-lg text-xs font-medium transition-all ${
                      (comic?.readingStatus ?? "") === s.key
                        ? "bg-blue-600 text-white shadow-sm shadow-blue-500/25"
                        : "bg-card text-muted hover:text-foreground hover:bg-card/80"
                    }`}
                  >
                    {s.label}
                  </button>
                ))}
                {comic?.readingStatus && comic.readingStatus !== "" && (
                  <button
                    onClick={() => handleReadingStatus("")}
                    className="motion-button px-3 py-1.5 rounded-lg text-xs font-medium bg-card text-muted hover:text-foreground hover:bg-card/80 transition-all border border-border/40"
                  >
                    {t.comicDetail.statusClear}
                  </button>
                )}
              </div>
            </div>

            {/* Categories — 紧凑单行，管理员可编辑 */}
            {canManage && (
              <div>
                <div className="flex flex-wrap items-center gap-1.5">
                  <span className="inline-flex shrink-0 items-center gap-1 text-xs text-muted">
                    <FolderOpen className="h-3.5 w-3.5" />
                    {t.categoryFilter?.label || "分类"}
                  </span>
                  {comic.categories?.map((cat) => (
                    <span key={cat.slug} className="inline-flex items-center gap-1 rounded-full bg-accent/15 py-0.5 pl-2 pr-1 text-xs text-accent">
                      {cat.icon && <span className="text-[11px] leading-none">{cat.icon}</span>}
                      <Link href={categoryFilterHref(cat.slug)} className="rounded-sm leading-5 transition-opacity hover:opacity-75 focus-visible:outline-2 focus-visible:outline-offset-2">
                        {cat.name}
                      </Link>
                      <button
                        onClick={() => handleRemoveCategory(cat.slug)}
                        aria-label={`移除分类 ${cat.name}`}
                        className="rounded-full p-0.5 transition-colors hover:bg-white/10"
                      >
                        <X className="h-3 w-3" />
                      </button>
                    </span>
                  ))}
                  {(!comic.categories || comic.categories.length === 0) && (
                    <span className="text-xs text-muted">{t.categoryFilter?.uncategorized || "未分类"}</span>
                  )}
                  <button
                    onClick={() => setShowCategoryPicker((value) => !value)}
                    aria-expanded={showCategoryPicker}
                    className="inline-flex items-center gap-0.5 rounded-full border border-dashed border-border/60 px-2 py-0.5 text-[11px] text-muted transition-colors hover:border-accent/40 hover:text-accent"
                  >
                    {showCategoryPicker ? <X className="h-3 w-3" /> : <Plus className="h-3 w-3" />}
                    {showCategoryPicker ? "收起" : "添加"}
                  </button>
                  {(comic.categories || []).length > 0 && (
                    <button
                      onClick={handleClearAllCategories}
                      className="inline-flex items-center gap-0.5 rounded-sm text-[11px] text-muted/60 transition-colors hover:text-destructive"
                      title={t.comicDetail.clearAllCategories}
                      aria-label={t.comicDetail.clearAllCategories}
                    >
                      <Trash2 className="h-3 w-3" />
                    </button>
                  )}
                </div>
                {showCategoryPicker && (
                  <div className="mt-2 flex flex-wrap gap-1.5 rounded-xl bg-card p-2.5">
                    {allCategories
                      .filter((cat: ApiCategory) => !comic.categories?.some((c) => c.slug === cat.slug))
                      .map((cat: ApiCategory) => (
                        <button
                          key={cat.slug}
                          onClick={() => handleAddCategory(cat.slug)}
                          className="flex items-center gap-1 rounded-full border border-border/60 px-2 py-0.5 text-xs font-medium text-foreground transition-colors hover:border-accent/50 hover:bg-accent/20 hover:text-accent"
                        >
                          {cat.icon && <span className="text-[11px] leading-none">{cat.icon}</span>}
                          <span>{cat.name}</span>
                        </button>
                      ))}
                    <button
                      onClick={() => setShowCategoryPicker(false)}
                      className="rounded-full bg-card px-2 py-0.5 text-xs text-muted hover:text-foreground"
                    >
                      {t.common.cancel}
                    </button>
                    <CategoryCreateInput onCreated={async (cat) => {
                      await refetchCategories();
                      await handleAddCategory(cat.slug);
                    }} />
                  </div>
                )}
              </div>
            )}

            {/* Metadata Info */}
            <div>

              {editingMetadata ? (
                /* 元数据编辑表单 */
                <div className="space-y-3 rounded-xl bg-card p-4">
                  <div>
                    <label className="mb-1 block text-xs text-muted">标题</label>
                    <input type="text" value={metaForm.title || ""} onChange={(e) => setMetaForm({ ...metaForm, title: e.target.value })} onKeyDown={(e) => { if (e.key === "Enter") { e.preventDefault(); handleSaveMetadata(); } }} className="w-full rounded-lg bg-background px-3 py-1.5 text-sm text-foreground outline-none ring-1 ring-border/60 focus:ring-accent/50" />
                  </div>
                  <div className="grid gap-3 sm:grid-cols-2">
                    <div>
                      <label className="mb-1 block text-xs text-muted">{t.metadata?.author || "Author"}</label>
                      <input type="text" value={metaForm.author || ""} onChange={(e) => setMetaForm({ ...metaForm, author: e.target.value })} onKeyDown={(e) => { if (e.key === "Enter") { e.preventDefault(); handleSaveMetadata(); } }} className="w-full rounded-lg bg-background px-3 py-1.5 text-sm text-foreground outline-none ring-1 ring-border/60 focus:ring-accent/50" />
                    </div>
                    <div>
                      <label className="mb-1 block text-xs text-muted">{t.metadata?.publisher || "Publisher"}</label>
                      <div className="flex items-center gap-1.5">
                        <div className="relative min-w-0 flex-1">
                          <input
                            type="text"
                            value={metaForm.publisher || ""}
                            onChange={(e) => {
                              setMetaForm({ ...metaForm, publisher: e.target.value });
                              setPublisherSuggestOpen(true);
                              setPublisherSuggestIndex(-1);
                            }}
                            onFocus={() => {
                              if ((metaForm.publisher || "").trim()) setPublisherSuggestOpen(true);
                            }}
                            onBlur={() => {
                              window.setTimeout(() => {
                                setPublisherSuggestOpen(false);
                                setPublisherSuggestIndex(-1);
                              }, 120);
                            }}
                            onKeyDown={(e) => {
                              if (e.key === "ArrowDown" && publisherSuggestOpen && publisherSuggestions.length > 0) {
                                e.preventDefault();
                                setPublisherSuggestIndex((idx) => (idx >= publisherSuggestions.length - 1 ? 0 : idx + 1));
                              } else if (e.key === "ArrowUp" && publisherSuggestOpen && publisherSuggestions.length > 0) {
                                e.preventDefault();
                                setPublisherSuggestIndex((idx) => (idx <= 0 ? publisherSuggestions.length - 1 : idx - 1));
                              } else if (e.key === "Escape" && publisherSuggestOpen) {
                                e.preventDefault();
                                setPublisherSuggestOpen(false);
                                setPublisherSuggestIndex(-1);
                              } else if (e.key === "Enter") {
                                if (publisherSuggestOpen && publisherSuggestIndex >= 0 && publisherSuggestions[publisherSuggestIndex]) {
                                  e.preventDefault();
                                  setMetaForm({ ...metaForm, publisher: publisherSuggestions[publisherSuggestIndex].name });
                                  setPublisherSuggestOpen(false);
                                  setPublisherSuggestIndex(-1);
                                  return;
                                }
                                e.preventDefault();
                                handleSaveMetadata();
                              }
                            }}
                            placeholder="手输或输入关键词联想已有原作"
                            role="combobox"
                            aria-expanded={publisherSuggestOpen}
                            aria-controls="publisher-suggest-list"
                            aria-autocomplete="list"
                            aria-activedescendant={publisherSuggestIndex >= 0 ? `publisher-suggest-${publisherSuggestIndex}` : undefined}
                            autoComplete="off"
                            spellCheck={false}
                            className="w-full rounded-lg bg-background px-3 py-1.5 text-sm text-foreground outline-none ring-1 ring-border/60 focus:ring-accent/50"
                          />
                          {publisherSuggestOpen && publisherQuery.length > 0 && (
                            <div
                              id="publisher-suggest-list"
                              role="listbox"
                              className="absolute left-0 right-0 top-full z-30 mt-1 max-h-60 overflow-y-auto rounded-lg border border-border bg-card py-1 shadow-xl"
                            >
                              {publisherSuggestions.length === 0 ? (
                                <p className="px-3 py-2.5 text-xs text-muted">没有匹配的已有原作，保存时将按新原作写入</p>
                              ) : (
                                publisherSuggestions.map((item, idx) => {
                                  const active = idx === publisherSuggestIndex;
                                  return (
                                    <button
                                      key={item.name}
                                      id={`publisher-suggest-${idx}`}
                                      type="button"
                                      role="option"
                                      aria-selected={active}
                                      onMouseDown={(e) => e.preventDefault()}
                                      onMouseEnter={() => setPublisherSuggestIndex(idx)}
                                      onClick={() => {
                                        setMetaForm((prev) => ({ ...prev, publisher: item.name }));
                                        setPublisherSuggestOpen(false);
                                        setPublisherSuggestIndex(-1);
                                      }}
                                      className={`flex w-full items-center justify-between gap-2 px-3 py-1.5 text-left text-sm transition-colors ${
                                        active ? "bg-accent/10 text-accent" : "text-foreground hover:bg-card-hover"
                                      }`}
                                    >
                                      <span className="min-w-0 flex-1 truncate">{item.name}</span>
                                      <span className="shrink-0 text-[11px] text-muted">{item.count} 本</span>
                                    </button>
                                  );
                                })
                              )}
                            </div>
                          )}
                        </div>
                        <button
                          type="button"
                          onClick={() => setPublisherPickerOpen(true)}
                          title="从已有原作选择"
                          aria-label="从已有原作选择"
                          className="flex h-[34px] w-[34px] shrink-0 items-center justify-center rounded-lg bg-background text-muted ring-1 ring-border/60 transition-colors hover:text-foreground hover:ring-accent/50"
                        >
                          <ChevronDown className="h-4 w-4" />
                        </button>
                      </div>
                    </div>
                    <div>
                      <label className="mb-1 block text-xs text-muted">{t.metadata?.year || "Year"}</label>
                      <input type="number" value={metaForm.year ?? ""} onChange={(e) => setMetaForm({ ...metaForm, year: e.target.value ? Number(e.target.value) : undefined })} onKeyDown={(e) => { if (e.key === "Enter") { e.preventDefault(); handleSaveMetadata(); } }} className="w-full rounded-lg bg-background px-3 py-1.5 text-sm text-foreground outline-none ring-1 ring-border/60 focus:ring-accent/50" />
                    </div>
                    <div>
                      <label className="mb-1 block text-xs text-muted">{t.metadata?.language || "Language"}</label>
                      <input type="text" value={metaForm.language || ""} onChange={(e) => setMetaForm({ ...metaForm, language: e.target.value })} onKeyDown={(e) => { if (e.key === "Enter") { e.preventDefault(); handleSaveMetadata(); } }} className="w-full rounded-lg bg-background px-3 py-1.5 text-sm text-foreground outline-none ring-1 ring-border/60 focus:ring-accent/50" />
                    </div>
                  </div>
                  <div>
                    <label className="mb-1 block text-xs text-muted">{t.metadata?.genre || "Genre"}</label>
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
                          <span
                            key={token}
                            className="flex items-center gap-1 rounded bg-accent/10 px-1.5 py-0.5 text-xs text-accent"
                          >
                            {token}
                            <button
                              type="button"
                              onClick={() => removeGenreToken(token)}
                              aria-label={`${t.common.delete} ${token}`}
                              className="rounded-full p-0.5 transition-colors hover:bg-white/10"
                            >
                              <X className="h-3 w-3" />
                            </button>
                          </span>
                        ))}
                      </div>
                    )}
                  </div>
                  <div>
                    <label className="mb-1 block text-xs text-muted">{t.metadata?.description || "Description"}</label>
                    <textarea value={metaForm.description || ""} onChange={(e) => setMetaForm({ ...metaForm, description: e.target.value })} rows={4} className="w-full resize-none rounded-lg bg-background px-3 py-1.5 text-sm text-foreground outline-none ring-1 ring-border/60 focus:ring-accent/50" />
                  </div>
                  {/* 修改文件名：只改磁盘文件名（不改目录），随「保存」一起生效 */}
                  {!isOnline && (
                    <div className="rounded-lg border border-border/40 bg-background/40 px-3 py-2.5">
                      <label htmlFor="meta-file-name" className="mb-2 block text-[11px] font-medium uppercase tracking-wider text-muted">文件名</label>
                      <div className="flex items-center gap-1.5">
                        <input
                          id="meta-file-name"
                          type="text"
                          value={metaFileName}
                          onChange={(e) => setMetaFileName(e.target.value)}
                          onKeyDown={(e) => { if (e.key === "Enter") { e.preventDefault(); handleSaveMetadata(); } }}
                          disabled={metaSaving}
                          spellCheck={false}
                          className="min-w-0 flex-1 rounded-lg bg-background px-3 py-1.5 text-sm text-foreground outline-none ring-1 ring-border/60 focus:ring-accent/50 disabled:opacity-50"
                        />
                        {!fileInfo.isFolder && fileInfo.ext && (
                          <span className="shrink-0 rounded bg-card px-2 py-1.5 text-xs text-muted ring-1 ring-border/40">{fileInfo.ext}</span>
                        )}
                      </div>
                      {fileInfo.dir && (
                        <p className="mt-1.5 truncate text-[11px] text-muted/70" title={fileInfo.rel}>所在目录：{fileInfo.dir}/</p>
                      )}
                      <p className="mt-1 text-[11px] text-muted/70">
                        {fileInfo.isFolder ? "将重命名图片文件夹（目录位置不变）。" : "仅修改磁盘文件名，不改目录，扩展名保持不变。"}
                        改名后原记录保留（阅读进度、书签、标签、分享均不丢失）。
                      </p>
                    </div>
                  )}
                  {/* 只读：文件与系统信息，仅在编辑态展示，只读页面不变 */}
                  <div className="rounded-lg border border-border/40 bg-background/40 px-3 py-2.5">
                    <p className="mb-2 text-[11px] font-medium uppercase tracking-wider text-muted">文件信息</p>
                    <dl className="grid grid-cols-2 gap-x-3 gap-y-1.5 text-xs sm:grid-cols-3">
                      <div>
                        <dt className="text-muted/70">格式</dt>
                        <dd className="truncate text-foreground">
                          {(comic.format || (comic.filename || "").split(".").pop() || "--").toString().toUpperCase()}
                        </dd>
                      </div>
                      <div>
                        <dt className="text-muted/70">{isNovelComic(comic ?? {}) ? "章节" : "页数"}</dt>
                        <dd className="text-foreground">{comic.pageCount && comic.pageCount > 0 ? comic.pageCount : "--"}</dd>
                      </div>
                      <div>
                        <dt className="text-muted/70">文件大小</dt>
                        <dd className="text-foreground">{comic.fileSize ? formatFileSize(comic.fileSize) : "--"}</dd>
                      </div>
                      <div>
                        <dt className="text-muted/70">入库时间</dt>
                        <dd className="text-foreground">{comic.addedAt ? new Date(comic.addedAt).toLocaleString(locale) : "--"}</dd>
                      </div>
                      <div>
                        <dt className="text-muted/70">数据来源</dt>
                        <dd className="truncate text-foreground">{comic.metadataSource || "--"}</dd>
                      </div>
                      <div>
                        <dt className="text-muted/70">作品类型</dt>
                        <dd className="text-foreground">{comic.type || "--"}</dd>
                      </div>
                      <div className="col-span-2 sm:col-span-3">
                        <dt className="text-muted/70">文件路径</dt>
                        <dd className="break-all text-foreground/80">{comic.relativePath || comic.filename || "--"}</dd>
                      </div>
                    </dl>
                  </div>
                  <div className="flex flex-wrap items-center justify-between gap-2 pt-1">
                    <label className={`flex items-center gap-2 text-xs ${canWriteBack ? "cursor-pointer text-muted" : "cursor-not-allowed text-muted/50"}`}>
                      <input
                        type="checkbox"
                        checked={writeBackToFile}
                        disabled={!canWriteBack}
                        onChange={(e) => setWriteBackToFile(e.target.checked)}
                        className="h-3.5 w-3.5 rounded border-border accent-[var(--accent)]"
                      />
                      同时写入原文件
                      <span className="text-[11px] text-muted/70">{canWriteBack ? "ComicInfo.xml / OPF" : "仅支持 zip / cbz / epub"}</span>
                    </label>
                    <div className="flex gap-2">
                    <button
                      onClick={() => setEditingMetadata(false)}
                      className="rounded-lg bg-card px-3 py-1.5 text-xs font-medium text-muted transition-colors hover:text-foreground"
                    >
                      {t.comicDetail.cancelEdit || "Cancel"}
                    </button>
                    <button
                      onClick={handleSaveMetadata}
                      disabled={metaSaving}
                      className="flex items-center gap-1.5 rounded-lg bg-accent px-3 py-1.5 text-xs font-medium text-white transition-colors hover:bg-accent-hover disabled:opacity-50"
                    >
                      <Save className="h-3.5 w-3.5" />
                      {metaSaving ? "..." : (t.comicDetail.saveMetadata || "Save")}
                    </button>
                    </div>
                  </div>
                </div>
              ) : (comic.author || comic.description || comic.publisher || comic.year || comic.genre) ? (
                /* 元数据只读展示 */
                <div className="space-y-2 rounded-xl bg-card p-4">
                  {comic.author && (
                    <div className="flex items-start gap-2 text-sm">
                      <User className="mt-0.5 h-4 w-4 text-muted" />
                      <span className="text-muted">{t.metadata?.author || "Author"}:</span>
                      <div className="flex flex-wrap gap-1">
                        {comic.author.split(/[,，]/).map((name) => stripAuthorLabel(name)).filter(Boolean).map((name) => (
                          <Link
                            key={name}
                            href={authorFilterHref(name)}
                            title={name}
                            className="rounded bg-accent/10 px-1.5 py-0.5 text-xs text-accent transition-opacity hover:opacity-75 focus-visible:outline-2 focus-visible:outline-offset-2"
                          >
                            {name}
                          </Link>
                        ))}
                      </div>
                    </div>
                  )}
                  {comic.publisher && (
                    <div className="flex items-start gap-2 text-sm">
                      <Database className="mt-0.5 h-4 w-4 text-muted" />
                      <span className="shrink-0 text-muted">{t.metadata?.publisher || "Publisher"}:</span>
                      <div className="flex flex-wrap gap-1">
                        {comic.publisher.split(/[,，]/).map((name) => name.trim()).filter(Boolean).map((name) => (
                          <Link
                            key={name}
                            href={publisherFilterHref(name)}
                            title={name}
                            className="rounded bg-accent/10 px-1.5 py-0.5 text-xs text-accent transition-opacity hover:opacity-75 focus-visible:outline-2 focus-visible:outline-offset-2"
                          >
                            {name}
                          </Link>
                        ))}
                      </div>
                    </div>
                  )}
                  {comic.year && (
                    <div className="flex items-center gap-2 text-sm">
                      <Calendar className="h-4 w-4 text-muted" />
                      <span className="text-muted">{t.metadata?.year || "Year"}:</span>
                      <span className="text-foreground">{comic.year}</span>
                    </div>
                  )}
                  {comic.language && (
                    <div className="flex items-center gap-2 text-sm">
                      <Globe className="h-4 w-4 text-muted" />
                      <span className="text-muted">{t.metadata?.language || "Language"}:</span>
                      <span className="text-foreground">{comic.language}</span>
                    </div>
                  )}
                  {comic.genre && (
                    <div className="flex items-start gap-2 text-sm">
                      <Tag className="h-4 w-4 text-muted mt-0.5" />
                      <span className="text-muted">{t.metadata?.genre || "Genre"}:</span>
                      <div className="flex flex-wrap gap-1">
                        {comic.genre.split(/[,，]/).map((g: string) => g.trim()).filter(Boolean).map((g: string) => (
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
                  {comic.description && (
                    <div className="mt-3 text-sm text-foreground/80 leading-relaxed">
                      {comic.description}
                    </div>
                  )}
                  <div className="mt-1 flex flex-wrap items-center gap-2">
                    {comic.metadataSource ? (
                      <span className="text-xs text-muted/60">
                        {`${t.metadata?.metadataSource || "Source"}: ${comic.metadataSource}`}
                      </span>
                    ) : null}
                    {metadataActions}
                  </div>
                </div>
              ) : (
                /* 无元数据时显示提示 */
                <div className="rounded-xl border border-border/30 p-6 text-center text-sm text-muted">
                  {t.comicDetail.noMetadata || "No metadata"}
                  <button
                    onClick={startEditMetadata}
                    className="ml-2 text-accent hover:underline"
                  >
                    {t.metadata?.editMetadata || "Edit"}
                  </button>
                </div>
              )}
              {!editingMetadata && !(comic.author || comic.description || comic.publisher || comic.year || comic.genre) && (
                <div className="mt-2 flex flex-wrap items-center justify-end gap-1.5 sm:gap-2">
                  {metadataActions}
                </div>
              )}
            </div>

            {/* External Rating */}
            {comic.externalRating && comic.externalRatingMax && (
            <div>
              <h3 className="mb-2 text-xs font-medium uppercase tracking-wider text-muted">
                {t.comicDetail.externalRating}
              </h3>
              <div className="flex items-center gap-2">
                <span className="text-lg font-semibold text-foreground">
                  {comic.externalRatingMax === 10 ? comic.externalRating : comic.externalRating.toFixed(1)}
                </span>
                <span className="text-sm text-muted">/ {comic.externalRatingMax}</span>
                {comic.externalRatingSource && (
                  <span className="rounded-full bg-blue-100 px-2 py-0.5 text-xs font-medium text-blue-800 dark:bg-blue-900 dark:text-blue-200">
                    {comic.externalRatingSource}
                  </span>
                )}
                {comic.externalRatingUpdatedAt && (
                  <span className="text-xs text-muted/60">
                    {(() => {
                      const diff = Date.now() - new Date(comic.externalRatingUpdatedAt).getTime();
                      const minutes = Math.floor(diff / 60000);
                      if (minutes < 1) return locale === "zh-CN" ? "刚刚更新" : "just now";
                      const hours = Math.floor(minutes / 60);
                      if (hours < 1) return locale === "zh-CN" ? `${minutes}分钟前更新` : `${minutes}m ago`;
                      const days = Math.floor(hours / 24);
                      if (days < 1) return locale === "zh-CN" ? `${hours}小时前更新` : `${hours}h ago`;
                      if (days < 30) return locale === "zh-CN" ? `${days}天前更新` : `${days}d ago`;
                      const months = Math.floor(days / 30);
                      return locale === "zh-CN" ? `${months}月前更新` : `${months}mo ago`;
                    })()}
                  </span>
                )}
              </div>
            </div>
            )}

            {/* Meta Info Grid */}
            <div className="grid grid-cols-2 gap-2.5 sm:gap-4 sm:grid-cols-3">
              <div className="surface-card rounded-xl p-3 sm:p-4">
                <div className="flex items-center gap-1.5 sm:gap-2 text-muted">
                  <BookOpen className="h-3.5 w-3.5 sm:h-4 sm:w-4" />
                  <span className="text-[11px] sm:text-xs">{isNovelComic(comic ?? {}) ? t.comicDetail.pages : t.comicDetail.pageCount}</span>
                </div>
                <p className="mt-1 text-base sm:text-lg font-semibold text-foreground">{comic.pageCount > 0 ? comic.pageCount : "--"}</p>
              </div>

              {isOnline && (
                <div className="surface-card rounded-xl p-3 sm:p-4">
                  <div className="flex items-center gap-1.5 sm:gap-2 text-muted">
                    <Layers className="h-3.5 w-3.5 sm:h-4 sm:w-4" />
                    <span className="text-[11px] sm:text-xs">最新章节</span>
                  </div>
                  <p
                    className="mt-1 line-clamp-2 text-xs sm:text-sm font-semibold text-foreground"
                    title={onlineMeta?.latestChapter || undefined}
                  >
                    {onlineMeta?.latestChapter || "—"}
                  </p>
                </div>
              )}

              <div className="surface-card rounded-xl p-3 sm:p-4">
                <div className="flex items-center gap-1.5 sm:gap-2 text-muted">
                  <HardDrive className="h-3.5 w-3.5 sm:h-4 sm:w-4" />
                  <span className="text-[11px] sm:text-xs">{t.comicDetail.fileSize}</span>
                </div>
                <p className="mt-1 text-base sm:text-lg font-semibold text-foreground">
                  {formatFileSize(comic.fileSize)}
                </p>
              </div>

              {/* 在线书没有本地文件，「添加时间」没有意义，不显示 */}
              {!isOnline && (
                <div className="surface-card rounded-xl p-3 sm:p-4">
                  <div className="flex items-center gap-1.5 sm:gap-2 text-muted">
                    <Calendar className="h-3.5 w-3.5 sm:h-4 sm:w-4" />
                    <span className="text-[11px] sm:text-xs">{t.comicDetail.addedAt}</span>
                  </div>
                  <p className="mt-1 text-xs sm:text-sm font-semibold text-foreground">
                    {new Date(comic.addedAt).toLocaleDateString(locale)}
                  </p>
                </div>
              )}

              <div className="surface-card rounded-xl p-3 sm:p-4">
                <div className="flex items-center gap-1.5 sm:gap-2 text-muted">
                  <Clock className="h-3.5 w-3.5 sm:h-4 sm:w-4" />
                  <span className="text-[11px] sm:text-xs">{t.comicDetail.readTime}</span>
                </div>
                <p className="mt-1 text-xs sm:text-sm font-semibold text-foreground">
                  {comic.totalReadTime > 0 ? formatDuration(comic.totalReadTime) : "--"}
                </p>
              </div>

              <div className="surface-card rounded-xl p-3 sm:p-4">
                <div className="flex items-center gap-1.5 sm:gap-2 text-muted">
                  <BookOpen className="h-3.5 w-3.5 sm:h-4 sm:w-4" />
                  <span className="text-[11px] sm:text-xs">{t.comicDetail.readProgress}</span>
                </div>
                <p className="mt-1 text-base sm:text-lg font-semibold text-foreground">{comic.pageCount > 0 ? `${progress}%` : "--"}</p>
                <div className="mt-1 h-1.5 overflow-hidden rounded-full bg-muted/20">
                  <div
                    className="h-full rounded-full bg-accent transition-all"
                    style={{ width: `${progress}%` }}
                  />
                </div>
              </div>

              {comic.lastReadAt && (
                <div className="surface-card rounded-xl p-3 sm:p-4">
                  <div className="flex items-center gap-1.5 sm:gap-2 text-muted">
                    <Clock className="h-3.5 w-3.5 sm:h-4 sm:w-4" />
                    <span className="text-[11px] sm:text-xs">{t.comicDetail.lastRead}</span>
                  </div>
                  <p className="mt-1 text-xs sm:text-sm font-semibold text-foreground">
                    {new Date(comic.lastReadAt).toLocaleString(locale)}
                  </p>
                </div>
              )}
            </div>


            {/* 在线书：离线缓存（整本缓存） */}
            {isOnline && (
              <div className="surface-card rounded-xl p-4">
                <div className="flex flex-wrap items-center gap-2">
                  <HardDrive className="h-4 w-4 text-accent" />
                  <h3 className="text-sm font-semibold text-foreground">离线缓存</h3>
                  <span className="text-xs text-muted">
                    已缓存 {cacheStatus?.cachedCount ?? 0}
                    {onlineMeta?.chapterCount ? ` / ${onlineMeta.chapterCount}` : ""} 章
                  </span>
                  {(cacheStatus?.job?.status === "running" ||
                    cacheStatus?.job?.status === "done" ||
                    cacheStatus?.job?.status === "cancelled" ||
                    cacheStatus?.job?.status === "failed") && (
                    <span className="text-xs text-muted">
                      · {cacheStatus?.job?.kind === "all" ? "全本" : cacheStatus?.job?.kind === "initial" ? "新书预取" : "阅读预取"}{" "}
                      {cacheStatus?.job?.status === "running"
                        ? `${cacheStatus.job.done}/${cacheStatus.job.total}`
                        : cacheStatus?.job?.status === "done"
                          ? "已完成"
                          : cacheStatus?.job?.status === "cancelled"
                            ? "已取消"
                            : "部分失败"}
                    </span>
                  )}
                </div>
                {cacheStatus?.job?.status === "running" && cacheStatus.job.total > 0 && (
                  <div className="mt-3 h-1.5 overflow-hidden rounded-full bg-muted/20">
                    <div
                      className="h-full rounded-full bg-accent transition-all"
                      style={{ width: `${Math.min(100, (cacheStatus.job.done / cacheStatus.job.total) * 100)}%` }}
                    />
                  </div>
                )}
                <div className="mt-4 flex flex-wrap gap-2">
                  <button
                    type="button"
                    onClick={() => void handleCacheAll()}
                    disabled={cacheBusy}
                    className="inline-flex items-center gap-1.5 rounded-lg bg-accent px-3 py-1.5 text-xs text-accent-foreground disabled:opacity-40"
                  >
                    {cacheBusy ? <Loader2 className="h-3.5 w-3.5 animate-spin" /> : <Download className="h-3.5 w-3.5" />}
                    缓存全本
                  </button>
                  {cacheStatus?.job?.status === "running" && (
                    <button
                      type="button"
                      onClick={() => void handleCancelCache()}
                      disabled={cacheBusy}
                      className="rounded-lg border border-border px-3 py-1.5 text-xs text-muted transition hover:border-accent hover:text-accent disabled:opacity-40"
                    >
                      取消任务
                    </button>
                  )}
                  {isOnline && isNovelComic(comic ?? {}) && (
                    <button
                      type="button"
                      onClick={() => setImportOpen(true)}
                      className="inline-flex items-center gap-1.5 rounded-lg border border-border px-3 py-1.5 text-xs text-muted transition hover:border-accent hover:text-accent"
                    >
                      <HardDrive className="h-3.5 w-3.5" />
                      导入到本地书库
                    </button>
                  )}
                </div>
                <p className="mt-2 text-xs leading-5 text-muted/70">
                  加入书库后自动缓存前 20 章；阅读时会在后台继续缓存当前及后续 20 章。
                  {!isNovelComic(comic ?? {}) && " 漫画全本缓存会下载大量图片，耗时更久。"}
                </p>
              </div>
            )}

            {/* 在线书源：切换书源 */}
            {isOnline && (
              <div className="surface-card rounded-xl p-4">
                <div className="flex flex-wrap items-center gap-2">
                  <Layers className="h-4 w-4 text-accent" />
                  <h3 className="text-sm font-semibold text-foreground">切换书源</h3>
                  {onlineMeta?.instanceName && (
                    <span className="text-xs text-muted">当前：{onlineMeta.instanceName}</span>
                  )}
                  <button
                    type="button"
                    onClick={() => void findSources(true)}
                    disabled={sourcesLoading}
                    className="ml-auto inline-flex items-center gap-1.5 rounded-lg border border-border px-3 py-1.5 text-xs text-muted transition hover:border-accent hover:text-accent disabled:opacity-40"
                  >
                    {sourcesLoading ? <Loader2 className="h-3.5 w-3.5 animate-spin" /> : <Layers className="h-3.5 w-3.5" />}
                    {sourcesSearched ? "重新查找" : "查找其它书源"}
                  </button>
                </div>

                {sourcesLoading && <p className="mt-3 text-xs text-muted">正在整理其它书源…</p>}
                {!sourcesSearched && !sourcesLoading && (
                  <p className="mt-3 text-xs leading-5 text-muted">
                    同一部作品在其它书源的版本，可以直接换源阅读；优先复用刚才的聚合搜索结果，不会重复搜一遍。
                  </p>
                )}
                {sourcesSearched && !sourcesLoading && alternatives.length === 0 && (
                  <p className="mt-3 text-xs text-muted">没有找到其它书源的同名同作者版本。</p>
                )}
                {sourcesSearched && alternatives.length > 0 && (
                  <div className="mt-3">
                    <SourceAlternativesList
                      hits={alternatives}
                      currentInstanceId={onlineInstanceId(comicId)}
                      chaptersLoading={chaptersLoading}
                      onRead={(hit) => {
                        const virtualId = onlineComicId(hit.instanceId, hit.book.id);
                        router.push((hit.book.type || "novel") === "comic" ? `/reader/${virtualId}` : `/novel/${virtualId}`);
                      }}
                      onDetail={(hit) => router.push(`/comic/${onlineComicId(hit.instanceId, hit.book.id)}`)}
                    />
                  </div>
                )}
              </div>
            )}

            {/* Collection / 合集信息 */}
            {comicGroups.length > 0 && comicGroups.map((group) => {
              // 当前漫画在合集中的位置
              const currentIdx = group.comics.findIndex(c => c.id === comicId);
              const totalComics = group.comics.length;
              const completedCount = group.comics.filter(c => isStoredReadingFinished(c.lastReadPage, c.pageCount, c.lastReadAt, c.readingStatus)).length;
              const overallProgress = totalComics > 0 ? Math.round((completedCount / totalComics) * 100) : 0;
              // 上一卷/下一卷
              const prevComic = currentIdx > 0 ? group.comics[currentIdx - 1] : null;
              const nextComic = currentIdx >= 0 && currentIdx < totalComics - 1 ? group.comics[currentIdx + 1] : null;
              // 继续阅读的下一未读卷
              const nextUnread = group.comics.find(c => c.id !== comicId && !isStoredReadingFinished(c.lastReadPage, c.pageCount, c.lastReadAt, c.readingStatus));

              return (
                <div key={group.id} className="surface-card rounded-xl overflow-hidden min-w-0">
                  {/* 合集头部 */}
                  <Link
                    href={`/group/${group.id}${comic?.type ? `?contentType=${comic.type}` : ''}`}
                    className="flex items-center gap-3 px-4 py-3 transition-colors hover:bg-card-hover"
                  >
                    <div className="flex h-10 w-10 items-center justify-center rounded-lg bg-accent/10">
                      <Layers className="h-5 w-5 text-accent" />
                    </div>
                    <div className="flex-1 min-w-0">
                      <h3 className="text-sm font-semibold text-foreground truncate">{group.name}</h3>
                      <div className="flex items-center gap-2 mt-0.5">
                        <span className="text-xs text-muted">{totalComics} {t.comicGroup?.volumes || "卷"}</span>
                        {currentIdx >= 0 && (
                          <span className="text-xs text-accent font-medium">
                            #{currentIdx + 1}
                          </span>
                        )}
                        <span className="text-xs text-muted">·</span>
                        <span className={`text-xs font-medium ${overallProgress >= 100 ? "text-emerald-400" : "text-muted"}`}>
                          {overallProgress}%
                        </span>
                      </div>
                    </div>
                    <ArrowLeft className="h-4 w-4 text-muted rotate-180" />
                  </Link>

                  {/* 合集进度条 */}
                  <div className="px-4 pb-3">
                    <div className="h-1.5 w-full overflow-hidden rounded-full bg-muted/15">
                      <div
                        className={`h-full rounded-full transition-all ${overallProgress >= 100 ? "bg-emerald-400" : "bg-accent"}`}
                        style={{ width: `${Math.min(overallProgress, 100)}%` }}
                      />
                    </div>
                  </div>

                  {/* 前后卷快捷导航 */}
                  {(prevComic || nextComic) && (
                    <div className="flex items-center gap-2 border-t border-border/30 px-4 py-2.5">
                      {prevComic ? (
                        <Link
                          href={getDetailUrl(prevComic)}
                          className="flex flex-1 items-center gap-2 rounded-lg px-2 py-1.5 text-xs transition-colors hover:bg-card-hover"
                        >
                          <ArrowLeft className="h-3 w-3 text-muted flex-shrink-0" />
                          <span className="truncate text-muted hover:text-foreground">{prevComic.title}</span>
                        </Link>
                      ) : <div className="flex-1" />}
                      {nextComic ? (
                        <Link
                          href={getDetailUrl(nextComic)}
                          className="flex flex-1 items-center justify-end gap-2 rounded-lg px-2 py-1.5 text-xs transition-colors hover:bg-card-hover"
                        >
                          <span className="truncate text-muted hover:text-foreground text-right">{nextComic.title}</span>
                          <ArrowLeft className="h-3 w-3 text-muted rotate-180 flex-shrink-0" />
                        </Link>
                      ) : <div className="flex-1" />}
                    </div>
                  )}

                  {/* 连续阅读提示 */}
                  {nextUnread && nextUnread.id !== (nextComic?.id) && (
                    <div className="border-t border-border/30 px-4 py-2.5">
                      <Link
                        href={getReaderUrl(nextUnread)}
                        className="flex items-center gap-2 text-xs text-accent transition-colors hover:text-accent-hover"
                      >
                        <Play className="h-3 w-3" />
                        <span className="truncate">{t.comicGroup?.continueReading || "继续阅读"}: {nextUnread.title}</span>
                      </Link>
                    </div>
                  )}
                </div>
              );
            })}

            {/* Metadata Scraping — 内嵌面板，不再使用弹窗 */}
            {canManage && (
              <MetadataScrapePanel
                comic={comic}
                onApplied={() => {
                  invalidateSwCache(`/api/comics/${comic.id}/thumbnail`);
                  invalidateComicsCache();
                  setCoverKey(Date.now());
                  refetch();
                  emitScrapeApplied(comic.id, "detail");
                }}
              />
            )}

            {/* Similar Comics */}
            <SimilarComics comicId={comic.id} />
          </div>
        </div>
      </main>

      {/* Delete Confirm Modal */}
      {showDeleteConfirm && (
        <>
          <div
            className="fixed inset-0 z-50 bg-black/60 animate-backdrop-in"
            onClick={() => {
              setShowDeleteConfirm(false);
            }}
          />
          <div className="fixed left-1/2 top-1/2 z-50 w-[calc(100%-2rem)] max-w-md -translate-x-1/2 -translate-y-1/2 rounded-2xl bg-zinc-900 p-5 sm:p-6 shadow-2xl animate-modal-in">
            <h3 className="text-lg font-semibold text-foreground">
              {t.comicDetail.confirmDelete}
            </h3>
            <p className="mt-2 text-sm text-muted">
              {t.comicDetail.confirmDeleteMsg.replace("{title}", comic.title)}
            </p>
            {/* Delete mode options */}
            <div className="mt-4 space-y-2">
              <label className="flex cursor-pointer items-center gap-3 rounded-lg border border-border/60 p-3 transition-colors hover:bg-card/80" onClick={() => setDeleteFilesOption(false)}>
                <div className={`h-4 w-4 rounded-full border-2 flex items-center justify-center ${!deleteFilesOption ? "border-accent" : "border-muted/50"}`}>
                  {!deleteFilesOption && <div className="h-2 w-2 rounded-full bg-accent" />}
                </div>
                <div>
                  <div className="text-sm font-medium text-foreground">{t.comicDetail?.deleteRecordOnly || "仅移除记录"}</div>
                  <div className="text-xs text-muted">{t.comicDetail?.deleteRecordOnlyDesc || "从书库移除，保留磁盘文件"}</div>
                </div>
              </label>
              <label className="flex cursor-pointer items-center gap-3 rounded-lg border border-red-500/30 p-3 transition-colors hover:bg-red-500/5" onClick={() => setDeleteFilesOption(true)}>
                <div className={`h-4 w-4 rounded-full border-2 flex items-center justify-center ${deleteFilesOption ? "border-red-500" : "border-muted/50"}`}>
                  {deleteFilesOption && <div className="h-2 w-2 rounded-full bg-red-500" />}
                </div>
                <div>
                  <div className="text-sm font-medium text-red-400">{t.comicDetail?.deleteWithFiles || "同时删除文件"}</div>
                  <div className="text-xs text-muted">{t.comicDetail?.deleteWithFilesDesc || "从书库移除并删除磁盘上的文件（自动清理空子目录），不可恢复"}</div>
                </div>
              </label>
            </div>
            <div className="mt-5 flex justify-end gap-3">
              <button
                onClick={() => {
                  setShowDeleteConfirm(false);
                  setDeleteFilesOption(false);
                }}
                className="rounded-lg bg-card px-4 py-2 text-sm text-foreground"
              >
                {t.common.cancel}
              </button>
              <button
                onClick={handleDelete}
                className={`rounded-lg px-4 py-2 text-sm font-medium text-white ${deleteFilesOption ? "bg-red-600 hover:bg-red-700" : "bg-red-500 hover:bg-red-600"}`}
              >
                {deleteFilesOption ? (t.comicDetail?.deleteWithFiles || "删除文件") : t.comicDetail.confirmDelete}
              </button>
            </div>
          </div>
        </>
      )}

      {/* Cover Picker Modal (P4) */}
      {showCoverPicker && coverPickerPages > 0 && (
        <>
          <div className="fixed inset-0 z-50 bg-black/70 animate-backdrop-in" onClick={() => setShowCoverPicker(false)} />
          <div className="fixed inset-4 z-50 flex flex-col rounded-2xl bg-zinc-900 shadow-2xl animate-modal-in sm:inset-8 lg:inset-16">
            <div className="flex items-center justify-between border-b border-border/40 px-4 py-3">
              <h3 className="text-base font-semibold text-foreground">
                {coverPickerMode === "embedded"
                  ? ((t.comicDetail as any)?.coverFromEmbedded || "从内嵌图选择封面")
                  : (t.comicDetail?.coverFromArchive || "从内页选择封面")}
              </h3>
              <button
                onClick={() => setShowCoverPicker(false)}
                className="rounded-lg p-1.5 text-muted hover:text-foreground"
              >
                <X className="h-5 w-5" />
              </button>
            </div>
            {/* 仅当从压缩包/PDF 内页选择封面时，提示后端 PDF 渲染工具状态 */}
            {coverPickerMode !== "embedded" && (
              <div className="px-4 pt-3">
                <PdfRendererBanner compact />
              </div>
            )}
            <div className="flex-1 overflow-y-auto p-4">
              <div className="grid grid-cols-3 sm:grid-cols-4 md:grid-cols-5 lg:grid-cols-6 gap-3">
                {coverPickerMode === "embedded"
                  ? embeddedImages.slice(0, 50).map((img) => (
                      <button
                        key={img.index}
                        onClick={() => handleSelectEmbeddedImage(img.index)}
                        disabled={coverLoading}
                        title={img.path}
                        className="group relative aspect-[5/7] overflow-hidden rounded-lg border-2 border-transparent bg-zinc-800 transition-all hover:border-accent hover:shadow-lg"
                      >
                        <img
                          src={apiPath(`/api/comics/${comicId}/embedded-image/${img.index}?v=${coverKey}`)}
                          alt={`Image ${img.index + 1}`}
                          className="h-full w-full object-cover"
                          loading="lazy"
                        />
                        <div className="absolute inset-0 flex items-center justify-center bg-black/0 transition-colors group-hover:bg-black/30">
                          <span className="rounded-full bg-black/60 px-2 py-0.5 text-xs font-medium text-white opacity-0 transition-opacity group-hover:opacity-100">
                            {img.index + 1}
                          </span>
                        </div>
                      </button>
                    ))
                  : Array.from({ length: Math.min(coverPickerPages, 50) }, (_, i) => (
                      <button
                        key={i}
                        onClick={() => handleSelectCoverPage(i)}
                        disabled={coverLoading}
                        className="group relative aspect-[5/7] overflow-hidden rounded-lg border-2 border-transparent bg-zinc-800 transition-all hover:border-accent hover:shadow-lg"
                      >
                        <img
                          src={apiPath(`/api/comics/${comicId}/page/${i}?v=${coverKey}`)}
                          alt={`Page ${i + 1}`}
                          className="h-full w-full object-cover"
                          loading="lazy"
                        />
                        <div className="absolute inset-0 flex items-center justify-center bg-black/0 transition-colors group-hover:bg-black/30">
                          <span className="rounded-full bg-black/60 px-2 py-0.5 text-xs font-medium text-white opacity-0 transition-opacity group-hover:opacity-100">
                            {i + 1}
                          </span>
                        </div>
                      </button>
                    ))}
              </div>
              {coverPickerPages > 50 && (
                <p className="mt-4 text-center text-xs text-muted">
                  {t.comicDetail?.coverPickerLimitMsg || `仅显示前 50 个，共 ${coverPickerPages} 个`}
                </p>
              )}
            </div>
          </div>
        </>
      )}

      <OnlineImportDialog
        open={importOpen}
        virtualId={comicId}
        bookTitle={comic?.title}
        onClose={() => setImportOpen(false)}
      />

      <ComicShareDialog
        open={shareOpen}
        onClose={() => setShareOpen(false)}
        comicId={comicId}
        comicTitle={comic?.title}
      />

      {/* 转移书库弹窗（一期：单本、同盘、保持原相对路径） */}
      <ModalDialog
        open={moveLibraryOpen}
        onClose={() => {
          if (!moveBusy) setMoveLibraryOpen(false);
        }}
        dismissible={!moveBusy}
        ariaLabelledBy="move-library-dialog-title"
        className="w-[min(420px,calc(100vw-1.5rem))]"
      >
        <div className="flex max-h-[calc(100dvh-2rem)] flex-col overflow-hidden rounded-2xl border border-border bg-card text-foreground shadow-2xl animate-modal-in">
          <div className="flex items-start justify-between gap-3 border-b border-border/70 px-5 py-4">
            <div className="flex min-w-0 items-center gap-3">
              <span className="flex h-10 w-10 shrink-0 items-center justify-center rounded-xl bg-accent/10 text-accent">
                <FolderInput className="h-5 w-5" />
              </span>
              <div className="min-w-0">
                <h2 id="move-library-dialog-title" className="text-base font-semibold text-foreground">
                  转移书库
                </h2>
                <p className="mt-0.5 truncate text-xs text-muted">{comic?.title || "移动到其它书库目录"}</p>
              </div>
            </div>
            <button
              type="button"
              onClick={() => {
                if (!moveBusy) setMoveLibraryOpen(false);
              }}
              aria-label="关闭"
              className="flex h-8 w-8 shrink-0 items-center justify-center rounded-lg text-muted transition-colors hover:bg-card-hover hover:text-foreground"
            >
              <X className="h-4 w-4" />
            </button>
          </div>
          <div className="min-h-0 flex-1 overflow-y-auto px-5 py-4">
            {moveLibrariesLoading ? (
              <div className="flex items-center justify-center gap-2 py-6 text-xs text-muted">
                <Loader2 className="h-4 w-4 animate-spin" />
                正在加载书库…
              </div>
            ) : moveTargetLibraries.length === 0 ? (
              <p className="rounded-xl border border-border/60 bg-background/50 px-3 py-4 text-center text-xs text-muted">
                没有可转移的目标书库（需要启用且有管理权限的其它书库）。
              </p>
            ) : (
              <div className="space-y-1.5">
                {moveTargetLibraries.map((lib) => {
                  const selected = moveTargetId === lib.id;
                  return (
                    <button
                      key={lib.id}
                      type="button"
                      onClick={() => setMoveTargetId(lib.id)}
                      disabled={moveBusy}
                      className={`flex w-full items-center justify-between gap-2 rounded-lg border px-3 py-2 text-left text-sm transition-colors ${
                        selected
                          ? "border-accent/60 bg-accent/10 text-foreground"
                          : "border-border/50 bg-background/40 text-foreground hover:border-accent/40"
                      }`}
                    >
                      <span className="min-w-0 flex-1 truncate">{lib.name}</span>
                      <span className="shrink-0 text-[11px] text-muted">{lib.comicCount} 本</span>
                    </button>
                  );
                })}
              </div>
            )}
            <p className="mt-3 text-[11px] leading-relaxed text-muted/70">
              保持原相对路径移动到目标书库（多根目录取第一个可用根目录）；同盘立即完成，跨盘自动复制校验后替换。转移后 ID 会变化并自动跳转；阅读进度、书签、标签、分享均保留。属于系列的漫画请到系列页使用「转移书库」整部转移。
            </p>
          </div>
          <div className="flex items-center justify-end gap-2 border-t border-border/70 px-5 py-3">
            <button
              type="button"
              onClick={() => setMoveLibraryOpen(false)}
              disabled={moveBusy}
              className="rounded-lg bg-background px-3 py-1.5 text-xs font-medium text-muted ring-1 ring-border/60 transition-colors hover:text-foreground disabled:opacity-50"
            >
              取消
            </button>
            <button
              type="button"
              onClick={() => void handleMoveToLibrary()}
              disabled={!moveTargetId || moveBusy || moveLibrariesLoading}
              className="flex items-center gap-1.5 rounded-lg bg-accent px-3 py-1.5 text-xs font-medium text-white transition-colors hover:bg-accent-hover disabled:opacity-50"
            >
              {moveBusy ? <Loader2 className="h-3.5 w-3.5 animate-spin" /> : <FolderInput className="h-3.5 w-3.5" />}
              {moveBusy ? "转移中…" : "确认转移"}
            </button>
          </div>
        </div>
      </ModalDialog>

      {/* 元数据编辑：已有原作单选选择器 */}
      <PublisherPickerDialog
        open={publisherPickerOpen}
        onClose={() => setPublisherPickerOpen(false)}
        options={publisherOptions}
        loading={publisherOptionsLoading}
        selected={metaForm.publisher || ""}
        onPick={(name) => setMetaForm((prev) => ({ ...prev, publisher: name }))}
      />
    </div>
  );
}
