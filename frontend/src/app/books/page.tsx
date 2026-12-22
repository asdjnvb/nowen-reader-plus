"use client";

import { apiPath } from "@/lib/base-path";
import { useState, useMemo, useRef, useCallback, useEffect } from "react";
import { useRouter } from "next/navigation";
import Navbar from "@/components/Navbar";
import ComicCard from "@/components/ComicCard";
import DirectoryCategoryGrid from "@/components/DirectoryCategoryGrid";
import DirectoryCategoryDialog from "@/components/DirectoryCategoryDialog";
import TagFilter from "@/components/TagFilter";
import StatsBar from "@/components/StatsBar";
import CategoryFilter from "@/components/CategoryFilter";
import PublisherFilter from "@/components/PublisherFilter";
import { fetchLibraryFacets, type FacetItem, type LibraryFacetParams } from "@/api/facets";
import BatchToolbar from "@/components/BatchToolbar";
import {
  useComics,
  uploadComics,
  ApiComic,
  batchOperation,
  updateSortOrders,
  useCategories,
  invalidateComicsCache,
  LIBRARY_ACCESS_CHANGED_EVENT,
} from "@/hooks/useComics";
import { Comic } from "@/types/comic";
import { useTranslation, useLocale } from "@/lib/i18n";
import { CheckSquare, CheckCheck, LayoutGrid, List, Copy, Upload, Image, BookOpen, Loader2, Eye, EyeOff, Settings2, FolderTree, Folder, ChevronRight, ChevronDown, ChevronUp, ArrowLeft } from "lucide-react";
import DuplicateDetector from "@/components/DuplicateDetector";
import MergeGroupDialog from "@/components/MergeGroupDialog";
import UploadDialog from "@/components/UploadDialog";
import { LibraryTabsBar } from "@/components/home/LibraryTabsBar";

import AddToGroupDialog from "@/components/AddToGroupDialog";
import ComicContextMenu from "@/components/ComicContextMenu";
import ScrollReveal from "@/components/ScrollReveal";
import { useToast } from "@/components/Toast";
import { createGroup } from "@/api/groups";
import { toggleComicFavorite, deleteComicById, moveComicsToLibrary } from "@/api/comics";
import MoveToLibraryDialog from "@/components/MoveToLibraryDialog";
import { deleteSeriesContent, toggleSeriesFavorite } from "@/api/series";
import {
  fetchLibraries,
  fetchAccessibleLibraries,
  fetchLibraryDirectories,
  getCachedLibraryDirectories,
  clearLibraryDirectoriesCache,
  LibraryApiError,
  type Library,
  type LibraryDirectoryBreadcrumb,
  type LibraryDirectoryListResponse,
} from "@/api/libraries";
import { useAuth } from "@/lib/auth-context";
import { seriesIdFromShelfId } from "@/lib/series-id";
import { apiToComic } from "@/lib/comic-mappers";
import { useLibraryTags } from "@/hooks/useLibraryTags";
import { emitTagsUpdated } from "@/lib/sync-event";
import { readMetadataFilters, readTagFilters } from "@/lib/tag-navigation";
import { ONLINE_SHELF_ID, isOnlineShelfId } from "@/lib/online-shelf";
import { fetchOnlineLibraryCount } from "@/api/sources";

const DEFAULT_PAGE_SIZE = 24;
/** 书架页目录分类区块只展示前 N 个预览，完整浏览在目录分类弹窗中完成 */
const DIRECTORY_PREVIEW_SIZE = 8;
/** 书架页目录分类预览固定按名称排序，与弹窗默认排序一致 */
const DIRECTORY_PREVIEW_SORT = "name" as const;
/** 书架页目录分类预览折叠状态（"1" 为展开，其余 / 未设置均为折叠） */
const DIRECTORY_PREVIEW_OPEN_KEY = "booksDirectoryPreviewOpen";

/** Debounce hook: delays value updates to avoid rapid-fire API calls */
function useDebouncedValue<T>(value: T, delay: number): T {
  const [debouncedValue, setDebouncedValue] = useState(value);
  useEffect(() => {
    const timer = setTimeout(() => setDebouncedValue(value), delay);
    return () => clearTimeout(timer);
  }, [value, delay]);
  return debouncedValue;
}

/** 安全读取 localStorage 中的字符串数组，损坏时 fallback 到 [] */
function readStringArrayFromLocalStorage(key: string): string[] {
  try {
    const raw = localStorage.getItem(key);
    if (!raw) return [];
    const parsed = JSON.parse(raw);
    return Array.isArray(parsed) ? parsed.filter((item): item is string => typeof item === "string") : [];
  } catch {
    return [];
  }
}

/** 书架「返回定位」快照：滚动位置、视口锚点卡片与打开的作品 */
interface ShelfScrollSnapshot {
  y: number;
  anchorId: string | null;
  anchorTop: number;
  openedId: string | null;
  signature: string;
  ts: number;
}

function readShelfScrollSnapshot(key: string): ShelfScrollSnapshot | null {
  try {
    const raw = sessionStorage.getItem(key);
    if (!raw) return null;
    const parsed = JSON.parse(raw) as Partial<ShelfScrollSnapshot>;
    if (typeof parsed.y !== "number" || !Number.isFinite(parsed.y)) return null;
    return {
      y: Math.max(0, parsed.y),
      anchorId: typeof parsed.anchorId === "string" ? parsed.anchorId : null,
      anchorTop: typeof parsed.anchorTop === "number" && Number.isFinite(parsed.anchorTop) ? parsed.anchorTop : 0,
      openedId: typeof parsed.openedId === "string" ? parsed.openedId : null,
      signature: typeof parsed.signature === "string" ? parsed.signature : "",
      ts: typeof parsed.ts === "number" ? parsed.ts : 0,
    };
  } catch {
    return null;
  }
}

function comicCardSelector(id: string): string {
  return `[data-comic-id="${id.replace(/["\\]/g, "\\$&")}"]`;
}

export default function BooksPage({ favoritesView = false }: { favoritesView?: boolean }) {
  const t = useTranslation();
  const router = useRouter();
  const { locale: rawLocale } = useLocale();
  const locale = rawLocale === "zh-CN" ? "zh" : "en";
  const toast = useToast();
  const { user } = useAuth();
  const isAdmin = user?.role === "admin";
  const [initialMetadata] = useState(() => readMetadataFilters(window.location.search));
  const [initialTags] = useState(() => readTagFilters(window.location.search));

  // 会话筛选条件保持（sessionStorage）
  const [searchQuery, setSearchQuery] = useState(() => {
    if (typeof window !== "undefined") {
      const search = new URLSearchParams(window.location.search).get("search");
      if (search !== null) return search;
      return initialTags !== null ? "" : sessionStorage.getItem("homeFilter:search") || "";
    }
    return "";
  });
  const debouncedSearch = useDebouncedValue(searchQuery, 300);
  const [selectedTags, setSelectedTags] = useState<string[]>(() => {
    if (initialTags !== null) return initialTags;
    if (typeof window !== "undefined") {
      try {
        const saved = sessionStorage.getItem("homeFilter:tags");
        if (saved) {
          const tags = JSON.parse(saved);
          return Array.isArray(tags) ? tags.filter((tag): tag is string => typeof tag === "string") : [];
        }
      } catch {}
    }
    return [];
  });
  const [viewMode, setViewMode] = useState<"grid" | "list">(() => {
    if (typeof window !== "undefined") {
      const saved = localStorage.getItem("viewMode");
      if (saved === "grid" || saved === "list") return saved;
    }
    return "grid";
  });
  const [selectedLibraryIds, setSelectedLibraryIds] = useState<string[]>(() => {
    if (typeof window !== "undefined") {
      const urlLib = new URLSearchParams(window.location.search).get("lib");
      if (urlLib && urlLib.trim()) return [urlLib.trim()];
    }
    return initialTags !== null ? [] : readStringArrayFromLocalStorage("home:selectedLibraryIds");
  });
  const [directoryPath, setDirectoryPath] = useState<string>(() => {
    if (typeof window !== "undefined") {
      const params = new URLSearchParams(window.location.search);
      if (params.has("dir")) return params.get("dir") || "";
      return initialTags !== null ? "" : sessionStorage.getItem("homeFilter:dir") || "";
    }
    return "";
  });
  const [directoryLibraryHint, setDirectoryLibraryHint] = useState<string>(() => {
    if (typeof window !== "undefined") {
      return initialTags !== null ? "" : sessionStorage.getItem("homeFilter:dirLibId") || "";
    }
    return "";
  });
  const [uploading, setUploading] = useState(false);
  const [uploadDialogOpen, setUploadDialogOpen] = useState(false);
  const [selectedLibraryId, setSelectedLibraryId] = useState("");
  const [libraries, setLibraries] = useState<Library[]>([]);

  // Accessible libraries for homepage tabs (all logged-in users)
  const [accessibleLibraries, setAccessibleLibraries] = useState<Library[]>([]);
  const [accessibleLibrariesLoaded, setAccessibleLibrariesLoaded] = useState(false);
  const [directoryRefreshTick, setDirectoryRefreshTick] = useState(0);
  // 目录分类弹窗：记录目标书库与打开时定位到的目录路径（null 表示关闭）
  const [directoryDialog, setDirectoryDialog] = useState<{ libraryId: string; startPath: string } | null>(null);
  // 书架页目录分类预览网格：默认折叠，避免首屏被大封面占满；展开状态记在 localStorage
  const [directoryPreviewOpen, setDirectoryPreviewOpen] = useState(false);
  useEffect(() => {
    try {
      if (localStorage.getItem(DIRECTORY_PREVIEW_OPEN_KEY) === "1") setDirectoryPreviewOpen(true);
    } catch {
      // 忽略存储不可用
    }
  }, []);
  const toggleDirectoryPreview = useCallback(() => {
    setDirectoryPreviewOpen((prev) => {
      const next = !prev;
      try {
        localStorage.setItem(DIRECTORY_PREVIEW_OPEN_KEY, next ? "1" : "0");
      } catch {
        // 忽略存储不可用
      }
      return next;
    });
  }, []);
  // 在线书源书库（虚拟书库）中的书籍数量，用于渲染对应标签。
  const [onlineShelfCount, setOnlineShelfCount] = useState(0);

  const hasManageableLibrary = useMemo(() => {
    return isAdmin || (accessibleLibraries?.some(lib => lib.canManage) ?? false);
  }, [isAdmin, accessibleLibraries]);

  // Load libraries for upload selector (admin only)
  useEffect(() => {
    if (!hasManageableLibrary) return;
    fetchLibraries()
      .then(setLibraries)
      .catch(() => {});
  }, [hasManageableLibrary]);

  useEffect(() => {
    clearLibraryDirectoriesCache();
  }, [user?.id]);

  useEffect(() => {
    let disposed = false;
    let requestVersion = 0;
    const loadLibraries = () => {
      const version = ++requestVersion;
      fetchAccessibleLibraries()
        .then((libs) => {
          if (disposed || version !== requestVersion) return;
          setAccessibleLibraries(libs);
          setAccessibleLibrariesLoaded(true);
          setDirectoryRefreshTick((n) => n + 1);
          const validIds = new Set(libs.map((l) => l.id));
          // 清理 selectedLibraryIds 中失效的 ID（在线书源是虚拟书库，始终有效）
          setSelectedLibraryIds((prev) => {
            if (prev.length === 0) return prev;
            const cleaned = prev.filter((id) => validIds.has(id) || isOnlineShelfId(id));
            if (cleaned.length !== prev.length) {
              localStorage.setItem("home:selectedLibraryIds", JSON.stringify(cleaned));
            }
            return cleaned.length !== prev.length ? cleaned : prev;
          });
        })
        .catch(() => {});
    };
    const handleVisibility = () => {
      if (document.visibilityState === "visible") loadLibraries();
    };
    const handleStorage = (event: StorageEvent) => {
      if (event.key === LIBRARY_ACCESS_CHANGED_EVENT) {
        window.dispatchEvent(new Event(LIBRARY_ACCESS_CHANGED_EVENT));
      }
    };
    loadLibraries();
    window.addEventListener("focus", loadLibraries);
    window.addEventListener(LIBRARY_ACCESS_CHANGED_EVENT, loadLibraries);
    document.addEventListener("visibilitychange", handleVisibility);
    window.addEventListener("storage", handleStorage);
    return () => {
      disposed = true;
      window.removeEventListener("focus", loadLibraries);
      window.removeEventListener(LIBRARY_ACCESS_CHANGED_EVENT, loadLibraries);
      document.removeEventListener("visibilitychange", handleVisibility);
      window.removeEventListener("storage", handleStorage);
    };
  }, [user?.id]);

  // 在线书源书库计数：用于决定是否展示虚拟书库标签。
  useEffect(() => {
    let disposed = false;
    const loadCount = () => {
      fetchOnlineLibraryCount()
        .then((count) => {
          if (!disposed) setOnlineShelfCount(count);
        })
        .catch(() => {});
    };
    loadCount();
    const handleVisibility = () => {
      if (document.visibilityState === "visible") loadCount();
    };
    window.addEventListener("focus", loadCount);
    document.addEventListener("visibilitychange", handleVisibility);
    return () => {
      disposed = true;
      window.removeEventListener("focus", loadCount);
      document.removeEventListener("visibilitychange", handleVisibility);
    };
  }, [user?.id]);

  const handleLibraryTabsChange = useCallback((ids: string[]) => {
    setSelectedLibraryIds(ids);    localStorage.setItem("home:selectedLibraryIds", JSON.stringify(ids));
    setDirectoryPath("");
    sessionStorage.removeItem("homeFilter:dir");
    sessionStorage.removeItem("homeFilter:dirLibId");
    setCurrentPage(1);
  }, []);

  const [scanningLibrary, setScanningLibrary] = useState(false);
  const favoritesOnly = favoritesView;
  const [sortBy, setSortBy] = useState<string>(() => {
    if (typeof window !== "undefined") {
      return sessionStorage.getItem("homeFilter:sortBy") || "title";
    }
    return "title";
  });
  const [sortOrder, setSortOrder] = useState<string>(() => {
    if (typeof window !== "undefined") {
      return sessionStorage.getItem("homeFilter:sortOrder") || "asc";
    }
    return "asc";
  });
  const [selectedCategory, setSelectedCategory] = useState<string | null>(() => {
    if (typeof window !== "undefined") {
      const urlCategory = new URLSearchParams(window.location.search).get("category");
      if (urlCategory) return urlCategory;
      return initialTags !== null ? null : sessionStorage.getItem("homeFilter:category") || null;
    }
    return null;
  });
  const [authorFilter, setAuthorFilter] = useState<string | null>(() => {
    if (typeof window !== "undefined") {
      const params = new URLSearchParams(window.location.search);
      if (params.has("author")) return initialMetadata.author || "";
      return initialTags !== null ? null : sessionStorage.getItem("homeFilter:author") || null;
    }
    return null;
  });
  const [publisherFilter, setPublisherFilter] = useState<string | null>(() => {
    if (typeof window !== "undefined") {
      const params = new URLSearchParams(window.location.search);
      if (params.has("publisher")) return initialMetadata.publisher || "";
    }
    return null;
  });
  const [genreFilter, setGenreFilter] = useState<string | null>(() => {
    if (typeof window !== "undefined") {
      const params = new URLSearchParams(window.location.search);
      if (params.has("genre")) return initialMetadata.genre || "";
    }
    return null;
  });
  // 筛选行候选值：标签按分类/原作收窄，原作按分类/标签收窄（服务端计算）。
  const [facetTags, setFacetTags] = useState<FacetItem[]>([]);
  const [facetPublishers, setFacetPublishers] = useState<FacetItem[]>([]);
  const [facetsTick, setFacetsTick] = useState(0);
  const fileInputRef = useRef<HTMLInputElement>(null);
  const initializedRef = useRef(false);

  // Batch selection
  const [batchMode, setBatchMode] = useState(false);
  const [selectedIds, setSelectedIds] = useState<Set<string>>(new Set());
  const [showMoveLibraryDialog, setShowMoveLibraryDialog] = useState(false);
  const lastSelectedIdRef = useRef<string | null>(null);
  const [contextDeleteTarget, setContextDeleteTarget] = useState<Comic | null>(null);
  const [contextDeleteFiles, setContextDeleteFiles] = useState(false);
  const [contextDeleteEditions, setContextDeleteEditions] = useState(true);
  const [contextDeleting, setContextDeleting] = useState(false);

  // Duplicate detection
  const [showDuplicates, setShowDuplicates] = useState(false);

  const [showMergeDialog, setShowMergeDialog] = useState(false);

  const [showAddToGroup, setShowAddToGroup] = useState(false);

  // 挂载保护：防止首次挂载时 effect 将页码重置为1并清除 sessionStorage
  const pageResetGuardRef = useRef(true);

  // 受保护的页码 setter：在挂载保护期内阻止将页码重置为1
  const safeSetCurrentPage = useCallback((v: number | ((prev: number) => number)) => {
    if (pageResetGuardRef.current && typeof v === 'number' && v === 1) return;
    setCurrentPage(v as number);
  }, []);

  // 右键菜单状态
  const [contextMenu, setContextMenu] = useState<{
    x: number;
    y: number;
    comic: Comic;
  } | null>(null);

  const handleComicContextMenu = useCallback((e: React.MouseEvent, c: Comic) => {
    setContextMenu({ x: e.clientX, y: e.clientY, comic: c });
  }, []);
  // 右键"加入合集"时暂存的漫画ID
  const [contextAddToGroupIds, setContextAddToGroupIds] = useState<string[] | null>(null);

  // 内容类型 Tab
  const [readingStatusFilter, setReadingStatusFilter] = useState<string>(() => {
    return initialTags !== null ? "" : sessionStorage.getItem("homeFilter:readingStatus") || "";
  });
  const [uncategorized, setUncategorized] = useState(() => initialTags === null && sessionStorage.getItem("homeFilter:uncategorized") === "true");
  const [untagged, setUntagged] = useState(() => initialTags === null && sessionStorage.getItem("homeFilter:untagged") === "true");

  // 筛选条件变更时同步到 sessionStorage
  useEffect(() => {
    sessionStorage.setItem("homeFilter:search", searchQuery);
    const params = new URLSearchParams(window.location.search);
    if (searchQuery) params.set("search", searchQuery);
    else params.delete("search");
    const query = params.toString();
    window.history.replaceState(window.history.state, "", `${window.location.pathname}${query ? `?${query}` : ""}${window.location.hash}`);
  }, [searchQuery]);
  useEffect(() => {
    sessionStorage.setItem("homeFilter:tags", JSON.stringify(selectedTags));
    const params = new URLSearchParams(window.location.search);
    params.delete("tags");
    selectedTags.forEach((tag) => params.append("tags", tag));
    const query = params.toString();
    window.history.replaceState(window.history.state, "", `${window.location.pathname}${query ? `?${query}` : ""}${window.location.hash}`);
  }, [selectedTags]);
  useEffect(() => {
    sessionStorage.setItem("homeFilter:sortBy", sortBy);
  }, [sortBy]);
  useEffect(() => {
    sessionStorage.setItem("homeFilter:sortOrder", sortOrder);
  }, [sortOrder]);
  useEffect(() => {
    sessionStorage.setItem("homeFilter:category", selectedCategory || "");
  }, [selectedCategory]);
  useEffect(() => {
    sessionStorage.setItem("homeFilter:author", authorFilter || "");
  }, [authorFilter]);

  useEffect(() => {
    sessionStorage.setItem("homeFilter:readingStatus", readingStatusFilter);
  }, [readingStatusFilter]);

  useEffect(() => {
    sessionStorage.setItem("homeFilter:uncategorized", String(uncategorized));
  }, [uncategorized]);

  useEffect(() => {
    sessionStorage.setItem("homeFilter:untagged", String(untagged));
  }, [untagged]);
  useEffect(() => {
    localStorage.setItem("home:selectedLibraryIds", JSON.stringify(selectedLibraryIds));
  }, [selectedLibraryIds]);

  // Drag state
  const [dragId, setDragId] = useState<string | null>(null);
  const [dragOverId, setDragOverId] = useState<string | null>(null);

  // 删除动画状态
  const [removingIds, setRemovingIds] = useState<Set<string>>(new Set());

  // Explicit page/search/dir URLs take precedence over the saved list page.
  const [currentPage, setCurrentPage] = useState(() => {
    if (typeof window !== "undefined") {
      const params = new URLSearchParams(window.location.search);
      if (params.has("page") || params.has("search") || params.has("dir") || params.has("tags")) {
        const page = Number(params.get("page") || 1);
        return Number.isInteger(page) && page > 0 ? page : 1;
      }
      // 优先从 sessionStorage 恢复
      const saved = sessionStorage.getItem(favoritesView ? "favoritesPage" : "homePage");
      if (saved) {
        const n = parseInt(saved, 10);
        if (n > 0) return n;
      }
    }
    return 1;
  });
  const [pageSize, setPageSize] = useState(DEFAULT_PAGE_SIZE);

  // 单书库目录分类解析：显式选中单书库，或用户仅拥有 1 个可访问书库时自动启用目录分类视图
  const onlineShelfActive = useMemo(
    () => selectedLibraryIds.length === 1 && isOnlineShelfId(selectedLibraryIds[0]),
    [selectedLibraryIds],
  );

  const activeSingleLibrary = useMemo(() => {
    if (selectedLibraryIds.length === 1) {
      return accessibleLibraries.find((lib) => lib.id === selectedLibraryIds[0]) ?? null;
    }
    if (selectedLibraryIds.length === 0 && accessibleLibraries.length === 1) {
      return accessibleLibraries[0];
    }
    return null;
  }, [accessibleLibraries, selectedLibraryIds]);

  const activeDirectoryLibraryId = useMemo(() => {
    if (onlineShelfActive) return "";
    if (selectedLibraryIds.length === 1) return selectedLibraryIds[0];
    if (activeSingleLibrary) return activeSingleLibrary.id;
    if (selectedLibraryIds.length === 0 && !accessibleLibrariesLoaded && directoryPath && directoryLibraryHint) {
      return directoryLibraryHint;
    }
    return "";
  }, [onlineShelfActive, selectedLibraryIds, activeSingleLibrary, accessibleLibrariesLoaded, directoryPath, directoryLibraryHint]);

  const supportsDirectoryNav = useMemo(() => {
    if (!activeSingleLibrary) return false;
    return activeSingleLibrary.type === "comic" && (activeSingleLibrary.seriesDepth ?? 1) > 1;
  }, [activeSingleLibrary]);

  const multiDepthComicLibraries = useMemo(
    () => accessibleLibraries.filter((lib) => lib.type === "comic" && (lib.seriesDepth ?? 1) > 1),
    [accessibleLibraries]
  );

  // 当可访问书库加载完成后，校验 directoryPath（深度导航仅在 comic depth>1 下裁剪深度，普通书库保留详情页跳入的 dir 筛选）
  useEffect(() => {
    if (!accessibleLibrariesLoaded || !directoryPath) return;
    if (!activeSingleLibrary) {
      setDirectoryPath("");
      return;
    }
    if (activeSingleLibrary.type === "comic" && (activeSingleLibrary.seriesDepth ?? 1) > 1) {
      const maxDirDepth = (activeSingleLibrary.seriesDepth ?? 1) - 1;
      const segments = directoryPath.split("/").filter(Boolean);
      if (segments.length > maxDirDepth) {
        setDirectoryPath(segments.slice(0, maxDirDepth).join("/"));
      }
    }
  }, [accessibleLibrariesLoaded, activeSingleLibrary, directoryPath]);

  const effectiveDirectoryPath = activeDirectoryLibraryId ? directoryPath : "";
  const effectiveLibraryIds = useMemo(() => {
    if (onlineShelfActive) return undefined;
    if (effectiveDirectoryPath && activeDirectoryLibraryId) {
      return [activeDirectoryLibraryId];
    }
    return selectedLibraryIds.length > 0 ? selectedLibraryIds : undefined;
  }, [onlineShelfActive, effectiveDirectoryPath, activeDirectoryLibraryId, selectedLibraryIds]);

  // ── 返回定位：从详情页/阅读器回来时回到之前打开的那本漫画 ──
  const shelfSnapshotKey = favoritesView ? "favoritesShelfSnapshot" : "homeShelfSnapshot";
  const [locatedComicId, setLocatedComicId] = useState<string | null>(null);
  const locatedTimerRef = useRef<number | null>(null);
  // 仅列表条件一致时才恢复位置：换了筛选、书库、页码或排序时不应跳回旧位置
  const shelfSignature = useMemo(
    () => JSON.stringify([
      favoritesView ? "favorites" : "home",
      debouncedSearch,
      selectedTags,
      selectedCategory || "",
      authorFilter || "",
      publisherFilter || "",
      genreFilter || "",
      readingStatusFilter,
      uncategorized,
      untagged,
      sortBy,
      sortOrder,
      effectiveLibraryIds ?? [],
      effectiveDirectoryPath,
      currentPage,
    ]),
    [favoritesView, debouncedSearch, selectedTags, selectedCategory, authorFilter, publisherFilter, genreFilter, readingStatusFilter, uncategorized, untagged, sortBy, sortOrder, effectiveLibraryIds, effectiveDirectoryPath, currentPage],
  );
  const shelfSignatureRef = useRef(shelfSignature);
  shelfSignatureRef.current = shelfSignature;

  const persistShelfPosition = useCallback(
    (options?: { openedId?: string; anchorId?: string }) => {
      if (typeof window === "undefined") return;
      const signature = shelfSignatureRef.current;
      const existing = readShelfScrollSnapshot(shelfSnapshotKey);
      const reuseOpened = existing && existing.signature === signature ? existing.openedId : null;
      const cards = Array.from(document.querySelectorAll<HTMLElement>("[data-comic-id]"));
      let anchor: HTMLElement | null = null;
      if (options?.anchorId) {
        anchor = cards.find((el) => el.dataset.comicId === options.anchorId) ?? null;
      }
      if (!anchor) {
        const viewportHeight = window.innerHeight || document.documentElement.clientHeight;
        anchor = cards.find((el) => {
          const rect = el.getBoundingClientRect();
          return rect.bottom > 64 && rect.top < viewportHeight - 8;
        }) ?? null;
      }
      const snapshot: ShelfScrollSnapshot = {
        y: Math.max(0, window.scrollY),
        anchorId: anchor?.dataset.comicId ?? null,
        anchorTop: anchor ? anchor.getBoundingClientRect().top : 0,
        openedId: options?.openedId ?? reuseOpened,
        signature,
        ts: Date.now(),
      };
      try {
        sessionStorage.setItem(shelfSnapshotKey, JSON.stringify(snapshot));
      } catch {
        // 存储不可用时仅放弃返回定位
      }
    },
    [shelfSnapshotKey],
  );

  const handleComicCardClick = useCallback(
    (comic: Comic, event?: React.MouseEvent) => {
      if (batchMode) return;
      if (event && (event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey)) return;
      persistShelfPosition({ openedId: comic.id, anchorId: comic.id });
    },
    [batchMode, persistShelfPosition],
  );

  const directoryQueryKey = JSON.stringify([user?.id, user?.role, activeDirectoryLibraryId, effectiveDirectoryPath]);
  // 首页只取前 8 个分类作预览（固定名称排序），完整浏览交给 /directory 独立页
  const previewDirectoryOptions = {
    page: 1,
    pageSize: DIRECTORY_PREVIEW_SIZE,
    sort: DIRECTORY_PREVIEW_SORT,
  };

  const [directoryListingResult, setDirectoryListing] = useState<LibraryDirectoryListResponse | null>(() => {
    const initialLibId =
      selectedLibraryIds.length === 1
        ? selectedLibraryIds[0]
        : directoryLibraryHint;
    if (!initialLibId) return null;
    return getCachedLibraryDirectories(initialLibId, { parent: directoryPath, ...previewDirectoryOptions });
  });
  const [directoryLoading, setDirectoryLoading] = useState(false);
  const [directoryListingKey, setDirectoryListingKey] = useState(directoryQueryKey);
  const directoryListing = directoryListingKey === directoryQueryKey
    && directoryListingResult?.libraryId === activeDirectoryLibraryId
    && directoryListingResult.parent === effectiveDirectoryPath
    && directoryListingResult.page === 1
    && directoryListingResult.pageSize === DIRECTORY_PREVIEW_SIZE ? directoryListingResult : null;

  const handleNavigateDirectory = useCallback(
    (nextPath: string, targetLibraryId?: string) => {
      const libId = targetLibraryId || activeDirectoryLibraryId;
      if (libId && libId !== activeDirectoryLibraryId) {
        // 多书库场景下从目录弹窗选中某书库的分类：先切到该书库，再在书架页原地筛选
        setSelectedLibraryIds([libId]);
        setDirectoryLibraryHint(libId);
        sessionStorage.setItem("homeFilter:dirLibId", libId);
      }
      setDirectoryPath(nextPath);
      if (nextPath) {
        if (libId) {
          setDirectoryLibraryHint(libId);
          sessionStorage.setItem("homeFilter:dirLibId", libId);
        }
      } else {
        sessionStorage.removeItem("homeFilter:dirLibId");
      }
      setCurrentPage(1);
    },
    [activeDirectoryLibraryId]
  );

  const handleDirectoryDialogSelect = useCallback(
    (nextPath: string) => {
      const targetLibraryId = directoryDialog?.libraryId;
      setDirectoryDialog(null);
      if (targetLibraryId) handleNavigateDirectory(nextPath, targetLibraryId);
    },
    [directoryDialog, handleNavigateDirectory]
  );

  useEffect(() => {
    setDirectoryListingKey(directoryQueryKey);
    if (!supportsDirectoryNav || !activeSingleLibrary) {
      if (accessibleLibrariesLoaded) {
        setDirectoryListing(null);
        setDirectoryLoading(false);
      }
      return;
    }
    const targetLibId = activeSingleLibrary.id;
    const cached = getCachedLibraryDirectories(targetLibId, { parent: effectiveDirectoryPath, ...previewDirectoryOptions });
    if (cached) {
      setDirectoryListing(cached);
      setDirectoryLoading(false);
    } else {
      setDirectoryListing(null);
      setDirectoryLoading(true);
    }
    const controller = new AbortController();
    fetchLibraryDirectories(targetLibId, {
      parent: effectiveDirectoryPath,
      ...previewDirectoryOptions,
      signal: controller.signal,
    })
      .then((res) => {
        if (controller.signal.aborted) return;
        setDirectoryListing(res);
        setDirectoryLoading(false);
      })
      .catch((err) => {
        if (controller.signal.aborted) return;
        if (err instanceof LibraryApiError) {
          if (err.status === 400 && effectiveDirectoryPath) {
            setDirectoryPath("");
          } else if (err.status === 401 || err.status === 403) {
            setDirectoryListing(null);
            setDirectoryPath("");
          }
        }
        setDirectoryLoading(false);
      });
    return () => controller.abort();
  }, [supportsDirectoryNav, activeSingleLibrary, accessibleLibrariesLoaded, effectiveDirectoryPath, directoryRefreshTick, user?.id, directoryQueryKey]);

  const activeDirectoryBreadcrumbs = useMemo<LibraryDirectoryBreadcrumb[]>(() => {
    if (!effectiveDirectoryPath) return [];
    if (directoryListing && directoryListing.parent === effectiveDirectoryPath && directoryListing.breadcrumbs.length > 0) {
      return directoryListing.breadcrumbs;
    }
    const parts = effectiveDirectoryPath.split("/").filter(Boolean);
    return parts.map((name, idx) => ({
      name,
      path: parts.slice(0, idx + 1).join("/"),
    }));
  }, [effectiveDirectoryPath, directoryListing]);

  // viewMode 持久化
  useEffect(() => {
    localStorage.setItem("viewMode", viewMode);
  }, [viewMode]);

  const { categories, refetch: refetchCategories, initCategories } = useCategories();

  // 挂载保护期结束后解除保护（延迟 600ms，确保所有首次 effect 都已执行完毕）
  useEffect(() => {
    const timer = setTimeout(() => {
      pageResetGuardRef.current = false;
    }, 600);
    return () => clearTimeout(timer);
  }, []);

  // 分页与目录路径变化时同步 URL 并持久化到 sessionStorage（确保从阅读页/详情页返回时可恢复）
  useEffect(() => {
    const params = new URLSearchParams(window.location.search);
    if (currentPage > 1) {
      params.set("page", String(currentPage));
      sessionStorage.setItem(favoritesView ? "favoritesPage" : "homePage", String(currentPage));
    } else {
      params.delete("page");
      sessionStorage.removeItem(favoritesView ? "favoritesPage" : "homePage");
    }
    if (selectedLibraryIds.length === 1) {
      params.set("lib", selectedLibraryIds[0]);
    } else {
      params.delete("lib");
    }
    const activeDir = typeof effectiveDirectoryPath !== "undefined" ? effectiveDirectoryPath : "";
    if (activeDir) {
      params.set("dir", activeDir);
      sessionStorage.setItem("homeFilter:dir", activeDir);
    } else {
      params.delete("dir");
      sessionStorage.removeItem("homeFilter:dir");
    }
    const query = params.toString();
    const newUrl = `${window.location.pathname}${query ? `?${query}` : ""}${window.location.hash}`;
    window.history.replaceState(window.history.state, "", newUrl);
  }, [currentPage, favoritesView, effectiveDirectoryPath, selectedLibraryIds]);

  // Load pageSize from site settings
  useEffect(() => {
    fetch(apiPath("/api/site-settings"))
      .then((r) => r.json())
      .then((data) => {
        if (data.pageSize) setPageSize(data.pageSize);
      })
      .catch(() => {});
  }, []);

  // 书库展示逻辑作品：目录作品折叠为一项，散本保持独立，并由服务端排序分页。
  const { comics: apiComics, setComics, loading, fetching, total: apiTotal, totalPages, refetch } = useComics({
    seriesView: true,
    page: currentPage,
    pageSize,
    search: debouncedSearch || undefined,
    author: authorFilter || undefined,
    publisher: publisherFilter || undefined,
    genre: genreFilter || undefined,
    tags: selectedTags.length > 0 ? selectedTags : undefined,
    favoritesOnly: favoritesOnly || undefined,
    sortBy: sortBy || undefined,
    sortOrder: sortOrder || undefined,
    category: selectedCategory || undefined,
    readingStatus: readingStatusFilter || undefined,
    uncategorized: uncategorized || undefined,
    untagged: untagged || undefined,
    contentType: onlineShelfActive ? "online" : undefined,
    libraryIds: effectiveLibraryIds,
    directoryPath: effectiveDirectoryPath || undefined,
  });

  const favoriteRequests = useRef(new Set<string>());
  const [favoritePendingIds, setFavoritePendingIds] = useState(new Set<string>());
  const handleToggleFavorite = useCallback(async (id: string) => {
    if (favoriteRequests.current.has(id)) return;
    favoriteRequests.current.add(id);
    setFavoritePendingIds(new Set(favoriteRequests.current));
    try {
      // 系列是书架上的虚拟条目：收藏/取消会作用于它包含的全部卷。
      const seriesId = seriesIdFromShelfId(id);
      const result = seriesId
        ? await toggleSeriesFavorite(seriesId)
        : await toggleComicFavorite(id);
      if (result === null) throw new Error("Favorite update failed");
      setComics((previous) => previous.map((comic) => comic.id === id ? { ...comic, isFavorite: result } : comic));
      invalidateComicsCache();
      if (favoritesOnly) await refetch();
    } catch {
      toast.error(t.contextMenu?.favoriteFailed || "操作失败，请重试");
    } finally {
      favoriteRequests.current.delete(id);
      setFavoritePendingIds(new Set(favoriteRequests.current));
    }
  }, [setComics, favoritesOnly, refetch, toast, t.contextMenu?.favoriteFailed]);

  // 只显示有内容的分类（count > 0）
  const effectiveCategories = categories.filter(c => c.count > 0);

  const activePage = currentPage;
  const setActivePage = setCurrentPage;

  // Reset to page 1 when filters change（使用受保护的 setter，在挂载保护期内不会重置页码）
  const filterKeyRef = useRef(
    JSON.stringify([debouncedSearch, authorFilter, publisherFilter, genreFilter, selectedTags, favoritesOnly, selectedCategory, sortBy, sortOrder, readingStatusFilter, uncategorized, untagged, selectedLibraryIds, effectiveDirectoryPath])
  );
  useEffect(() => {
    const newKey = JSON.stringify([debouncedSearch, authorFilter, publisherFilter, genreFilter, selectedTags, favoritesOnly, selectedCategory, sortBy, sortOrder, readingStatusFilter, uncategorized, untagged, selectedLibraryIds, effectiveDirectoryPath]);
    if (filterKeyRef.current === newKey) return; // 值没变，不重置
    filterKeyRef.current = newKey;
    safeSetCurrentPage(1);
  }, [debouncedSearch, authorFilter, publisherFilter, selectedTags, favoritesOnly, selectedCategory, sortBy, sortOrder, readingStatusFilter, uncategorized, untagged, selectedLibraryIds, effectiveDirectoryPath, safeSetCurrentPage]);

  // Use real comics if API has been initialized (even if current page is empty due to filters)
  const useRealData = apiTotal > 0 || apiComics.length > 0 || initializedRef.current;
  if (useRealData && !initializedRef.current) {
    initializedRef.current = true;
  }
  // 只有首次加载（还没拿到过任何数据）才显示骨架屏。切换筛选/翻页时保留工具栏和列表，
  // 否则整块 UI 会被卸载重建：筛选行闪一下骨架、下拉面板关闭、滚动位置被重置。
  const loadedOnceRef = useRef(false);
  if (!loading && !loadedOnceRef.current) {
    loadedOnceRef.current = true;
  }
  const initialLoading = loading && !loadedOnceRef.current;
  const displayComics: Comic[] = useMemo(() => {
    return apiComics.map(apiToComic);
  }, [apiComics]);

  const { tags: allTags, loaded: tagsLoaded, refresh: fetchTags } = useLibraryTags(user?.id);

  // 标签被重命名/合并/删除后，筛选行候选值也要重新取一遍。
  useEffect(() => {
    const bump = () => setFacetsTick((value) => value + 1);
    window.addEventListener("nowen:tags-updated", bump);
    return () => window.removeEventListener("nowen:tags-updated", bump);
  }, []);

  // 书库筛选行候选值：分类/标签/原作三者互相约束，服务端已保证「不受自身已选值约束」。
  useEffect(() => {
    const controller = new AbortController();
    const timer = setTimeout(() => {
      const params: LibraryFacetParams = {
        category: selectedCategory,
        tags: selectedTags,
        publisher: publisherFilter,
        contentType: onlineShelfActive ? "online" : undefined,
        readingStatus: readingStatusFilter || undefined,
        favoritesOnly,
        uncategorized,
        untagged,
        libraryIds: effectiveLibraryIds,
        directoryPath: effectiveDirectoryPath || null,
      };
      void fetchLibraryFacets(params, controller.signal)
        .then((facets) => {
          setFacetTags(facets.tags);
          setFacetPublishers(facets.publishers);
        })
        .catch(() => {
          // 网络抖动时保留上一次候选值，避免筛选行突然清空
        });
    }, 120);
    return () => {
      clearTimeout(timer);
      controller.abort();
    };
  }, [selectedCategory, selectedTags, publisherFilter, onlineShelfActive, readingStatusFilter, favoritesOnly, uncategorized, untagged, effectiveLibraryIds, effectiveDirectoryPath, facetsTick]);

  // Renamed, merged or deleted selections must not leave an invisible, empty filter.
  // Only reconcile after a successful response, preserving filters while offline.
  useEffect(() => {
    if (!tagsLoaded) return;
    const validTags = new Set(allTags);
    const remaining = selectedTags.filter((tag) => validTags.has(tag));
    if (remaining.length !== selectedTags.length) {
      setSelectedTags(remaining);
      setCurrentPage(1);
    }
  }, [allTags, tagsLoaded, selectedTags]);

  // Filter comics (server-side filtering is primary)
  const filteredComics = useMemo(() => {
    return displayComics;
  }, [displayComics]);

  // ── 滚动位置保存 & 返回定位 ──
  // 持续记录滚动位置（不依赖组件卸载时机，避免路由切换先把滚动归零）
  useEffect(() => {
    let timer: number | null = null;
    let lastSavedY = window.scrollY;
    const flush = () => {
      timer = null;
      if (Math.abs(window.scrollY - lastSavedY) < 1) return;
      lastSavedY = window.scrollY;
      persistShelfPosition();
    };
    const onScroll = () => {
      if (timer !== null) return;
      timer = window.setTimeout(flush, 100);
    };
    const flushNow = () => {
      if (timer !== null) {
        window.clearTimeout(timer);
        timer = null;
      }
      persistShelfPosition();
    };
    const onVisibility = () => {
      if (document.visibilityState === "hidden") flushNow();
    };
    window.addEventListener("scroll", onScroll, { passive: true });
    window.addEventListener("pagehide", flushNow);
    document.addEventListener("visibilitychange", onVisibility);
    return () => {
      if (timer !== null) window.clearTimeout(timer);
      window.removeEventListener("scroll", onScroll);
      window.removeEventListener("pagehide", flushNow);
      document.removeEventListener("visibilitychange", onVisibility);
    };
  }, [persistShelfPosition]);

  // 点击打开漫画的链接时，记住打开的是哪一本以及它的视口位置
  useEffect(() => {
    const handleDocumentClick = (event: MouseEvent) => {
      if (event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
      const target = event.target as Element | null;
      const link = target?.closest?.("a[href]") as HTMLAnchorElement | null;
      if (!link) return;
      const href = link.getAttribute("href") || "";
      if (!/^\/(reader|novel|comic|series)\//.test(href)) return;
      const card = link.closest("[data-comic-id]") as HTMLElement | null;
      if (card?.dataset.comicId) {
        persistShelfPosition({ openedId: card.dataset.comicId, anchorId: card.dataset.comicId });
      } else {
        persistShelfPosition();
      }
    };
    document.addEventListener("click", handleDocumentClick, true);
    return () => document.removeEventListener("click", handleDocumentClick, true);
  }, [persistShelfPosition]);

  // 数据加载完成后恢复位置：把离开时视口里的那本卡片（或打开的那本）放回原处
  const scrollRestoredRef = useRef(false);
  const restoreCleanupRef = useRef<(() => void) | undefined>(undefined);

  const restoreShelfPosition = useCallback(() => {
    if (typeof window === "undefined") return;
    const saved = readShelfScrollSnapshot(shelfSnapshotKey);
    if (!saved || saved.signature !== shelfSignatureRef.current) return;
    if (saved.ts > 0 && Date.now() - saved.ts > 6 * 60 * 60 * 1000) return;

    let cancelled = false;
    let located = false;
    const stop = () => {
      cancelled = true;
    };
    // 用户主动滚动或按键时不再强行拉回
    window.addEventListener("wheel", stop, { passive: true, once: true });
    window.addEventListener("touchstart", stop, { passive: true, once: true });
    window.addEventListener("keydown", stop, { once: true });

    const apply = () => {
      if (cancelled) return;
      let target = saved.y;
      const anchorEl = saved.anchorId ? document.querySelector<HTMLElement>(comicCardSelector(saved.anchorId)) : null;
      if (anchorEl) {
        // 以卡片为锚点恢复，避免图片或筛选区高度变化造成像素偏移
        target = window.scrollY + anchorEl.getBoundingClientRect().top - saved.anchorTop;
      }
      window.scrollTo(0, Math.max(0, target));
      if (!located && saved.openedId && document.querySelector<HTMLElement>(comicCardSelector(saved.openedId))) {
        located = true;
        setLocatedComicId(saved.openedId);
        if (locatedTimerRef.current !== null) window.clearTimeout(locatedTimerRef.current);
        locatedTimerRef.current = window.setTimeout(() => {
          setLocatedComicId(null);
          locatedTimerRef.current = null;
        }, 2600);
      }
    };

    const timers = [0, 60, 160, 320, 600].map((delay) =>
      window.setTimeout(() => requestAnimationFrame(apply), delay),
    );
    return () => {
      cancelled = true;
      timers.forEach((timer) => window.clearTimeout(timer));
      window.removeEventListener("wheel", stop);
      window.removeEventListener("touchstart", stop);
      window.removeEventListener("keydown", stop);
    };
  }, [shelfSnapshotKey]);

  useEffect(() => {
    if (scrollRestoredRef.current) return;
    if (loading) return;
    if (displayComics.length === 0 && fetching) return;
    const saved = readShelfScrollSnapshot(shelfSnapshotKey);
    if (saved && saved.signature !== shelfSignatureRef.current && !accessibleLibrariesLoaded) return;
    scrollRestoredRef.current = true;
    restoreCleanupRef.current = restoreShelfPosition();
  }, [loading, fetching, displayComics.length, accessibleLibrariesLoaded, shelfSignature, shelfSnapshotKey, restoreShelfPosition]);

  useEffect(() => {
    return () => {
      restoreCleanupRef.current?.();
      restoreCleanupRef.current = undefined;
      if (locatedTimerRef.current !== null) {
        window.clearTimeout(locatedTimerRef.current);
        locatedTimerRef.current = null;
      }
    };
  }, []);

  // Sort comics (server-side sorting is primary)
  const sortedComics = useMemo(() => {
    return filteredComics;
  }, [filteredComics]);

  const sortFieldLabel = {
    title: t.home.sortByTitle,
    addedAt: t.home.sortByAdded,
    lastReadAt: t.home.sortByLastRead,
    rating: t.home.sortByRating,
    custom: t.home.sortByCustom,
  }[sortBy] || t.home.sortByTitle;
  const sortDirectionLabel = sortOrder === "asc" ? t.home.ascending : t.home.descending;
  const nextSortDirectionLabel = sortOrder === "asc" ? t.home.descending : t.home.ascending;
  const sortStatus = `${sortFieldLabel} · ${sortDirectionLabel}`;
  const sortToggleLabel = `${sortStatus} → ${nextSortDirectionLabel}`;

  const effectiveTotalPages = Math.max(1, totalPages);

  useEffect(() => {
    if (!loading && !fetching && !pageResetGuardRef.current && currentPage > effectiveTotalPages) {
      setCurrentPage(effectiveTotalPages);
    }
  }, [currentPage, effectiveTotalPages, loading, fetching]);

  const handleTagToggle = (tag: string) => {
    setSelectedTags((prev) =>
      prev.includes(tag) ? prev.filter((t) => t !== tag) : [...prev, tag]
    );
  };

  // 卡片上的标签：只看这一个（替换当前选择），再点一次取消。
  // 只更新筛选状态，由列表原地刷新，不做整页跳转。
  const handleCardTagClick = useCallback((tag: string) => {
    setSelectedTags((prev) => (prev.length === 1 && prev[0] === tag ? [] : [tag]));
  }, []);

  // 卡片上的作者：按该作者筛选，同样原地刷新。
  const handleCardAuthorClick = useCallback((author: string) => {
    setAuthorFilter(author.trim());
  }, []);

  // 卡片上的原作：按该原作筛选，同样原地刷新。
  const handleCardPublisherClick = useCallback((publisher: string) => {
    setPublisherFilter(publisher.trim());
  }, []);

  // Upload handler
  const handleUpload = useCallback(() => {
    setUploadDialogOpen(true);
  }, []);

  // 手动扫描文库
  const handleScanLibrary = useCallback(async () => {
    setScanningLibrary(true);
    try {
      await fetch(apiPath("/api/sync"), { method: "POST" });
      // 等待一小段时间让后端完成扫描
      await new Promise(resolve => setTimeout(resolve, 2000));
      await refetch();
      fetchTags();
    } catch {
      // 扫描失败不影响体验
    } finally {
      setScanningLibrary(false);
    }
  }, [refetch, fetchTags]);

  const handleFileChange = useCallback(
    async (e: React.ChangeEvent<HTMLInputElement>) => {
      const files = e.target.files;
      if (!files || files.length === 0) return;

      setUploading(true);
      try {
        const libId = selectedLibraryId || undefined;
        const result = await uploadComics(files, undefined, libId);
        if (result.success) {
          // 触发后端扫描，确保新文件入库
          try {
            await fetch(apiPath("/api/sync"), { method: "POST" });
          } catch {
            // 扫描失败不影响提示
          }
          await refetch();
          fetchTags();
          toast.success(
            `${t.home.uploadSuccess || "上传成功"}: ${result.successCount}/${result.totalCount}`
          );
        } else {
          toast.error(result.message || t.home.uploadFailed);
        }
      } catch {
        toast.error(t.home.uploadFailed);
      } finally {
        setUploading(false);
        if (fileInputRef.current) fileInputRef.current.value = "";
      }
    },
    [refetch, fetchTags, toast, t, selectedLibraryId]
  );

  // Batch selection handlers (supports Shift+click range selection)
  const toggleSelect = useCallback((id: string, shiftKey?: boolean) => {
    setSelectedIds((prev) => {
      const next = new Set(prev);
      if (shiftKey && lastSelectedIdRef.current && lastSelectedIdRef.current !== id) {
        const anchorIdx = sortedComics.findIndex((c) => c.id === lastSelectedIdRef.current);
        const targetIdx = sortedComics.findIndex((c) => c.id === id);
        if (anchorIdx !== -1 && targetIdx !== -1) {
          const [start, end] = anchorIdx < targetIdx ? [anchorIdx, targetIdx] : [targetIdx, anchorIdx];
          for (let i = start; i <= end; i++) {
            next.add(sortedComics[i].id);
          }
          return next;
        }
      }
      if (next.has(id)) next.delete(id);
      else next.add(id);
      return next;
    });
    lastSelectedIdRef.current = id;
  }, [sortedComics]);

  const handleSelectAll = useCallback(() => {
    const allComicIds = new Set(sortedComics.map((c) => c.id));
    const allComicsSelected = allComicIds.size > 0 && selectedIds.size === allComicIds.size;
    if (allComicsSelected) {
      setSelectedIds(new Set());
    } else {
      setSelectedIds(allComicIds);
    }
    lastSelectedIdRef.current = null;
  }, [sortedComics, selectedIds.size]);

  const handleInvertSelection = useCallback(() => {
    setSelectedIds((prev) => {
      const next = new Set<string>();
      for (const c of sortedComics) {
        if (!prev.has(c.id)) next.add(c.id);
      }
      return next;
    });
    lastSelectedIdRef.current = null;
  }, [sortedComics]);

  const exitBatchMode = useCallback(() => {
    setBatchMode(false);
    setSelectedIds(new Set());
    lastSelectedIdRef.current = null;
    setShowMoveLibraryDialog(false);
  }, []);

  // 批量转移书库：收集选中项来源书库，弹窗中排除（避免选择当前所属书库）
  const selectedSourceLibraryIds = useMemo(() => {
    const ids = new Set<string>();
    for (const c of sortedComics) {
      if (selectedIds.has(c.id) && c.libraryId) ids.add(c.libraryId);
    }
    return Array.from(ids);
  }, [selectedIds, sortedComics]);

  const handleBatchDelete = useCallback(async (deleteFiles?: boolean, deleteEditions = true) => {
    const ids = Array.from(selectedIds);
    if (ids.length === 0) return;
    // 先播放删除动画
    setRemovingIds(new Set(ids));
    // 等动画播完后再真正删除
    setTimeout(async () => {
      const res = await batchOperation("delete", ids, {
        deleteFiles: Boolean(deleteFiles),
        deleteEditions,
      });
      setRemovingIds(new Set());
      if (res.success) {
        exitBatchMode();
        await refetch();
        toast.success(t.comicDetail?.deleteSuccess || "已删除");
      } else {
        toast.error(res.error || "批量删除失败");
      }
    }, 400);
  }, [selectedIds, exitBatchMode, refetch, toast, t]);

  const handleBatchFavorite = useCallback(async () => {
    await batchOperation("favorite", Array.from(selectedIds), { isFavorite: true });
    exitBatchMode();
    await refetch();
  }, [selectedIds, exitBatchMode, refetch]);

  const handleBatchUnfavorite = useCallback(async () => {
    await batchOperation("unfavorite", Array.from(selectedIds));
    exitBatchMode();
    await refetch();
  }, [selectedIds, exitBatchMode, refetch]);

  const handleBatchAddTags = useCallback(
    async (tags: string[]) => {
      const result = await batchOperation("addTags", Array.from(selectedIds), { tags });
      if (result.success) emitTagsUpdated("*", "batch");
      exitBatchMode();
      await refetch();
    },
    [selectedIds, exitBatchMode, refetch]
  );

  const handleBatchSetCategory = useCallback(
    async (categorySlugs: string[]) => {
      await batchOperation("setCategory", Array.from(selectedIds), { categorySlugs });
      exitBatchMode();
      await refetch();
      refetchCategories();
    },
    [selectedIds, exitBatchMode, refetch, refetchCategories]
  );


  const handleBatchRemoveTags = useCallback(
    async (tags: string[]) => {
      const result = await batchOperation("removeTags", Array.from(selectedIds), { tags });
      if (result.success) emitTagsUpdated("*", "batch");
      exitBatchMode();
      await refetch();
    },
    [selectedIds, exitBatchMode, refetch]
  );

  const handleBatchSetReadingStatus = useCallback(
    async (status: string) => {
      await batchOperation("setReadingStatus", Array.from(selectedIds), { readingStatus: status });
      exitBatchMode();
      await refetch();
    },
    [selectedIds, exitBatchMode, refetch]
  );

  // 合并为合集
  const handleMergeToGroup = useCallback(
    async (groupName: string) => {
      const ids = Array.from(selectedIds);
      if (ids.length < 2) return;
      const comicIds: string[] = [];
      const seriesIds: string[] = [];
      for (const id of ids) {
        const seriesId = seriesIdFromShelfId(id);
        if (seriesId) seriesIds.push(seriesId);
        else comicIds.push(id);
      }
      const result = await createGroup(groupName, comicIds, seriesIds);
      if (result.success) {
        toast.success(t.comicGroup?.created?.replace("{count}", "1") || "已创建 1 个合集");
        exitBatchMode();
      }
    },
    [selectedIds, exitBatchMode, toast, t]
  );

  // Drag & Drop handlers
  const handleDragStart = useCallback((id: string) => {
    setDragId(id);
  }, []);

  const handleDragOver = useCallback((id: string) => {
    setDragOverId(id);
  }, []);

  const handleDragEnd = useCallback(async () => {
    if (!dragId || !dragOverId || dragId === dragOverId) {
      setDragId(null);
      setDragOverId(null);
      return;
    }

    const items = [...sortedComics];
    const fromIndex = items.findIndex((c) => c.id === dragId);
    const toIndex = items.findIndex((c) => c.id === dragOverId);

    if (fromIndex === -1 || toIndex === -1) {
      setDragId(null);
      setDragOverId(null);
      return;
    }

    // Reorder
    const [moved] = items.splice(fromIndex, 1);
    items.splice(toIndex, 0, moved);

    // Build new sort orders
    const orders = items.map((c, i) => ({ id: c.id, sortOrder: i }));

    // Switch to custom sort to see the effect
    setSortBy("custom");
    setSortOrder("asc");

    setDragId(null);
    setDragOverId(null);

    await updateSortOrders(orders);
    await refetch();
  }, [dragId, dragOverId, sortedComics, refetch]);

  const selectedHasSeries = useMemo(
    () => Array.from(selectedIds).some((id) => seriesIdFromShelfId(id) !== null),
    [selectedIds]
  );
  const selectedSummary = useMemo(() => {
    let seriesCount = 0;
    let multiFormatCount = 0;
    let estimatedFileCount = 0;
    for (const c of sortedComics) {
      if (!selectedIds.has(c.id)) continue;
      const isSeries = seriesIdFromShelfId(c.id) !== null;
      const edCount = c.editionCount ?? 1;
      if (isSeries) {
        seriesCount++;
        estimatedFileCount += Math.max(1, c.comicCount || 1);
      } else {
        if (edCount > 1) multiFormatCount++;
        estimatedFileCount += Math.max(1, edCount);
      }
    }
    return {
      totalWorks: selectedIds.size,
      seriesCount,
      multiFormatCount,
      estimatedFileCount: Math.max(selectedIds.size, estimatedFileCount),
    };
  }, [sortedComics, selectedIds]);
  const pageHasSeries = useMemo(
    () => sortedComics.some((comic) => seriesIdFromShelfId(comic.id) !== null),
    [sortedComics]
  );
  const hasActiveFilters = !!searchQuery || !!authorFilter || !!publisherFilter || !!genreFilter || !!readingStatusFilter
    || uncategorized || untagged || !!selectedCategory || selectedTags.length > 0 || selectedLibraryIds.length > 0 || !!effectiveDirectoryPath;
  const libraryIsEmpty = apiTotal === 0 && !favoritesOnly && !hasActiveFilters;

  return (
    <>

      <Navbar
        searchQuery={searchQuery}
        onSearchChange={setSearchQuery}
        searchPlaceholder={t.navbar.bookSearchPlaceholder}
        onUpload={handleUpload}
        uploading={uploading}
        onScanLibrary={handleScanLibrary}
        scanning={scanningLibrary}
        withinShell
        secondaryNavigation={accessibleLibraries.length > 0 ? (
          <LibraryTabsBar
            libraries={accessibleLibraries}
            selectedIds={selectedLibraryIds}
            onChange={handleLibraryTabsChange}
            onlineCount={onlineShelfCount}
          />
        ) : undefined}
      />

      {/* Main Content */}
      <div id="library-content-panel" role={accessibleLibraries.length > 0 ? "tabpanel" : undefined} aria-labelledby={accessibleLibraries.length > 0 ? (selectedLibraryIds.length ? selectedLibraryIds.map((id) => `library-tab-library-${id}`).join(" ") : "library-tab-all") : undefined} className={`w-full px-4 sm:px-6 lg:px-8 ${accessibleLibraries.length > 0 ? "pt-[100px] sm:pt-[108px] lg:pt-16" : "pt-14 sm:pt-16"} ${batchMode ? "pb-32" : "pb-20 sm:pb-12"}`}>
      <main className="min-w-0 space-y-4 pt-6 sm:pt-8">
        <h1 className="sr-only">{favoritesOnly ? t.home.favorites : "书库"}</h1>
        {/* Data Source Indicator — 空库提示 */}
        {!initialLoading && displayComics.length === 0 && libraryIsEmpty && (
          <div className="mb-4 flex items-center gap-2 rounded-lg border border-amber-500/20 bg-amber-500/5 px-4 py-3">
            <span className="text-sm text-amber-400">
              {t.home.mockDataNotice}{" "}
              <code className="rounded bg-amber-500/10 px-1.5 py-0.5 font-mono text-xs">.zip</code>{" / "}
              <code className="rounded bg-amber-500/10 px-1.5 py-0.5 font-mono text-xs">.cbz</code>{" / "}
              <code className="rounded bg-amber-500/10 px-1.5 py-0.5 font-mono text-xs">.epub</code>{" / "}
              <code className="rounded bg-amber-500/10 px-1.5 py-0.5 font-mono text-xs">.txt</code>{" "}
              {t.home.mockDataNotice2}{" "}
              <code className="rounded bg-amber-500/10 px-1.5 py-0.5 font-mono text-xs">
                comics/
              </code>{" "}
              {t.home.mockDataNotice3}
            </span>
          </div>
        )}

        {/* Loading — 骨架屏（仅首次加载） */}
        {initialLoading && (
          <div className="space-y-6">
            <section className="home-hero dashboard-glass rounded-2xl p-4 sm:p-6">
              <div className="flex flex-col gap-3 sm:flex-row sm:items-end sm:justify-between">
                <div className="min-w-0">
                  <div className="skeleton-shimmer mb-2 h-6 w-40 rounded" />
                  <div className="skeleton-shimmer h-4 w-64 max-w-full rounded" />
                </div>
                <div className="flex flex-wrap gap-2">
                  <div className="skeleton-shimmer h-9 w-20 rounded-lg" />
                  <div className="skeleton-shimmer h-9 w-20 rounded-lg" />
                </div>
              </div>
            </section>

            {/* 骨架：Tab 栏 */}
            <div className="flex items-center gap-2">
              {[1, 2, 3].map((i) => (
                <div key={i} className="skeleton-shimmer h-8 w-16 rounded-lg" />
              ))}
            </div>
            {/* 骨架：漫画网格 */}
            <div className="library-card-grid">
              {Array.from({ length: 12 }).map((_, i) => (
                <div key={i} className="library-book-card">
                  <div className="library-book-cover skeleton-shimmer" />
                  <div className="space-y-2 p-3">
                    <div className="skeleton-shimmer h-4 w-3/4 rounded" />
                    <div className="flex gap-1.5">
                      <div className="skeleton-shimmer h-4 w-12 rounded-md" />
                      <div className="skeleton-shimmer h-4 w-10 rounded-md" />
                    </div>
                  </div>
                </div>
              ))}
            </div>
          </div>
        )}

        {!initialLoading && (
          <>
            {/* Library Control Console */}
            <section className="rounded-xl dashboard-glass px-3 py-2.5 sm:px-4 sm:py-3 space-y-2">
            {/* Stats + Sort Controls */}
            <div className="library-toolbar">
              <div className="library-toolbar-stats min-w-0">
                <StatsBar
                  totalComics={apiTotal}
                  filteredCount={apiTotal}
                  sortStatus={sortStatus}
                />
              </div>

              {/* Sort and filter controls wrap within the available width. */}
              <div className="library-toolbar-filters min-w-0">
                <div className="flex flex-wrap items-center gap-1.5 sm:gap-2 lg:justify-end">
                {/* Detect Duplicates */}
                <button
                  onClick={() => setShowDuplicates(true)}
                  className="motion-button flex h-8 items-center gap-1.5 rounded-lg border border-border/40 bg-card px-2.5 sm:px-3 text-xs font-medium text-muted transition-all hover:text-foreground"
                  title={t.duplicates.detect}
                >
                  <Copy className="h-3.5 w-3.5" />
                  <span className="hidden sm:inline">{t.duplicates.detect}</span>
                </button>

                {/* Batch Mode Toggle — 仅管理员可见 */}
                {hasManageableLibrary && (
                <button
                  onClick={() => {
                    if (batchMode) exitBatchMode();
                    else setBatchMode(true);
                  }}
                  className={`flex h-8 items-center gap-1.5 rounded-lg px-2.5 sm:px-3 text-xs font-medium transition-all ${
                    batchMode
                      ? "motion-button bg-accent text-white shadow-sm shadow-accent/25"
                      : "bg-card text-muted hover:text-foreground"
                  }`}
                  title={t.navbar.batch}
                >
                  <CheckSquare className="h-3.5 w-3.5" />
                  <span className="hidden sm:inline">{batchMode ? t.navbar.exitBatch : t.navbar.batch}</span>
                </button>
                )}

                {/* Select All & Invert Selection (only in batch mode) */}
                {batchMode && (
                  <>
                    <button
                      onClick={handleSelectAll}
                      className={`flex h-8 items-center gap-1.5 rounded-lg px-2.5 sm:px-3 text-xs font-medium transition-all ${
                        selectedIds.size === sortedComics.length && sortedComics.length > 0
                          ? "bg-accent/20 text-accent"
                          : "bg-card text-muted hover:text-foreground"
                      }`}
                      title={`${t.navbar.selectAll}（支持 Shift+点击区间连选）`}
                    >
                      <CheckCheck className="h-3.5 w-3.5" />
                      <span className="hidden sm:inline">{t.navbar.selectAll}</span>
                    </button>
                    <button
                      onClick={handleInvertSelection}
                      className="flex h-8 items-center gap-1 rounded-lg bg-card px-2.5 text-xs font-medium text-muted transition-all hover:text-foreground"
                      title="反选本页（支持 Shift+点击区间连选）"
                    >
                      <span>反选</span>
                    </button>
                  </>
                )}

                <div className="h-5 w-px bg-border/40" />

                {/* Favorites toggle */}
                <button
                  onClick={() => router.push(favoritesOnly ? "/books" : "/favorites")}
                  aria-pressed={favoritesOnly}
                  className={`flex h-8 items-center gap-1.5 rounded-lg px-2.5 sm:px-3 text-xs font-medium transition-all ${
                    favoritesOnly
                      ? "bg-rose-500/20 text-rose-400"
                      : "bg-card text-muted hover:text-foreground"
                  }`}
                >
                  <span>{favoritesOnly ? "♥" : "♡"}</span>
                  <span className="hidden sm:inline">{t.home.favorites}</span>
                </button>

                {/* Reading Status filter */}
                <select
                  value={readingStatusFilter}
                  onChange={(e) => setReadingStatusFilter(e.target.value)}
                  className="h-8 rounded-lg bg-card px-2 text-xs text-foreground outline-none"
                >
                  <option value="">{t.home.allStatuses}</option>
                  <option value="want">{t.home.statusWant}</option>
                  <option value="reading">{t.home.statusReading}</option>
                  <option value="finished">{t.home.statusFinished}</option>
                </select>

                {/* Uncategorized filter */}
                <button
                  onClick={() => { setUncategorized(!uncategorized); if (!uncategorized) setSelectedCategory(null); }}
                  className={`flex h-8 items-center gap-1 rounded-lg px-2.5 text-xs font-medium transition-all ${
                    uncategorized
                      ? "bg-orange-500/20 text-orange-400"
                      : "bg-card text-muted hover:text-foreground"
                  }`}
                >
                  未分类
                </button>

                {/* Untagged filter */}
                <button
                  onClick={() => { setUntagged(!untagged); if (!untagged) setSelectedTags([]); }}
                  className={`flex h-8 items-center gap-1 rounded-lg px-2.5 text-xs font-medium transition-all ${
                    untagged
                      ? "bg-orange-500/20 text-orange-400"
                      : "bg-card text-muted hover:text-foreground"
                  }`}
                >
                  无标签
                </button>

                {/* Sort selector */}
                <select
                  value={sortBy}
                  onChange={(e) => setSortBy(e.target.value)}
                  className="h-8 rounded-lg bg-card px-2 text-xs text-foreground outline-none"
                >
                  <option value="title">{t.home.sortByTitle}</option>
                  <option value="addedAt">{t.home.sortByAdded}</option>
                  <option value="lastReadAt">{t.home.sortByLastRead}</option>
                  <option value="rating">{t.home.sortByRating}</option>
                  <option value="custom">{t.home.sortByCustom}</option>
                </select>

                <button
                  onClick={() =>
                    setSortOrder((o) => (o === "asc" ? "desc" : "asc"))
                  }
                  className="motion-button flex h-8 w-8 items-center justify-center rounded-lg border border-border/40 bg-card text-muted transition-colors hover:text-foreground"
                  title={sortToggleLabel}
                  aria-label={sortToggleLabel}
                >
                  {sortOrder === "asc" ? "↑" : "↓"}
                </button>
                </div>
              </div>
              <div className="library-view-switch flex shrink-0 items-center rounded-lg border border-border/60 bg-card/50 p-0.5" role="group" aria-label={`${t.comicCard.gridView} / ${t.comicCard.listView}`}>
                <button
                  onClick={() => setViewMode("grid")}
                  aria-label={t.comicCard.gridView}
                  aria-pressed={viewMode === "grid"}
                  title={t.comicCard.gridView}
                  className={`flex h-7 w-7 items-center justify-center rounded-md transition-all duration-200 ${
                    viewMode === "grid"
                      ? "bg-accent text-white shadow-sm"
                      : "text-muted hover:text-foreground"
                  }`}
                >
                  <LayoutGrid className="h-3.5 w-3.5" />
                </button>
                <button
                  onClick={() => setViewMode("list")}
                  aria-label={t.comicCard.listView}
                  aria-pressed={viewMode === "list"}
                  title={t.comicCard.listView}
                  className={`flex h-7 w-7 items-center justify-center rounded-md transition-all duration-200 ${
                    viewMode === "list"
                      ? "bg-accent text-white shadow-sm"
                      : "text-muted hover:text-foreground"
                  }`}
                >
                  <List className="h-3.5 w-3.5" />
                </button>
              </div>
            </div>

            {/* Category Filter */}
            {effectiveCategories.length > 0 && (
              <div className="mt-1.5">
                <CategoryFilter
                  categories={effectiveCategories}
                  selectedCategory={selectedCategory}
                  onCategorySelect={setSelectedCategory}
                />
              </div>
            )}

            {/* Publisher Filter — 「原作」 */}
            <div className="mt-1.5">
              <PublisherFilter
                publishers={facetPublishers}
                selectedPublisher={publisherFilter}
                onSelect={setPublisherFilter}
              />
            </div>

            {/* Tag Filter */}
            <div className="mt-1.5">
              <TagFilter
                tags={facetTags}
                selectedTags={selectedTags}
                onTagToggle={handleTagToggle}
                onClearAll={() => setSelectedTags([])}
                emptyHint={selectedCategory ? t.tagFilter.emptyInScope : undefined}
              />
            </div>

              {/* Active metadata filter chips */}
              {(authorFilter || publisherFilter || genreFilter || selectedCategory || selectedTags.length > 0) && (
                <div className="mt-2 flex flex-wrap items-center gap-2">
                  <span className="text-xs text-muted">筛选:</span>
                  {authorFilter && (
                    <button
                      onClick={() => setAuthorFilter(null)}
                      className="motion-button inline-flex items-center gap-1 rounded-full border border-border/50 bg-card px-2.5 py-1 text-xs text-foreground"
                      title={`${t.metadata?.author || "作者"}: ${authorFilter}`}
                    >
                      {t.metadata?.author || "作者"}: {authorFilter} <span aria-hidden="true">×</span>
                    </button>
                  )}
                  {publisherFilter && (
                    <button
                      onClick={() => setPublisherFilter(null)}
                      className="motion-button inline-flex items-center gap-1 rounded-full border border-border/50 bg-card px-2.5 py-1 text-xs text-foreground"
                      title={`${t.metadata?.publisher || "原作"}: ${publisherFilter}`}
                    >
                      {t.metadata?.publisher || "原作"}: {publisherFilter} <span aria-hidden="true">×</span>
                    </button>
                  )}
                  {genreFilter && (
                    <button
                      onClick={() => setGenreFilter(null)}
                      className="motion-button inline-flex items-center gap-1 rounded-full border border-border/50 bg-card px-2.5 py-1 text-xs text-foreground"
                      title={`${t.metadata?.genre || "类型"}: ${genreFilter}`}
                    >
                      {t.metadata?.genre || "类型"}: {genreFilter} <span aria-hidden="true">×</span>
                    </button>
                  )}
                  {selectedCategory && (
                    <button
                      onClick={() => setSelectedCategory(null)}
                      className="motion-button inline-flex items-center gap-1 rounded-full border border-border/50 bg-card px-2.5 py-1 text-xs text-foreground"
                      title={`${t.categoryFilter?.label || "分类"}: ${effectiveCategories.find((c) => c.slug === selectedCategory)?.name || selectedCategory}`}
                    >
                      {t.categoryFilter?.label || "分类"}: {effectiveCategories.find((c) => c.slug === selectedCategory)?.name || selectedCategory} <span aria-hidden="true">×</span>
                    </button>
                  )}
                  {selectedTags.map((tag) => (
                    <button
                      key={tag}
                      onClick={() => handleTagToggle(tag)}
                      className="motion-button inline-flex items-center gap-1 rounded-full border border-border/50 bg-card px-2.5 py-1 text-xs text-foreground"
                      title={`${t.comicDetail?.tagsLabel || "标签"}: ${tag}（点击移除）`}
                    >
                      {t.comicDetail?.tagsLabel || "标签"}: {tag} <span aria-hidden="true">×</span>
                    </button>
                  ))}
                  {selectedTags.length > 1 && (
                    <span className="text-xs text-muted" title="多选标签取交集：只显示同时拥有这些标签的作品">
                      同时包含 {selectedTags.length} 个标签
                    </span>
                  )}
                </div>
              )}

              {/* Clear filters — visible when any filter is active */}
              {hasActiveFilters && (
                <div className="flex items-center">
                  <button
                    onClick={() => {
                      setSearchQuery("");
                      setAuthorFilter(null);
                      setPublisherFilter(null);
                      setGenreFilter(null);
                      setCurrentPage(1);
                      sessionStorage.removeItem(favoritesView ? "favoritesPage" : "homePage");
                      setReadingStatusFilter("");
                      setUncategorized(false);
                      setUntagged(false);
                      setSelectedCategory(null);
                      setSelectedTags([]);
                      setSelectedLibraryIds([]);
                      setDirectoryPath("");
                      sessionStorage.removeItem("homeFilter:dir");
                      sessionStorage.removeItem("homeFilter:dirLibId");
                    }}
                    className="motion-button flex h-8 items-center gap-1.5 rounded-lg border border-border/40 px-3 text-xs font-medium text-muted transition-colors hover:text-foreground hover:border-border"
                  >
                    ✖ {t.dataExport?.clearFilters || "清除筛选"}
                  </button>
                </div>
              )}
            </section>

            {/* Directory Classification Navigation (derived from physical directory prefixes, separate from manual Categories) */}
            {!favoritesOnly && !supportsDirectoryNav && selectedLibraryIds.length !== 1 && accessibleLibraries.length > 1 && multiDepthComicLibraries.length > 0 && (
              <section
                aria-label={t.directoryNav?.label || "目录分类"}
                className="flex flex-wrap items-center gap-2 rounded-xl border border-border/40 bg-card/40 px-3.5 py-2.5 text-xs"
              >
                <span className="inline-flex items-center gap-1.5 font-medium text-muted">
                  <FolderTree className="h-3.5 w-3.5 text-accent" />
                  {t.directoryNav?.label || "目录分类"}：
                </span>
                <span className="text-muted/80">
                  {t.directoryNav?.selectSingleLibraryHint || "选择单个开启多层深度的漫画书库后可按目录分类浏览"}
                </span>
                <div className="flex flex-wrap items-center gap-1.5">
                  {multiDepthComicLibraries.map((lib) => (
                    <button
                      key={lib.id}
                      type="button"
                      onClick={() => setDirectoryDialog({ libraryId: lib.id, startPath: "" })}
                      className="inline-flex h-7 items-center gap-1 rounded-lg border border-accent/30 bg-accent/10 px-2.5 text-xs font-medium text-accent transition-colors hover:bg-accent/20"
                    >
                      <Folder className="h-3 w-3" />
                      <span>{lib.name}</span>
                      <ChevronRight className="h-3 w-3 opacity-70" />
                    </button>
                  ))}
                </div>
              </section>
            )}

            {((supportsDirectoryNav && ((directoryListing?.directories.length ?? 0) > 0 || !!effectiveDirectoryPath || directoryLoading)) || (!!activeSingleLibrary && !!effectiveDirectoryPath)) && (
              <section
                aria-label={t.directoryNav?.label || "目录分类"}
                className="rounded-xl dashboard-glass px-3.5 py-3 sm:px-4 sm:py-3.5 space-y-3"
              >
                <div className="flex flex-wrap items-center justify-between gap-2">
                  <nav aria-label={t.directoryNav?.label || "目录分类"} className="flex flex-wrap items-center gap-1 text-xs min-w-0">
                    <span className="mr-1 inline-flex items-center gap-1 rounded-md bg-accent/12 px-2 py-0.5 text-[11px] font-medium text-accent">
                      <FolderTree className="h-3 w-3" />
                      {t.directoryNav?.label || "目录分类"}
                    </span>
                    <button
                      type="button"
                      onClick={() => handleNavigateDirectory("")}
                      className={`rounded-md px-2 py-1 font-medium transition-colors ${
                        !effectiveDirectoryPath
                          ? "bg-accent text-white shadow-sm"
                          : "text-muted hover:bg-card hover:text-foreground"
                      }`}
                    >
                      {t.directoryNav?.allWorks || "全部作品"}
                    </button>
                    {activeDirectoryBreadcrumbs.map((crumb, idx) => {
                      const isCurrent = idx === activeDirectoryBreadcrumbs.length - 1;
                      return (
                        <span key={crumb.path} className="inline-flex items-center gap-1 min-w-0">
                          <ChevronRight className="h-3.5 w-3.5 shrink-0 text-muted/60" />
                          <button
                            type="button"
                            onClick={() => handleNavigateDirectory(crumb.path)}
                            className={`max-w-[180px] truncate rounded-md px-2 py-1 font-medium transition-colors ${
                              isCurrent
                                ? "bg-accent/15 text-accent"
                                : "text-muted hover:bg-card hover:text-foreground"
                            }`}
                            title={crumb.name}
                          >
                            {crumb.name}
                          </button>
                        </span>
                      );
                    })}
                    {directoryLoading && (
                      <Loader2 className="ml-1 h-3.5 w-3.5 animate-spin text-muted" />
                    )}
                  </nav>

                  <div className="flex items-center gap-1.5">
                    {effectiveDirectoryPath && (
                      <>
                      <button
                        type="button"
                        onClick={() => {
                          const parentCrumb =
                            activeDirectoryBreadcrumbs.length > 1
                              ? activeDirectoryBreadcrumbs[activeDirectoryBreadcrumbs.length - 2].path
                              : "";
                          handleNavigateDirectory(parentCrumb);
                        }}
                        className="inline-flex h-7 items-center gap-1 rounded-lg border border-border/50 bg-card px-2.5 text-xs font-medium text-muted transition-colors hover:text-foreground"
                      >
                        <ArrowLeft className="h-3 w-3" />
                        <span>{t.directoryNav?.upOneLevel || "返回上级"}</span>
                      </button>
                      {activeDirectoryBreadcrumbs.length > 1 && (
                        <button
                          type="button"
                          onClick={() => handleNavigateDirectory("")}
                          className="inline-flex h-7 items-center rounded-lg border border-border/50 bg-card px-2.5 text-xs font-medium text-muted transition-colors hover:text-foreground"
                        >
                          {t.directoryNav?.allWorks || "全部作品"}
                        </button>
                      )}
                      </>
                    )}
                    {supportsDirectoryNav && (directoryListing?.directories.length ?? 0) > 0 && (
                      <button
                        type="button"
                        onClick={toggleDirectoryPreview}
                        aria-expanded={directoryPreviewOpen}
                        aria-controls="books-directory-preview"
                        title={directoryPreviewOpen ? "收起目录分类预览" : "展开目录分类预览"}
                        className="inline-flex h-7 items-center gap-1 rounded-lg border border-accent/30 bg-accent/10 px-2.5 text-xs font-medium text-accent transition-colors hover:bg-accent/20"
                      >
                        {directoryPreviewOpen ? (
                          <ChevronUp className="h-3.5 w-3.5" />
                        ) : (
                          <ChevronDown className="h-3.5 w-3.5" />
                        )}
                        <span>{directoryPreviewOpen ? "收起" : "展开"}</span>
                      </button>
                    )}
                  </div>
                </div>

                {supportsDirectoryNav && (directoryListing?.directories.length ?? 0) > 0 && directoryPreviewOpen && (
                  <div id="books-directory-preview">
                    <DirectoryCategoryGrid
                      nodes={directoryListing!.directories}
                      viewMode="card"
                      variant="preview"
                      onOpen={(node) => handleNavigateDirectory(node.path)}
                    />
                  </div>
                )}

                {supportsDirectoryNav && (directoryListing?.directories.length ?? 0) > 0 && (
                  <>
                    <div className="flex flex-wrap items-center justify-between gap-2">
                      <span className="text-[11px] text-muted">
                        {(directoryListing!.total ?? 0) > directoryListing!.directories.length
                          ? `仅显示前 ${directoryListing!.directories.length} 个，共 ${directoryListing!.total ?? 0} 个分类`
                          : `共 ${directoryListing!.total ?? 0} 个分类`}
                        {!directoryPreviewOpen ? " · 已折叠，点「展开」查看封面" : ""}
                      </span>
                      <button
                        type="button"
                        onClick={() => {
                          if (!activeDirectoryLibraryId) return;
                          setDirectoryDialog({
                            libraryId: activeDirectoryLibraryId,
                            startPath: effectiveDirectoryPath,
                          });
                        }}
                        className="inline-flex h-8 items-center gap-1 rounded-lg border border-accent/30 bg-accent/10 px-3 text-xs font-medium text-accent transition-colors hover:bg-accent/20"
                      >
                        <span>查看全部 {directoryListing!.total ?? 0} 个分类</span>
                        <ChevronRight className="h-3.5 w-3.5" />
                      </button>
                    </div>
                  </>
                )}
              </section>
            )}

            {/* Library Content Header */}
            <div className="mt-6 mb-5 flex flex-col sm:flex-row sm:items-end justify-between gap-1">
              <div>
                <h2 className="text-base font-semibold text-foreground text-balance">
                  {favoritesOnly
                    ? "我的收藏"
                    : onlineShelfActive
                      ? "在线书库"
                      : activeDirectoryBreadcrumbs.length > 0
                        ? `${t.directoryNav?.allWorks || "全部作品"} / ${activeDirectoryBreadcrumbs.map((c) => c.name).join(" / ")}`
                        : t.directoryNav?.allWorks || "全部作品"}
                </h2>
                <p className="text-[11px] text-muted mt-0.5">
                  {`${apiTotal} 项作品`}
                  {activePage > 1 ? ` · 第 ${activePage} 页` : ""}
                </p>
              </div>
            </div>
            {/* Comics Grid */}
            <div aria-busy={fetching}>
            {sortedComics.length > 0 ? (
              <div
                className={
                  viewMode === "grid"
                    ? "library-card-grid"
                    : "grid grid-cols-1 gap-2 sm:gap-3"
                }
              >
                {sortedComics.map((comic, index) => (
                    <ScrollReveal
                      key={comic.id}
                      disabled={index < 20}
                      delay={index >= 20 ? (index - 20) % 6 * 50 : 0}
                      className={index >= 20 ? (viewMode === "grid" ? "cv-auto-card" : "cv-auto-list-item") : undefined}
                    >
                    <ComicCard
                      comic={comic}
                      located={locatedComicId === comic.id}
                      onClick={handleComicCardClick}
                      isReal={useRealData}
                      viewMode={viewMode}
                      appearance="shelf"
                      onToggleFavorite={hasManageableLibrary ? handleToggleFavorite : undefined}
                      favoritePending={favoritePendingIds.has(comic.id)}
                      batchMode={batchMode}
                      isSelected={selectedIds.has(comic.id)}
                      onSelect={toggleSelect}
                      draggable={sortBy === "custom" && !batchMode && !pageHasSeries}
                      onDragStart={handleDragStart}
                      onDragOver={handleDragOver}
                      onDragEnd={handleDragEnd}
                      isDragOver={dragOverId === comic.id}
                      isDragging={dragId === comic.id}
                      tagData={comic.tagData}
                      onAuthorClick={handleCardAuthorClick}
                      onPublisherClick={handleCardPublisherClick}
                      onTagClick={handleCardTagClick}
                      animationIndex={index < 20 ? index : undefined}
                      isRemoving={removingIds.has(comic.id)}
                      onContextMenu={handleComicContextMenu}
                    />
                    </ScrollReveal>
                ))}
              </div>
            ) : (
              <div className="flex flex-col items-center justify-center py-24 sm:py-32 text-center">
                <div className="mb-4 flex h-20 w-20 items-center justify-center rounded-2xl bg-card">
                  <span className="text-4xl">{favoritesOnly ? "❤️" : onlineShelfActive ? "🌐" : libraryIsEmpty ? "📚" : "🔍"}</span>
                </div>
                <h3 className="mb-2 text-lg font-medium text-foreground/80">
                  {favoritesOnly ? "暂无匹配的收藏" : onlineShelfActive ? "在线书库还是空的" : libraryIsEmpty ? t.home.emptyLibrary : t.home.noMatchingComics}
                </h3>
                <p className="max-w-sm text-sm text-muted mb-5">
                  {onlineShelfActive
                    ? "去「在线书源」搜索书籍，点击「加入书库」后就会出现在这里。"
                    : hasActiveFilters ? t.home.noMatchingHint : favoritesOnly ? "收藏的作品会显示在这里。" : t.home.emptyLibraryHint}
                </p>
                {/* 引导性操作按钮 */}
                <div className="flex flex-wrap items-center justify-center gap-3">
                  {onlineShelfActive && !searchQuery && !authorFilter ? (
                    <button
                      onClick={() => router.push("/sources")}
                      className="flex items-center gap-2 rounded-lg bg-accent px-4 py-2.5 text-sm font-medium text-white transition-colors hover:bg-accent-hover"
                    >
                      <BookOpen className="h-4 w-4" /> 去在线书源添加
                    </button>
                  ) : favoritesOnly && !hasActiveFilters ? (
                    <button
                      onClick={() => router.push("/books")}
                      className="flex items-center gap-2 rounded-lg bg-accent px-4 py-2.5 text-sm font-medium text-white transition-colors hover:bg-accent-hover"
                    >
                      <BookOpen className="h-4 w-4" /> {t.dashboard.browseLibrary}
                    </button>
                  ) : libraryIsEmpty ? (
                    <>
                      <button
                        onClick={handleUpload}
                        className="flex items-center gap-2 rounded-lg bg-accent px-4 py-2.5 text-sm font-medium text-white transition-colors hover:bg-accent-hover"
                      >
                        <Upload className="h-4 w-4" />
                        {t.dataExport?.uploadFiles || "上传文件"}
                      </button>
                      <button
                        onClick={() => {
                          fetch(apiPath("/api/sync"), { method: "POST" }).then(() => refetch());
                        }}
                        className="flex items-center gap-2 rounded-lg border border-border/60 px-4 py-2.5 text-sm font-medium text-foreground transition-colors hover:bg-card"
                      >
                        🔄 {t.dataExport?.scanDirs || "扫描目录"}
                      </button>
                    </>
                  ) : (
                    <button
                      onClick={() => {
                        setSearchQuery("");
                        setSelectedTags([]);
                        setCurrentPage(1);
                        sessionStorage.removeItem(favoritesView ? "favoritesPage" : "homePage");
                        setReadingStatusFilter("");
                        setUncategorized(false);
                        setUntagged(false);
                        setSelectedCategory(null);
                        setSelectedLibraryIds([]);
                      }}
                      className="flex items-center gap-2 rounded-lg bg-accent px-4 py-2.5 text-sm font-medium text-white transition-colors hover:bg-accent-hover"
                    >
                      ✖ {t.dataExport?.clearFilters || "清除筛选条件"}
                    </button>
                  )}
                </div>
              </div>
            )}
            </div>

            {/* Pagination */}
            {effectiveTotalPages > 1 && (
              <div className="mt-6 sm:mt-8 flex flex-wrap items-center justify-center gap-1.5 sm:gap-2">
                <button
                  onClick={() => setActivePage(1)}
                  disabled={activePage === 1}
                  className="motion-button flex h-8 w-8 sm:h-9 sm:w-9 items-center justify-center rounded-lg border border-border/60 text-sm text-muted transition-colors hover:border-border hover:text-foreground disabled:opacity-30 disabled:pointer-events-none"
                  title={t.home.firstPage}
                >
                  «
                </button>
                <button
                  onClick={() => setActivePage((p) => Math.max(1, p - 1))}
                  disabled={activePage === 1}
                  className="motion-button flex h-8 w-8 sm:h-9 sm:w-9 items-center justify-center rounded-lg border border-border/60 text-sm text-muted transition-colors hover:border-border hover:text-foreground disabled:opacity-30 disabled:pointer-events-none"
                  title={t.home.prevPage}
                >
                  ‹
                </button>

                {(() => {
                  const pages: (number | string)[] = [];
                  const maxVisible = typeof window !== "undefined" && window.innerWidth < 640 ? 5 : 7;
                  if (effectiveTotalPages <= maxVisible) {
                    for (let i = 1; i <= effectiveTotalPages; i++) pages.push(i);
                  } else {
                    pages.push(1);
                    if (activePage > 3) pages.push("...");
                    const start = Math.max(2, activePage - 1);
                    const end = Math.min(effectiveTotalPages - 1, activePage + 1);
                    for (let i = start; i <= end; i++) pages.push(i);
                    if (activePage < effectiveTotalPages - 2) pages.push("...");
                    pages.push(effectiveTotalPages);
                  }
                  return pages.map((p, idx) =>
                    typeof p === "string" ? (
                      <span key={`ellipsis-${idx}`} className="px-0.5 sm:px-1 text-muted">
                        ...
                      </span>
                    ) : (
                      <button
                        key={p}
                        onClick={() => setActivePage(p)}
                        className={`flex h-8 min-w-[32px] sm:h-9 sm:min-w-[36px] items-center justify-center rounded-lg px-1.5 sm:px-2 text-xs sm:text-sm font-medium transition-colors ${
                          activePage === p
                            ? "bg-accent text-white"
                            : "motion-button border border-border/60 text-muted hover:border-border hover:text-foreground"
                        }`}
                      >
                        {p}
                      </button>
                    )
                  );
                })()}

                <button
                  onClick={() => setActivePage((p) => Math.min(effectiveTotalPages, p + 1))}
                  disabled={activePage === effectiveTotalPages}
                  className="motion-button flex h-8 w-8 sm:h-9 sm:w-9 items-center justify-center rounded-lg border border-border/60 text-sm text-muted transition-colors hover:border-border hover:text-foreground disabled:opacity-30 disabled:pointer-events-none"
                  title={t.home.nextPage}
                >
                  ›
                </button>
                <button
                  onClick={() => setActivePage(effectiveTotalPages)}
                  disabled={activePage === effectiveTotalPages}
                  className="motion-button flex h-8 w-8 sm:h-9 sm:w-9 items-center justify-center rounded-lg border border-border/60 text-sm text-muted transition-colors hover:border-border hover:text-foreground disabled:opacity-30 disabled:pointer-events-none"
                  title={t.home.lastPage}
                >
                  »
                </button>

                <span className="ml-2 sm:ml-3 text-xs text-muted">
                  {activePage} / {effectiveTotalPages}
                </span>

                {/* 页码跳转 */}
                <div className="ml-2 sm:ml-3 flex items-center gap-1">
                  <input
                    type="number"
                    min={1}
                    max={effectiveTotalPages}
                    placeholder={t.home.pageInputPlaceholder || "页码"}
                    className="w-14 sm:w-16 rounded-lg border border-border/60 bg-card px-2 py-1 text-xs text-center text-foreground outline-none focus:border-accent/50 transition-colors [appearance:textfield] [&::-webkit-outer-spin-button]:appearance-none [&::-webkit-inner-spin-button]:appearance-none"
                    onKeyDown={(e) => {
                      if (e.key === "Enter") {
                        if (e.nativeEvent.isComposing || e.keyCode === 229) return;
                        const val = parseInt((e.target as HTMLInputElement).value, 10);
                        if (val >= 1 && val <= effectiveTotalPages) {
                          setActivePage(val);
                          (e.target as HTMLInputElement).value = "";
                          (e.target as HTMLInputElement).blur();
                        }
                      }
                    }}
                    onBlur={(e) => {
                      const val = parseInt(e.target.value, 10);
                      if (val >= 1 && val <= effectiveTotalPages) {
                        setActivePage(val);
                        e.target.value = "";
                      }
                    }}
                  />
                  <button
                    onClick={(e) => {
                      const input = (e.currentTarget as HTMLElement).previousElementSibling as HTMLInputElement;
                      const val = parseInt(input?.value, 10);
                      if (val >= 1 && val <= effectiveTotalPages) {
                        setActivePage(val);
                        input.value = "";
                      }
                    }}
                    className="motion-button rounded-lg border border-border/60 px-2 py-1 text-xs text-muted hover:text-foreground hover:border-border transition-colors"
                  >
                    {t.home.goToPage || "跳转"}
                  </button>
                </div>

                <div className="hidden sm:flex ml-4 items-center gap-1.5">
                  <LayoutGrid className="h-3.5 w-3.5 text-muted" />
                  <select
                    value={pageSize}
                    onChange={(e) => {
                      const newSize = parseInt(e.target.value);
                      setPageSize(newSize);
                      setCurrentPage(1);
                      fetch(apiPath("/api/site-settings"))
                        .then((r) => r.json())
                        .then((data) => {
                          fetch(apiPath("/api/site-settings"), {
                            method: "PUT",
                            headers: { "Content-Type": "application/json" },
                            body: JSON.stringify({ ...data, pageSize: newSize }),
                          });
                        })
                        .catch(() => {});
                    }}
                    className="motion-button rounded-lg border border-border/60 bg-card px-2 py-1 text-xs text-foreground outline-none focus:border-accent/50 transition-colors"
                  >
                    {[12, 24, 36, 48, 60, 96].map((n) => (
                      <option key={n} value={n}>{n}</option>
                    ))}
                  </select>
                </div>
              </div>
            )}
          </>
        )}
      </main>
    </div>

      {/* Batch Toolbar */}
      {batchMode && selectedIds.size > 0 && (
        <BatchToolbar
          selectedCount={selectedIds.size}
          onCancel={exitBatchMode}
          onDelete={isAdmin ? handleBatchDelete : undefined}
          selectedSummary={selectedSummary}
          onFavorite={handleBatchFavorite}
          onUnfavorite={handleBatchUnfavorite}
          onAddTags={selectedHasSeries ? undefined : handleBatchAddTags}
          onSetCategory={selectedHasSeries ? undefined : handleBatchSetCategory}
          onRemoveTags={selectedHasSeries ? undefined : handleBatchRemoveTags}
          onSetReadingStatus={selectedHasSeries ? undefined : handleBatchSetReadingStatus}
          onMoveToLibrary={() => setShowMoveLibraryDialog(true)}
          onMergeGroup={selectedIds.size >= 2 ? () => setShowMergeDialog(true) : undefined}
          onAddToGroup={() => setShowAddToGroup(true)}
          isAdmin={hasManageableLibrary}
        />
      )}

      {/* 批量转移书库弹窗（二期：整批原子，系列整部转移） */}
      {showMoveLibraryDialog && (
        <MoveToLibraryDialog
          open={showMoveLibraryDialog}
          onClose={() => setShowMoveLibraryDialog(false)}
          subtitle={`已选 ${selectedIds.size} 项`}
          excludeLibraryIds={selectedSourceLibraryIds}
          allowSkip
          onConfirm={async (targetLibraryId, strategy) => {
            const result = await moveComicsToLibrary(Array.from(selectedIds), targetLibraryId, strategy);
            invalidateComicsCache();
            exitBatchMode();
            toast.success(
              result.skippedCount > 0
                ? `已转移 ${result.count} 项，跳过 ${result.skippedCount} 项`
                : `已转移 ${result.count} 项`,
            );
            await refetch();
          }}
          hint="整批原子：任一失败全部回滚。系列条目会整部一起转移（系列 ID 不变、各卷 ID 变化）；普通漫画保持原相对路径，同盘立即完成，跨盘自动复制校验。阅读进度、书签、标签、分享均保留。"
        />
      )}

      {/* Merge Group Dialog */}
      {showMergeDialog && (
        <MergeGroupDialog
          selectedCount={selectedIds.size}
          onConfirm={(name) => {
            handleMergeToGroup(name);
            setShowMergeDialog(false);
          }}
          onClose={() => setShowMergeDialog(false)}
        />
      )}

      {/* Add to Group Dialog */}
      {showAddToGroup && (
        <AddToGroupDialog
          comicIds={Array.from(selectedIds)}
          onClose={() => setShowAddToGroup(false)}
          onDone={() => {
            setShowAddToGroup(false);
            exitBatchMode();
            toast.success(t.comicGroup?.addToGroup || "已加入合集");
          }}
        />
      )}
      {/* 漫画右键菜单 */}
      {contextMenu && (
        <ComicContextMenu
          x={contextMenu.x}
          y={contextMenu.y}
          comicId={contextMenu.comic.id}
          comicTitle={contextMenu.comic.title}
          isFavorite={contextMenu.comic.isFavorite}
          isAdmin={hasManageableLibrary}
          canFavorite
          canDelete={isAdmin}
          onClose={() => setContextMenu(null)}
          onRead={(id) => {
            const seriesId = seriesIdFromShelfId(id);
            if (seriesId) {
              persistShelfPosition({ openedId: id, anchorId: id });
              router.push(`/series/${seriesId}`);
              return;
            }
            const c = sortedComics.find((c) => c.id === id);
            if (c) {
              persistShelfPosition({ openedId: id, anchorId: id });
              const isNovel = c.type === "novel" || (!c.type && c.filename && /\.(txt|epub|mobi|azw3|html|htm)$/i.test(c.filename));
              router.push(isNovel ? `/novel/${id}` : `/reader/${id}`);
            }
          }}
          onDetail={(id) => {
            const seriesId = seriesIdFromShelfId(id);
            persistShelfPosition({ openedId: id, anchorId: id });
            router.push(seriesId ? `/series/${seriesId}` : `/comic/${id}`);
          }}
          onToggleFavorite={handleToggleFavorite}
          onAddToGroup={(id) => {
            setContextAddToGroupIds([id]);
          }}
          onDelete={(id) => {
            const target = sortedComics.find((c) => c.id === id) || (contextMenu?.comic?.id === id ? contextMenu.comic : null);
            if (!target) return;
            setContextDeleteFiles(false);
            setContextDeleteEditions(true);
            setContextDeleteTarget(target);
          }}
        />
      )}

      {/* 右键菜单单本/单系列删除确认弹窗 */}
      {contextDeleteTarget && (
        <>
          <div
            className="fixed inset-0 z-[70] bg-black/60 backdrop-blur-sm animate-backdrop-in"
            onClick={() => {
              if (!contextDeleting) setContextDeleteTarget(null);
            }}
          />
          <div className="fixed left-1/2 top-1/2 z-[70] w-[calc(100%-2rem)] max-w-md -translate-x-1/2 -translate-y-1/2 rounded-2xl border border-border bg-card p-6 shadow-2xl animate-modal-in">
            <h3 className="text-lg font-semibold text-foreground">
              {seriesIdFromShelfId(contextDeleteTarget.id) ? "删除目录作品" : (t.comicDetail?.confirmDelete || "确认删除")}
            </h3>
            <p className="mt-2 text-sm text-muted">
              即将删除 <span className="font-medium text-foreground">{contextDeleteTarget.title}</span>
              {seriesIdFromShelfId(contextDeleteTarget.id)
                ? `（目录系列，共 ${Math.max(1, contextDeleteTarget.comicCount || 1)} 个文件/章节）`
                : (contextDeleteTarget.editionCount ?? 1) > 1
                  ? `（多格式合并作品，共 ${contextDeleteTarget.editionCount} 个格式版本）`
                  : ""}
              。
            </p>
            <div className="mt-4 space-y-2">
              <label
                className="flex cursor-pointer items-center gap-3 rounded-lg border border-border/60 p-3 transition-colors hover:bg-card/80"
                onClick={() => setContextDeleteFiles(false)}
              >
                <div className={`flex h-4 w-4 items-center justify-center rounded-full border-2 ${!contextDeleteFiles ? "border-accent" : "border-muted/50"}`}>
                  {!contextDeleteFiles && <div className="h-2 w-2 rounded-full bg-accent" />}
                </div>
                <div>
                  <div className="text-sm font-medium text-foreground">{t.comicDetail?.deleteRecordOnly || "仅移除记录"}</div>
                  <div className="text-xs text-muted">{t.comicDetail?.deleteRecordOnlyDesc || "从书库移除，保留磁盘源文件"}</div>
                </div>
              </label>
              <label
                className="flex cursor-pointer items-center gap-3 rounded-lg border border-red-500/30 p-3 transition-colors hover:bg-red-500/5"
                onClick={() => setContextDeleteFiles(true)}
              >
                <div className={`flex h-4 w-4 items-center justify-center rounded-full border-2 ${contextDeleteFiles ? "border-red-500" : "border-muted/50"}`}>
                  {contextDeleteFiles && <div className="h-2 w-2 rounded-full bg-red-500" />}
                </div>
                <div>
                  <div className="text-sm font-medium text-red-400">{t.comicDetail?.deleteWithFiles || "同时删除磁盘源文件"}</div>
                  <div className="text-xs text-muted">{t.comicDetail?.deleteWithFilesDesc || "从书库移除并删除磁盘源文件（自动清理空子目录），不可恢复"}</div>
                </div>
              </label>
            </div>
            {(contextDeleteTarget.editionCount ?? 1) > 1 && !seriesIdFromShelfId(contextDeleteTarget.id) && (
              <label className="mt-3 flex cursor-pointer items-center gap-2.5 rounded-lg border border-border/50 bg-background/40 px-3 py-2 text-xs text-foreground">
                <input
                  type="checkbox"
                  checked={contextDeleteEditions}
                  onChange={(e) => setContextDeleteEditions(e.target.checked)}
                  className="h-4 w-4 rounded border-border accent-accent"
                />
                <span>同时删除该书关联的全部 {contextDeleteTarget.editionCount} 个格式版本</span>
              </label>
            )}
            <div className="mt-5 flex justify-end gap-3">
              <button
                disabled={contextDeleting}
                onClick={() => setContextDeleteTarget(null)}
                className="rounded-lg bg-card px-4 py-2 text-sm text-foreground disabled:opacity-50"
              >
                {t.common.cancel}
              </button>
              <button
                disabled={contextDeleting}
                onClick={async () => {
                  const target = contextDeleteTarget;
                  if (!target) return;
                  setContextDeleting(true);
                  setRemovingIds(new Set([target.id]));
                  const seriesId = seriesIdFromShelfId(target.id);
                  const res = seriesId
                    ? await deleteSeriesContent(seriesId, {
                        deleteContent: true,
                        deleteFiles: contextDeleteFiles,
                        deleteEditions: contextDeleteEditions,
                      })
                    : await deleteComicById(target.id, contextDeleteFiles, contextDeleteEditions);
                  setContextDeleting(false);
                  setRemovingIds(new Set());
                  setContextDeleteTarget(null);
                  if (res.success) {
                    await refetch();
                    toast.success(t.comicDetail?.deleteSuccess || "已删除");
                  } else {
                    toast.error(res.error || "删除失败");
                  }
                }}
                className={`rounded-lg px-4 py-2 text-sm font-medium text-white disabled:opacity-50 ${contextDeleteFiles ? "bg-red-600 hover:bg-red-700" : "bg-red-500 hover:bg-red-600"}`}
              >
                {contextDeleting
                  ? "删除中..."
                  : contextDeleteFiles
                    ? (t.comicDetail?.deleteWithFiles || "删除源文件")
                    : (t.common.delete || "确认删除")}
              </button>
            </div>
          </div>
        </>
      )}

      {/* 右键菜单"加入合集"弹窗 */}
      {contextAddToGroupIds && (
        <AddToGroupDialog
          comicIds={contextAddToGroupIds}
          onClose={() => setContextAddToGroupIds(null)}
          onDone={() => {
            setContextAddToGroupIds(null);
            toast.success(t.comicGroup?.addToGroup || "已加入合集");
          }}
        />
      )}

      {/* Duplicate Detector */}
      <DuplicateDetector
        open={showDuplicates}
        onClose={() => setShowDuplicates(false)}
        onDeleted={refetch}
      />

      {/* 目录分类选择弹窗：选定目录后在书架页原地筛选作品 */}
      <DirectoryCategoryDialog
        open={!!directoryDialog}
        libraryId={directoryDialog?.libraryId ?? ""}
        libraryName={
          directoryDialog
            ? accessibleLibraries.find((lib) => lib.id === directoryDialog.libraryId)?.name
            : ""
        }
        startPath={directoryDialog?.startPath ?? ""}
        onClose={() => setDirectoryDialog(null)}
        onSelect={handleDirectoryDialogSelect}
      />

      {/* Unified Upload Dialog */}
      <UploadDialog
        open={uploadDialogOpen}
        onClose={() => setUploadDialogOpen(false)}
        defaultLibraryId={selectedLibraryId}
        onUploaded={async () => { await refetch(); fetchTags(); }}
      />
    </>
  );
}
