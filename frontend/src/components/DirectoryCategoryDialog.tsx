"use client";

import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import {
  ArrowLeft,
  ChevronRight,
  Folder,
  FolderTree,
  LayoutGrid,
  List,
  Loader2,
  Search,
  X,
} from "lucide-react";
import ModalDialog from "@/components/ModalDialog";
import DirectoryCategoryGrid, { type DirectoryCategoryViewMode } from "@/components/DirectoryCategoryGrid";
import { useTranslation } from "@/lib/i18n";
import {
  fetchLibraryDirectories,
  getCachedLibraryDirectories,
  LibraryApiError,
  type LibraryDirectoryBreadcrumb,
  type LibraryDirectoryNode,
  type LibraryDirectorySort,
} from "@/api/libraries";

const CATEGORY_PAGE_SIZE = 24;
const CATEGORY_VIEW_STORAGE_KEY = "directoryCategoryView";
const CATEGORY_SORT_STORAGE_KEY = "directoryCategorySort";
const CATEGORY_COLUMNS_STORAGE_KEY = "directoryCategoryColumns";
const CATEGORY_COLUMNS_OPTIONS = [3, 4, 5, 6, 7, 8];
const DEFAULT_CATEGORY_COLUMNS = 6;
/** 滚动到距底部多少像素时预加载下一页 */
const LOAD_MORE_ROOT_MARGIN = "200px 0px";

const CATEGORY_SORT_OPTIONS: { value: LibraryDirectorySort; label: string }[] = [
  { value: "name", label: "名称排序" },
  { value: "works_desc", label: "作品数从多到少" },
  { value: "works_asc", label: "作品数从少到多" },
];

function useDebouncedValue<T>(value: T, delay: number): T {
  const [debouncedValue, setDebouncedValue] = useState(value);
  useEffect(() => {
    const timer = setTimeout(() => setDebouncedValue(value), delay);
    return () => clearTimeout(timer);
  }, [value, delay]);
  return debouncedValue;
}

function readStoredSort(): LibraryDirectorySort {
  if (typeof window !== "undefined") {
    const saved = localStorage.getItem(CATEGORY_SORT_STORAGE_KEY);
    if (saved && CATEGORY_SORT_OPTIONS.some((option) => option.value === saved)) {
      return saved as LibraryDirectorySort;
    }
  }
  return "name";
}

function readStoredView(): DirectoryCategoryViewMode {
  if (typeof window !== "undefined") {
    const saved = localStorage.getItem(CATEGORY_VIEW_STORAGE_KEY);
    if (saved === "card" || saved === "list") return saved;
  }
  return "card";
}

function readStoredColumns(): number {
  if (typeof window !== "undefined") {
    const saved = Number(localStorage.getItem(CATEGORY_COLUMNS_STORAGE_KEY));
    if (CATEGORY_COLUMNS_OPTIONS.includes(saved)) return saved;
  }
  return DEFAULT_CATEGORY_COLUMNS;
}

function describeDirectoryError(err: unknown): string {
  if (err instanceof LibraryApiError) {
    if (err.status === 401 || err.status === 403) return "无权访问该书库的目录分类";
    if (err.status === 404) return "书库不存在";
    if (err.status === 400) return "目录路径无效或超出层级限制";
    return err.message || "目录加载失败";
  }
  return "目录加载失败";
}

interface DirectoryCategoryDialogProps {
  open: boolean;
  libraryId: string;
  libraryName?: string;
  /** 打开时定位到的目录路径，空字符串表示顶级 */
  startPath?: string;
  onClose: () => void;
  /** 选定目录后回调：传空字符串表示清除目录筛选（全部作品） */
  onSelect: (path: string) => void;
}

/**
 * 目录分类选择弹窗：只负责选择目录。
 * - 点击带子目录标记的分类：弹窗内下钻到下一层；
 * - 点击叶子分类 / 「查看本目录作品」：回调 onSelect 并关闭，由书架页原地筛选作品；
 * - 目录列表滚动到底部自动加载下一页（每页 24 个），直到全部加载完。
 */
export default function DirectoryCategoryDialog({
  open,
  libraryId,
  libraryName,
  startPath = "",
  onClose,
  onSelect,
}: DirectoryCategoryDialogProps) {
  const t = useTranslation();
  const [currentPath, setCurrentPath] = useState(startPath);
  const [categoryQuery, setCategoryQuery] = useState("");
  const debouncedQuery = useDebouncedValue(categoryQuery, 250);
  const trimmedQuery = debouncedQuery.trim();
  const [categorySort, setCategorySort] = useState<LibraryDirectorySort>(readStoredSort);
  const [categoryView, setCategoryView] = useState<DirectoryCategoryViewMode>(readStoredView);
  const [categoryColumns, setCategoryColumns] = useState<number>(readStoredColumns);

  const [nodes, setNodes] = useState<LibraryDirectoryNode[]>([]);
  const [total, setTotal] = useState(0);
  const [breadcrumbState, setBreadcrumbState] = useState<{
    parent: string;
    items: LibraryDirectoryBreadcrumb[];
  } | null>(null);
  const [loaded, setLoaded] = useState(false);
  const [loading, setLoading] = useState(false);
  const [hasMore, setHasMore] = useState(false);
  const [error, setError] = useState("");
  const [reloadTick, setReloadTick] = useState(0);

  const scrollRef = useRef<HTMLDivElement | null>(null);
  const sentinelRef = useRef<HTMLDivElement | null>(null);
  const requestIdRef = useRef(0);
  const nextPageRef = useRef(2);
  const hasMoreRef = useRef(false);
  const loadingRef = useRef(false);
  const errorRef = useRef("");
  const controllerRef = useRef<AbortController | null>(null);
  const paramsRef = useRef({ open, libraryId, parent: currentPath, query: trimmedQuery, sort: categorySort });
  paramsRef.current = { open, libraryId, parent: currentPath, query: trimmedQuery, sort: categorySort };

  // 分页加载：append=true 时把新一页追加到已有列表（按 path 去重）
  const loadPage = useCallback(async (page: number, append: boolean, controller: AbortController) => {
    const {
      open: isOpen,
      libraryId: libId,
      parent,
      query,
      sort,
    } = paramsRef.current;
    if (!isOpen || !libId) return;
    const requestId = requestIdRef.current;
    loadingRef.current = true;
    setLoading(true);
    if (append) {
      errorRef.current = "";
      setError("");
    }
    try {
      const res = await fetchLibraryDirectories(libId, {
        parent,
        page,
        pageSize: CATEGORY_PAGE_SIZE,
        q: query,
        sort,
        signal: controller.signal,
      });
      if (requestId !== requestIdRef.current || controller.signal.aborted) return;
      setNodes((prev) => {
        if (!append) return res.directories;
        const seen = new Set(prev.map((node) => node.path));
        return [...prev, ...res.directories.filter((node) => !seen.has(node.path))];
      });
      setTotal(res.total);
      if (res.parent === parent && res.breadcrumbs.length > 0) {
        setBreadcrumbState({ parent, items: res.breadcrumbs });
      }
      const lastPage = Math.max(1, res.totalPages);
      nextPageRef.current = page + 1;
      const more = page < lastPage;
      hasMoreRef.current = more;
      setHasMore(more);
      setLoaded(true);
    } catch (err) {
      if (requestId !== requestIdRef.current || controller.signal.aborted) return;
      const message = describeDirectoryError(err);
      errorRef.current = message;
      setError(message);
    } finally {
      if (requestId === requestIdRef.current) {
        loadingRef.current = false;
        setLoading(false);
      }
    }
  }, []);

  // 每次打开时回到书架页当前所在目录，并清空搜索
  const wasOpenRef = useRef(false);
  useEffect(() => {
    if (open && !wasOpenRef.current) {
      setCurrentPath(startPath || "");
      setCategoryQuery("");
      setReloadTick(0);
    }
    wasOpenRef.current = open;
  }, [open, startPath]);

  useEffect(() => {
    localStorage.setItem(CATEGORY_SORT_STORAGE_KEY, categorySort);
  }, [categorySort]);

  useEffect(() => {
    localStorage.setItem(CATEGORY_VIEW_STORAGE_KEY, categoryView);
  }, [categoryView]);

  useEffect(() => {
    localStorage.setItem(CATEGORY_COLUMNS_STORAGE_KEY, String(categoryColumns));
  }, [categoryColumns]);

  // 目录 / 搜索 / 排序变化或重新打开时：取消旧请求并重置列表，从第 1 页开始
  useEffect(() => {
    if (!open || !libraryId) return;
    requestIdRef.current += 1;
    controllerRef.current?.abort();
    const controller = new AbortController();
    controllerRef.current = controller;
    loadingRef.current = false;
    hasMoreRef.current = false;
    nextPageRef.current = 2;
    errorRef.current = "";
    setNodes([]);
    setTotal(0);
    setBreadcrumbState(null);
    setHasMore(false);
    setLoaded(false);
    setError("");
    scrollRef.current?.scrollTo({ top: 0 });

    const cached = getCachedLibraryDirectories(libraryId, {
      parent: currentPath,
      page: 1,
      pageSize: CATEGORY_PAGE_SIZE,
      q: trimmedQuery,
      sort: categorySort,
    });
    if (cached) {
      setNodes(cached.directories);
      setTotal(cached.total);
      if (cached.parent === currentPath && cached.breadcrumbs.length > 0) {
        setBreadcrumbState({ parent: currentPath, items: cached.breadcrumbs });
      }
      nextPageRef.current = 2;
      const more = cached.totalPages > 1;
      hasMoreRef.current = more;
      setHasMore(more);
      setLoaded(true);
      setLoading(false);
      loadingRef.current = false;
      return () => controller.abort();
    }
    void loadPage(1, false, controller);
    return () => controller.abort();
  }, [open, libraryId, currentPath, trimmedQuery, categorySort, reloadTick, loadPage]);

  // 下滑加载下一页（由底部哨兵触发或手动重试）
  const loadMore = useCallback(() => {
    const { open: isOpen } = paramsRef.current;
    if (!isOpen || loadingRef.current || !hasMoreRef.current || errorRef.current) return;
    const controller = controllerRef.current;
    if (!controller || controller.signal.aborted) return;
    void loadPage(nextPageRef.current, true, controller);
  }, [loadPage]);
  const loadMoreRef = useRef(loadMore);
  loadMoreRef.current = loadMore;

  const retryLoadMore = useCallback(() => {
    errorRef.current = "";
    setError("");
    loadMoreRef.current();
  }, []);

  // 底部哨兵进入视口（提前 200px）时自动加载下一页
  useEffect(() => {
    if (!open) return;
    const root = scrollRef.current;
    const target = sentinelRef.current;
    if (!root || !target || typeof IntersectionObserver === "undefined") return;
    const observer = new IntersectionObserver(
      (entries) => {
        for (const entry of entries) {
          if (entry.isIntersecting) loadMoreRef.current();
        }
      },
      { root, rootMargin: LOAD_MORE_ROOT_MARGIN, threshold: 0 }
    );
    observer.observe(target);
    return () => observer.disconnect();
  }, [open, hasMore, loaded, loading, error, nodes.length, currentPath, trimmedQuery, categorySort]);

  const breadcrumbs = useMemo<LibraryDirectoryBreadcrumb[]>(() => {
    if (breadcrumbState && breadcrumbState.parent === currentPath && breadcrumbState.items.length > 0) {
      return breadcrumbState.items;
    }
    if (!currentPath) return [];
    const parts = currentPath.split("/").filter(Boolean);
    return parts.map((name, idx) => ({ name, path: parts.slice(0, idx + 1).join("/") }));
  }, [breadcrumbState, currentPath]);

  const goToDirectory = (path: string) => {
    setCurrentPath(path);
    setCategoryQuery("");
  };

  const handleOpenNode = (node: LibraryDirectoryNode) => {
    if (node.hasChildren) {
      goToDirectory(node.path);
      return;
    }
    onSelect(node.path);
  };

  const clearSearch = () => {
    setCategoryQuery("");
  };

  const handleRetryFirstPage = () => {
    if (currentPath) {
      goToDirectory("");
      return;
    }
    setReloadTick((tick) => tick + 1);
  };

  return (
    <ModalDialog
      open={open}
      onClose={onClose}
      ariaLabelledBy="directory-category-dialog-title"
      className="w-[calc(100vw-0.75rem)] sm:w-[min(980px,calc(100vw-2.5rem))]"
    >
      <div className="flex max-h-[calc(100dvh-2.5rem)] flex-col overflow-hidden rounded-2xl border border-border/60 bg-card text-foreground sm:max-h-[min(820px,calc(100dvh-3rem))]">
        {/* 固定头部：标题 + 路径面包屑 + 主操作 */}
        <div className="flex items-start justify-between gap-3 border-b border-border/50 px-4 py-3 sm:px-5">
          <div className="min-w-0 space-y-1.5">
            <h2
              id="directory-category-dialog-title"
              className="flex items-center gap-1.5 text-sm font-semibold text-foreground"
            >
              <FolderTree className="h-4 w-4 shrink-0 text-accent" />
              <span>{t.directoryNav?.label || "目录分类"}</span>
              {libraryName && (
                <span className="truncate text-xs font-normal text-muted">· {libraryName}</span>
              )}
            </h2>
            <nav aria-label="目录路径" className="flex flex-wrap items-center gap-1 text-xs">
              <button
                type="button"
                onClick={() => goToDirectory("")}
                className={`rounded-md px-2 py-1 font-medium transition-colors ${
                  !currentPath
                    ? "bg-accent/15 text-accent"
                    : "text-muted hover:bg-card hover:text-foreground"
                }`}
              >
                {t.directoryNav?.allWorks || "全部作品"}
              </button>
              {breadcrumbs.map((crumb, index) => {
                const isCurrent = index === breadcrumbs.length - 1;
                return (
                  <span key={crumb.path} className="inline-flex min-w-0 items-center gap-1">
                    <ChevronRight className="h-3.5 w-3.5 shrink-0 text-muted/60" />
                    <button
                      type="button"
                      onClick={() => goToDirectory(crumb.path)}
                      className={`max-w-[170px] truncate rounded-md px-2 py-1 font-medium transition-colors ${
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
              {currentPath && (
                <button
                  type="button"
                  onClick={() => {
                    const parentPath =
                      breadcrumbs.length > 1 ? breadcrumbs[breadcrumbs.length - 2].path : "";
                    goToDirectory(parentPath);
                  }}
                  className="ml-1 inline-flex h-7 items-center gap-1 rounded-lg border border-border/50 bg-card px-2.5 text-xs font-medium text-muted transition-colors hover:text-foreground"
                >
                  <ArrowLeft className="h-3 w-3" />
                  <span>{t.directoryNav?.upOneLevel || "返回上级"}</span>
                </button>
              )}
            </nav>
          </div>
          <div className="flex shrink-0 items-center gap-1.5">
            <button
              type="button"
              onClick={() => onSelect(currentPath)}
              className="inline-flex h-8 items-center gap-1 rounded-lg bg-accent px-3 text-xs font-medium text-white transition-colors hover:bg-accent-hover"
            >
              {currentPath
                ? t.directoryNav?.viewCurrentDirectoryWorks || "查看本目录作品"
                : t.directoryNav?.allWorks || "全部作品"}
            </button>
            <button
              type="button"
              onClick={onClose}
              aria-label="关闭"
              title="关闭"
              className="flex h-8 w-8 items-center justify-center rounded-lg text-muted transition-colors hover:bg-muted hover:text-foreground"
            >
              <X className="h-4 w-4" />
            </button>
          </div>
        </div>

        {/* 固定工具条：搜索 / 排序 / 视图切换 */}
        <div className="flex flex-wrap items-center gap-2 border-b border-border/50 px-4 py-2.5 sm:px-5">
          <div className="relative min-w-[140px] flex-1">
            <Search className="pointer-events-none absolute left-2.5 top-1/2 h-3.5 w-3.5 -translate-y-1/2 text-muted/80" />
            <input
              data-autofocus
              value={categoryQuery}
              onChange={(event) => setCategoryQuery(event.target.value)}
              placeholder="搜索本层目录，如 大本営 / TYPE"
              aria-label="搜索本层目录"
              className="h-9 w-full rounded-lg border border-border/60 bg-card pl-8 pr-7 text-xs text-foreground outline-none transition-colors placeholder:text-muted/70 focus:border-accent/50"
            />
            {categoryQuery && (
              <button
                type="button"
                onClick={clearSearch}
                className="absolute right-1.5 top-1/2 flex h-6 w-6 -translate-y-1/2 items-center justify-center rounded text-muted transition-colors hover:text-foreground"
                title="清空搜索"
                aria-label="清空搜索"
              >
                <X className="h-3.5 w-3.5" />
              </button>
            )}
          </div>
          <select
            value={categorySort}
            onChange={(event) => setCategorySort(event.target.value as LibraryDirectorySort)}
            className="h-9 rounded-lg border border-border/60 bg-card px-2 text-xs text-foreground outline-none transition-colors focus:border-accent/50"
            aria-label="目录排序"
          >
            {CATEGORY_SORT_OPTIONS.map((option) => (
              <option key={option.value} value={option.value}>
                {option.label}
              </option>
            ))}
          </select>
          {categoryView === "card" && (
            <div
              className="flex h-9 items-center gap-1 rounded-lg border border-border/60 bg-card px-2 text-xs text-muted"
              title="调节每行显示的封面数量（数量越少封面越大）"
            >
              <LayoutGrid className="h-3.5 w-3.5 shrink-0" />
              <span className="whitespace-nowrap">每行</span>
              <select
                value={categoryColumns}
                onChange={(event) => setCategoryColumns(Number(event.target.value))}
                className="h-full cursor-pointer bg-transparent text-xs text-foreground outline-none"
                aria-label="每行封面数量"
              >
                {CATEGORY_COLUMNS_OPTIONS.map((count) => (
                  <option key={count} value={count}>
                    {count} 个
                  </option>
                ))}
              </select>
            </div>
          )}
          <div className="flex rounded-lg border border-border/60 bg-card/60 p-0.5">
            <button
              type="button"
              onClick={() => setCategoryView("card")}
              className={`flex h-8 w-8 items-center justify-center rounded-md transition-colors ${
                categoryView === "card" ? "bg-accent text-white" : "text-muted hover:text-foreground"
              }`}
              title="大卡片视图"
              aria-label="大卡片视图"
              aria-pressed={categoryView === "card"}
            >
              <LayoutGrid className="h-4 w-4" />
            </button>
            <button
              type="button"
              onClick={() => setCategoryView("list")}
              className={`flex h-8 w-8 items-center justify-center rounded-md transition-colors ${
                categoryView === "list" ? "bg-accent text-white" : "text-muted hover:text-foreground"
              }`}
              title="列表视图"
              aria-label="列表视图"
              aria-pressed={categoryView === "list"}
            >
              <List className="h-4 w-4" />
            </button>
          </div>
        </div>

        {/* 可滚动内容区：目录卡片 / 列表，下滑加载更多 */}
        <div
          ref={scrollRef}
          className="min-h-[180px] flex-1 overflow-y-auto overscroll-contain px-4 py-3 sm:px-5"
        >
          {error && nodes.length === 0 ? (
            <div className="flex flex-col items-center justify-center gap-2.5 py-10 text-center">
              <p className="text-sm text-muted">{error}</p>
              <button
                type="button"
                onClick={handleRetryFirstPage}
                className="rounded-lg border border-border/60 px-3 py-1.5 text-xs text-foreground transition-colors hover:bg-card"
              >
                {currentPath ? "回到目录分类首页" : "重试"}
              </button>
            </div>
          ) : loading && nodes.length === 0 ? (
            <div className="flex items-center justify-center gap-2 py-14 text-sm text-muted">
              <Loader2 className="h-4 w-4 animate-spin" />
              正在加载目录分类…
            </div>
          ) : nodes.length > 0 ? (
            <div className="space-y-2.5">
              <div className="flex items-center justify-between gap-2 text-[11px] text-muted">
                <span>
                  {trimmedQuery
                    ? `匹配「${trimmedQuery}」共 ${total} 个分类`
                    : `共 ${total} 个分类`}
                </span>
              </div>
              <DirectoryCategoryGrid
                nodes={nodes}
                viewMode={categoryView}
                columns={categoryColumns}
                onOpen={handleOpenNode}
              />
              <div
                ref={sentinelRef}
                className="flex flex-col items-center justify-center gap-1.5 py-3 text-center text-[11px] text-muted"
              >
                {error ? (
                  <>
                    <span>{error}</span>
                    <button
                      type="button"
                      onClick={retryLoadMore}
                      className="rounded-lg border border-border/60 px-3 py-1.5 text-xs text-foreground transition-colors hover:bg-card"
                    >
                      重试加载
                    </button>
                  </>
                ) : loading ? (
                  <span className="inline-flex items-center gap-1.5">
                    <Loader2 className="h-3.5 w-3.5 animate-spin" />
                    正在加载更多分类…
                  </span>
                ) : hasMore ? (
                  <span>继续下滑加载更多</span>
                ) : (
                  <span>已加载全部 {total} 个分类</span>
                )}
              </div>
            </div>
          ) : trimmedQuery ? (
            <div className="flex flex-col items-center justify-center gap-2.5 py-10 text-center">
              <Folder className="h-7 w-7 text-muted/60" />
              <p className="text-sm text-muted">
                当前目录下没有匹配「{trimmedQuery}」的分类
              </p>
              <button
                type="button"
                onClick={clearSearch}
                className="rounded-lg border border-border/60 px-3 py-1.5 text-xs text-foreground transition-colors hover:bg-card"
              >
                清除搜索
              </button>
            </div>
          ) : (
            <div className="flex flex-col items-center justify-center gap-2.5 py-10 text-center">
              <Folder className="h-7 w-7 text-muted/60" />
              <p className="text-sm text-muted">
                {currentPath ? "当前目录下没有更多子目录" : "该书库暂无目录分类"}
              </p>
              {currentPath && (
                <button
                  type="button"
                  onClick={() => onSelect(currentPath)}
                  className="rounded-lg border border-border/60 px-3 py-1.5 text-xs text-foreground transition-colors hover:bg-card"
                >
                  查看本目录作品
                </button>
              )}
            </div>
          )}
        </div>

        {/* 固定底部：提示 + 加载进度 */}
        <div className="flex flex-wrap items-center justify-between gap-2 border-t border-border/50 px-4 py-2.5 text-[11px] text-muted sm:px-5">
          <span>点击带箭头的分类进入下一层，选中后按该目录筛选书架作品</span>
          {loaded && (
            <span aria-live="polite">
              {nodes.length < total
                ? `已显示 ${nodes.length} / ${total} 个分类`
                : `${total} 个分类已全部加载`}
            </span>
          )}
        </div>
      </div>
    </ModalDialog>
  );
}
