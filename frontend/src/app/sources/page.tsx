"use client";

import { Fragment, useCallback, useEffect, useMemo, useRef, useState } from "react";
import Link from "next/link";
import { useRouter } from "next/navigation";
import {
  BookOpen,
  Check,
  ChevronDown,
  ChevronLeft,
  ChevronRight,
  Compass,
  Download,
  Globe2,
  Layers,
  Loader2,
  Plus,
  RefreshCw,
  Search,
  ShieldAlert,
} from "lucide-react";
import { PageContent, PageHeader } from "@/components/PageHeader";
import { useToast } from "@/components/Toast";
import { apiPath } from "@/lib/base-path";
import { onlineComicId } from "@/lib/online-id";
import { ONLINE_SHELF_ID, ONLINE_SHELF_NAME } from "@/lib/online-shelf";
import { loadSourceCatalogCache, saveSourceCatalogCache } from "@/lib/source-catalog-cache";
import { UNGROUPED_FILTER, loadGroupPref, matchesGroupFilter, saveGroupPref } from "@/lib/source-group-pref";
import { deriveGroupInfo } from "@/lib/source-groups";
import {
  loadSearchSnapshot,
  saveSearchSnapshot,
  type SearchSnapshot,
} from "@/lib/source-search-cache";
import {
  fetchOnlineLibraryCount,
  fetchSourceCatalog,
  fetchSourceGroups,
  streamSearchSources,
  setOnlineLibrary,
  type SourceBookGroup,
  type SourceGroupInfo,
  type SourceInstance,
  type SourceSearchFailure,
} from "@/api/sources";

type Tab = "search" | "discover";

const SEARCH_HISTORY_KEY = "nowen.online.searchHistory";
const SEARCH_HISTORY_LIMIT = 12;

function loadSearchHistory(): string[] {
  if (typeof window === "undefined") return [];
  try {
    const raw = window.localStorage.getItem(SEARCH_HISTORY_KEY);
    if (!raw) return [];
    const parsed = JSON.parse(raw) as unknown;
    if (!Array.isArray(parsed)) return [];
    return parsed.filter((item): item is string => typeof item === "string").slice(0, SEARCH_HISTORY_LIMIT);
  } catch {
    return [];
  }
}

function saveSearchHistory(history: string[]): void {
  if (typeof window === "undefined") return;
  try {
    window.localStorage.setItem(SEARCH_HISTORY_KEY, JSON.stringify(history.slice(0, SEARCH_HISTORY_LIMIT)));
  } catch {
    // History is a convenience; a full quota must not break search.
  }
}

/** 组的封面/详情以第一个有封面或第一个来源为准。 */
function coverOf(group: SourceBookGroup): { url: string; instanceId: string } | null {
  for (const hit of group.sources) {
    if (hit.book.coverUrl) {
      return { url: hit.book.coverUrl, instanceId: hit.instanceId };
    }
  }
  return null;
}

/** 没测到速度的书源排在最后，而不是当成「0 毫秒」。 */
function latencyRank(hit: { latencyMs?: number }): number {
  return hit.latencyMs && hit.latencyMs > 0 ? hit.latencyMs : Number.POSITIVE_INFINITY;
}

/** 详情、加入书库、阅读默认走最快的那个书源。 */
function primaryHit(group: SourceBookGroup) {
  if (group.sources.length === 0) return group.sources[0];
  return [...group.sources].sort((a, b) => latencyRank(a) - latencyRank(b))[0];
}

function hostOf(baseUrl?: string): string {
  if (!baseUrl) return "";
  try {
    return new URL(baseUrl).host;
  } catch {
    return baseUrl;
  }
}

export default function OnlineSourcesPage() {
  const toast = useToast();
  const { replace: replaceUrl } = useRouter();
  const [tab, setTab] = useState<Tab>("search");
  const [instances, setInstances] = useState<SourceInstance[]>([]);
  const [catalogLoading, setCatalogLoading] = useState(true);
  const [query, setQuery] = useState("");
  const [submittedQuery, setSubmittedQuery] = useState("");
  const [page, setPage] = useState(1);
  const [groups, setGroups] = useState<SourceBookGroup[]>([]);
  const [failures, setFailures] = useState<SourceSearchFailure[]>([]);
  const [hasSearched, setHasSearched] = useState(false);
  const [loading, setLoading] = useState(false);
  const [libraryIds, setLibraryIds] = useState<Set<string>>(() => new Set());
  const [pendingKeys, setPendingKeys] = useState<Set<string>>(() => new Set());
  const [shelfCount, setShelfCount] = useState(0);
  const [history, setHistory] = useState<string[]>([]);
  // 搜索页与发现页各记各的分组；刷新后仍然停在上次选的那个。
  const [groupFilter, setGroupFilter] = useState(() => loadGroupPref("search"));
  const [sourceGroups, setSourceGroups] = useState<SourceGroupInfo[]>([]);
  const [ungroupedCount, setUngroupedCount] = useState(0);
  const [groupTotal, setGroupTotal] = useState(0);
  /** 当前结果集是什么时候拿到的；有值说明列表来自缓存或上一次搜索。 */
  const [resultsAt, setResultsAt] = useState<number | null>(null);
  /** 站内模糊匹配回来的、标题里根本没有关键词的结果默认折起来。 */
  const [showLowRelevance, setShowLowRelevance] = useState(false);
  const streamAbortRef = useRef<(() => void) | null>(null);
  const lowRelevanceCount = useMemo(() => groups.filter((group) => group.relevance === "low").length, [groups]);

  useEffect(() => {
    let cancelled = false;
    // 先用上次的快照把列表铺出来，页面不再为每次冷启动空等一个转圈；
    // 请求回来再对齐（书源增删改在这个页面之外发生，快照可能过时）。
    const cached = loadSourceCatalogCache();
    if (cached && cached.instances.length > 0) {
      const enabled = cached.instances.filter((item) => item.enabled);
      setInstances(enabled);
      setCatalogLoading(false);
      const derived = deriveGroupInfo(enabled);
      setSourceGroups(derived.groups);
      setUngroupedCount(derived.ungrouped);
      setGroupTotal(derived.total);
    }
    fetchSourceCatalog()
      .then((catalog) => {
        if (cancelled) return;
        setInstances(catalog.instances.filter((item) => item.enabled));
        saveSourceCatalogCache({
          instances: catalog.instances.map((item) => ({ ...item, options: undefined })),
          providers: catalog.providers || [],
          stats: cached?.stats ?? null,
        });
      })
      .catch(() => {
        if (!cancelled) toast.error("无法加载在线书源列表");
      })
      .finally(() => {
        if (!cancelled) setCatalogLoading(false);
      });
    return () => {
      cancelled = true;
    };
  }, [toast]);

  useEffect(() => {
    setHistory(loadSearchHistory());
  }, []);

  useEffect(() => {
    let cancelled = false;
    fetchSourceGroups()
      .then((response) => {
        if (cancelled) return;
        setSourceGroups(response.groups);
        // 下拉里要显示「全部分组（N）」和「未分组（N）」，光有组名不够。
        setUngroupedCount(response.ungrouped);
        const grouped = response.groups.reduce((sum, group) => sum + group.count + (group.disabled || 0), 0);
        setGroupTotal(grouped + response.ungrouped);
      })
      .catch(() => {
        // A missing group list only hides the filter; search still works.
      });
    return () => {
      cancelled = true;
    };
  }, []);

  // Abort an in-flight stream when the page unmounts.
  useEffect(() => () => streamAbortRef.current?.(), []);

  const refreshShelfCount = useCallback(() => {
    fetchOnlineLibraryCount()
      .then(setShelfCount)
      .catch(() => {});
  }, []);

  useEffect(() => {
    refreshShelfCount();
  }, [refreshShelfCount]);

  /** 把缓存的结果直接铺到页面上，不发任何请求。 */
  const restoreSnapshot = useCallback((snapshot: SearchSnapshot) => {
    const inLibrary = new Set<string>();
    snapshot.groups.forEach((group) => {
      group.sources.forEach((hit) => {
        if (hit.inLibrary) inLibrary.add(onlineComicId(hit.instanceId, hit.book.id));
      });
    });
    setGroups(snapshot.groups);
    setFailures(snapshot.failures || []);
    setLibraryIds(inLibrary);
    setHasSearched(true);
    setLoading(false);
    setSubmittedQuery(snapshot.query);
    setPage(snapshot.page);
    setResultsAt(snapshot.at);
  }, []);

  const runSearch = useCallback(
    (keyword: string, targetPage: number, group = groupFilter, options: { skipCache?: boolean } = {}) => {
      const trimmed = keyword.trim();
      if (!trimmed) return;

      // A new search starts folded: the unrelated hits stay behind the divider.
      setShowLowRelevance(false);

      // Cancel a previous stream so two searches never write into the same list.
      streamAbortRef.current?.();

      // Refresh / back navigation: replay the last result set instead of
      // clearing the grid and re-querying every site. The snapshot expires
      // after 30 minutes, and 刷新结果 explicitly bypasses it.
      if (!options.skipCache) {
        const snapshot = loadSearchSnapshot(trimmed, targetPage, group);
        if (snapshot) {
          restoreSnapshot(snapshot);
          const params = new URLSearchParams({ q: trimmed });
          if (targetPage > 1) params.set("page", String(targetPage));
          if (group) params.set("group", group);
          replaceUrl(`/sources?${params.toString()}`);
          return;
        }
      }

      // Group results by key so late-arriving sources can enrich an existing
      // card instead of replacing the whole list. Ordering is by how many
      // sources carry the work (most first), so a card climbs the grid as more
      // sites confirm it; ties fall back to title for a predictable layout.
      const byKey = new Map<string, SourceBookGroup>();
      const failures: SourceSearchFailure[] = [];
      const flush = () => {
        const next = Array.from(byKey.values()).sort((a, b) => {
          const bySources = b.sources.length - a.sources.length;
          if (bySources !== 0) return bySources;
          return a.title.localeCompare(b.title, "zh");
        });
        setGroups(next);
      };
      const inLibrary = new Set<string>();

      setGroups([]);
      setFailures([]);
      setHasSearched(true);
      setLoading(true);
      setResultsAt(null);
      setSubmittedQuery(trimmed);
      setPage(targetPage);

      const nextHistory = [
        trimmed,
        ...loadSearchHistory().filter((item) => item !== trimmed),
      ].slice(0, SEARCH_HISTORY_LIMIT);
      saveSearchHistory(nextHistory);
      setHistory(nextHistory);

      const params = new URLSearchParams({ q: trimmed });
      if (targetPage > 1) params.set("page", String(targetPage));
      if (group) params.set("group", group);
      replaceUrl(`/sources?${params.toString()}`);

      streamAbortRef.current = streamSearchSources(trimmed, targetPage, group, {
        onGroup: (groupUpdate) => {
          const existing = byKey.get(groupUpdate.key);
          if (existing) {
            // Merge source copies without duplicating the same source twice.
            const merged = new Map(existing.sources.map((hit) => [hit.instanceId, hit]));
            for (const hit of groupUpdate.sources) merged.set(hit.instanceId, hit);
            byKey.set(groupUpdate.key, {
              ...groupUpdate,
              sources: Array.from(merged.values()),
            });
          } else {
            byKey.set(groupUpdate.key, groupUpdate);
          }
          for (const hit of groupUpdate.sources) {
            if (hit.inLibrary) inLibrary.add(onlineComicId(hit.instanceId, hit.book.id));
          }
          setLibraryIds(new Set(inLibrary));
          flush();
        },
        onFailure: (failure) => {
          failures.push(failure);
          setFailures((prev) => [...prev, failure]);
        },
        onDone: () => {
          flush();
          setLoading(false);
          const at = Date.now();
          setResultsAt(at);
          // A cancelled stream (new search or navigation) must not overwrite
          // the newer snapshot with a partial list.
          saveSearchSnapshot({
            query: trimmed,
            page: targetPage,
            group,
            groups: Array.from(byKey.values()).sort((a, b) => {
              const bySources = b.sources.length - a.sources.length;
              if (bySources !== 0) return bySources;
              return a.title.localeCompare(b.title, "zh");
            }),
            failures: [...failures],
          });
        },
        onError: (error) => {
          toast.error(error.message || "搜索失败");
          setLoading(false);
        },
      });
    },
    [toast, replaceUrl, groupFilter, restoreSnapshot],
  );

  const handleSearch = useCallback(
    (event?: React.FormEvent) => {
      event?.preventDefault();
      // 明确点「搜索」是一次刷新意图，直接走网络（服务端结果快照仍会秒回）。
      void runSearch(query, 1, groupFilter, { skipCache: true });
    },
    [query, runSearch, groupFilter],
  );

  // Deep link: /sources?q=剑来&page=1 re-shows the aggregated search on load.
  // A fresh browser snapshot is replayed as-is, so refreshing the page or
  // coming back from a book detail keeps the grid instead of re-searching.
  const bootstrappedRef = useRef(false);
  useEffect(() => {
    if (bootstrappedRef.current) return;
    bootstrappedRef.current = true;
    const params = new URLSearchParams(window.location.search);
    const keyword = (params.get("q") || "").trim();
    if (!keyword) return;
    const group = (params.get("group") || "").trim();
    setQuery(keyword);
    if (group) setGroupFilter(group);
    const parsed = Number.parseInt(params.get("page") || "1", 10);
    void runSearch(keyword, Number.isFinite(parsed) && parsed > 0 ? parsed : 1, group);
  }, [runSearch]);

  const groupMembership = useCallback(
    (group: SourceBookGroup) => {
      const members = group.sources
        .map((hit) => onlineComicId(hit.instanceId, hit.book.id))
        .filter((id) => libraryIds.has(id));
      return { inLibrary: members.length > 0, members };
    },
    [libraryIds],
  );

  const handleToggleLibrary = useCallback(
    async (group: SourceBookGroup) => {
      const { inLibrary, members } = groupMembership(group);
      if (pendingKeys.has(group.key)) return;
      setPendingKeys((prev) => new Set(prev).add(group.key));
      try {
        if (inLibrary) {
          for (const virtualId of members) {
            await setOnlineLibrary(virtualId, { inLibrary: false });
          }
          setLibraryIds((prev) => {
            const next = new Set(prev);
            members.forEach((id) => next.delete(id));
            return next;
          });
          setShelfCount((count) => Math.max(0, count - members.length));
          toast.success("已从书库移除");
        } else {
          const hit = primaryHit(group);
          const virtualId = onlineComicId(hit.instanceId, hit.book.id);
          const response = await setOnlineLibrary(virtualId, {
            inLibrary: true,
            title: group.title,
            author: group.author,
            description: group.description || hit.book.description,
            coverUrl: coverOf(group)?.url || hit.book.coverUrl,
            type: group.type,
          });
          setLibraryIds((prev) => new Set(prev).add(virtualId));
          setShelfCount((count) => count + 1);
          if (response.cached === false) {
            toast.success("已加入书库（详情暂未抓取，稍后自动补全）");
          } else {
            toast.success(`已加入「${ONLINE_SHELF_NAME}」书库`);
          }
        }
      } catch (error) {
        toast.error(error instanceof Error ? error.message : "操作失败，请重试");
      } finally {
        setPendingKeys((prev) => {
          const next = new Set(prev);
          next.delete(group.key);
          return next;
        });
      }
    },
    [groupMembership, pendingKeys, toast],
  );

  const discoverable = useMemo(
    () =>
      instances.filter(
        (instance) =>
          (instance.capabilities || []).includes("explore") &&
          matchesGroupFilter(instance.group, groupFilter),
      ),
    [instances, groupFilter],
  );

  return (
    <>
      <PageHeader title="书源" description="一个关键词搜遍所有书源，同一部作品自动合并，可直接换源阅读" />
      <PageContent>
        <div className="mb-5 flex gap-1 rounded-xl border border-border bg-card/60 p-1">
          <Link
            href="/sources"
            aria-current="page"
            className="inline-flex flex-1 items-center justify-center gap-2 rounded-lg bg-accent px-4 py-2 text-sm text-accent-foreground"
          >
            <Globe2 className="h-4 w-4" /> 在线书源
          </Link>
          <Link
            href="/comic-download"
            className="inline-flex flex-1 items-center justify-center gap-2 rounded-lg px-4 py-2 text-sm text-muted transition hover:text-foreground"
          >
            <Download className="h-4 w-4" /> 漫画下载
          </Link>
        </div>
        <div className="mb-5 flex flex-wrap items-center gap-3 rounded-xl border border-border bg-card/60 px-4 py-3">
          <span className="text-sm text-muted">
            已启用 <span className="font-semibold text-foreground">{instances.length}</span> 个书源 · 书库中的在线书共{" "}
            <span className="font-semibold text-foreground">{shelfCount}</span> 本
          </span>
          <Link
            href={`/books?lib=${ONLINE_SHELF_ID}`}
            className="inline-flex items-center gap-1.5 rounded-lg border border-border px-3 py-1.5 text-xs text-foreground transition hover:border-accent hover:text-accent"
          >
            <BookOpen className="h-3.5 w-3.5" /> 打开「{ONLINE_SHELF_NAME}」书库
          </Link>
        </div>

        {catalogLoading ? (
          <div className="flex items-center justify-center gap-2 py-16 text-muted">
            <Loader2 className="h-5 w-5 animate-spin" /> 正在加载书源…
          </div>
        ) : instances.length === 0 ? (
          <div className="rounded-2xl border border-dashed border-border p-12 text-center">
            <Globe2 className="mx-auto mb-3 h-10 w-10 text-muted" />
            <p className="text-foreground">还没有可用的在线书源</p>
            <p className="mt-1 text-sm text-muted">请到 设置 → 在线书源 添加并启用一个书源实例</p>
            <Link
              href="/settings"
              className="mt-4 inline-flex rounded-xl bg-accent px-4 py-2 text-sm text-accent-foreground"
            >
              去设置
            </Link>
          </div>
        ) : (
          <>
            <div className="mb-5 flex gap-1 rounded-xl border border-border bg-card/60 p-1">
              {(
                [
                  { key: "search" as Tab, label: "搜索", icon: Search },
                  { key: "discover" as Tab, label: "发现", icon: Compass },
                ] as const
              ).map(({ key, label, icon: Icon }) => (
                <button
                  key={key}
                  type="button"
                  onClick={() => setTab(key)}
                  aria-pressed={tab === key}
                  className={`inline-flex flex-1 items-center justify-center gap-2 rounded-lg px-4 py-2 text-sm transition ${
                    tab === key ? "bg-accent text-accent-foreground" : "text-muted hover:text-foreground"
                  }`}
                >
                  <Icon className="h-4 w-4" /> {label}
                </button>
              ))}
            </div>

            {tab === "search" ? (
              <>
                <form onSubmit={handleSearch} className="mb-3 flex flex-wrap gap-3">
                  <div className="flex min-w-[220px] flex-1 items-center gap-2 rounded-xl border border-border bg-background px-3">
                    <Search className="h-4 w-4 shrink-0 text-muted" />
                    <input
                      value={query}
                      onChange={(event) => setQuery(event.target.value)}
                      placeholder="搜索书名、作者（默认搜索全部书源）"
                      className="h-10 w-full bg-transparent text-sm text-foreground outline-none"
                    />
                  </div>
                  <select
                    value={groupFilter}
                    onChange={(event) => {
                      const next = event.target.value;
                      setGroupFilter(next);
                      saveGroupPref("search", next);
                    }}
                    className="h-10 min-w-[7.5rem] rounded-xl border border-border bg-background px-3 text-sm text-foreground outline-none"
                    aria-label="按分组搜索"
                  >
                    <option value="">全部分组（{groupTotal}）</option>
                    <option value={UNGROUPED_FILTER}>未分组（{ungroupedCount}）</option>
                    {sourceGroups.map((group) => (
                      <option key={group.name} value={group.name}>
                        {group.name}（{group.count}
                        {group.disabled ? ` / ${group.count + group.disabled}` : ""}）
                      </option>
                    ))}
                    {/* 分组是挂在书源上的，一个组都没有时下拉里只剩两项，
                        与其把控件藏起来，不如留个入口让人去设置页建组。 */}
                    {sourceGroups.length === 0 && (
                      <option value="" disabled>
                        还没有分组，去设置里建
                      </option>
                    )}
                  </select>
                  {sourceGroups.length === 0 && (
                    <Link
                      href="/settings"
                      className="whitespace-nowrap text-xs text-accent underline-offset-2 hover:underline"
                    >
                      管理分组
                    </Link>
                  )}
                  <button
                    type="submit"
                    disabled={loading || !query.trim()}
                    className="inline-flex items-center gap-2 rounded-xl bg-accent px-4 py-2 text-sm text-accent-foreground disabled:opacity-50"
                  >
                    {loading ? <Loader2 className="h-4 w-4 animate-spin" /> : <Search className="h-4 w-4" />}
                    {loading ? "搜索中…" : "搜索书源"}
                  </button>
                </form>

                {history.length > 0 && (
                  <div className="mb-5 flex flex-wrap items-center gap-2">
                    <span className="text-xs text-muted">搜索记录</span>
                    {history.map((keyword) => (
                      <span
                        key={keyword}
                        className="inline-flex items-center overflow-hidden rounded-full border border-border text-xs"
                      >
                        <button
                          type="button"
                          onClick={() => {
                            setQuery(keyword);
                            runSearch(keyword, 1);
                          }}
                          className="px-2.5 py-1 text-muted transition hover:text-accent"
                        >
                          {keyword}
                        </button>
                        <button
                          type="button"
                          aria-label={`删除记录 ${keyword}`}
                          onClick={() => {
                            const next = history.filter((item) => item !== keyword);
                            saveSearchHistory(next);
                            setHistory(next);
                          }}
                          className="border-l border-border px-1.5 py-1 text-muted transition hover:text-rose-500"
                        >
                          ×
                        </button>
                      </span>
                    ))}
                    <button
                      type="button"
                      onClick={() => {
                        saveSearchHistory([]);
                        setHistory([]);
                      }}
                      className="text-xs text-muted underline-offset-2 hover:text-rose-500 hover:underline"
                    >
                      清空
                    </button>
                  </div>
                )}

                {loading && (
                  <p className="mb-4 rounded-xl border border-border bg-card/60 px-4 py-3 text-xs text-muted">
                    正在并行请求 {instances.length} 个书源，结果会边返回边显示…
                  </p>
                )}

                {failures.length > 0 && !loading && (
                  <details className="mb-4 rounded-xl border border-amber-500/30 bg-amber-500/10 px-4 py-3 text-xs text-amber-700 dark:text-amber-300">
                    <summary className="cursor-pointer">
                      {failures.length} 个书源没有返回结果（点击查看）
                    </summary>
                    <ul className="mt-2 space-y-1">
                      {failures.map((failure) => (
                        <li key={failure.instanceId || failure.instanceName}>
                          <span className="font-medium">{failure.instanceName}</span>：{failure.message}
                        </li>
                      ))}
                    </ul>
                  </details>
                )}

                {!hasSearched && !loading && (
                  <p className="py-12 text-center text-sm text-muted">
                    输入关键词，立即在所有书源中查找同一部作品
                  </p>
                )}

                {hasSearched && groups.length === 0 && !loading && (
                  <p className="py-12 text-center text-sm text-muted">没有找到「{submittedQuery}」相关的作品</p>
                )}

                {groups.length > 0 && (
                  <>
                    <div className="mb-3 flex flex-wrap items-center gap-x-2 gap-y-1 text-xs text-muted">
                      <span>
                        「{submittedQuery}」共 {groups.length} 部作品，合并自{" "}
                        {groups.reduce((sum, group) => sum + group.sources.length, 0)} 条搜索结果
                      </span>
                      <span className="text-muted/70">按相关度排序，默认使用最快的书源</span>
                      {resultsAt && (
                        <span className="text-muted/60">· 结果缓存于 {new Date(resultsAt).toLocaleTimeString()}</span>
                      )}
                      <button
                        type="button"
                        onClick={() => void runSearch(submittedQuery, page, groupFilter, { skipCache: true })}
                        disabled={loading}
                        className="ml-auto inline-flex items-center gap-1 rounded-lg border border-border px-2.5 py-1 text-[11px] text-muted transition hover:border-accent hover:text-accent disabled:opacity-40"
                      >
                        {loading ? <Loader2 className="h-3 w-3 animate-spin" /> : <RefreshCw className="h-3 w-3" />}
                        刷新结果
                      </button>
                    </div>
                    <div className="grid grid-cols-2 gap-4 sm:grid-cols-3 lg:grid-cols-4 xl:grid-cols-5">
                      {(showLowRelevance ? groups : groups.filter((group) => group.relevance !== "low")).map(
                        (group, index, list) => {
                        const primary = primaryHit(group);
                        const virtualId = onlineComicId(primary.instanceId, primary.book.id);
                        const cover = coverOf(group);
                        const { inLibrary } = groupMembership(group);
                        const pending = pendingKeys.has(group.key);
                        const coverSrc = cover
                          ? apiPath(
                              `/api/sources/instances/${encodeURIComponent(cover.instanceId)}/image?url=${encodeURIComponent(cover.url)}`,
                            )
                          : "";
                        const firstLow = group.relevance === "low" && list[index - 1]?.relevance !== "low";
                        return (
                          <Fragment key={group.key}>
                            {firstLow && (
                              <div className="col-span-full -mb-1 mt-2 flex items-center gap-2 border-t border-dashed border-border pt-4">
                                <span className="text-[11px] text-muted">
                                  以下 {lowRelevanceCount} 部作品的标题里没有「{submittedQuery}」，是站点模糊匹配带回来的
                                </span>
                              </div>
                            )}
                            <div className="group flex flex-col overflow-hidden rounded-xl border border-border bg-card transition hover:border-accent">
                            <Link href={`/online/${virtualId}`} className="block">
                              <div className="relative aspect-[3/4] overflow-hidden bg-muted/30">
                                {coverSrc ? (
                                  // eslint-disable-next-line @next/next/no-img-element
                                  <img src={coverSrc} alt={group.title} loading="lazy" className="h-full w-full object-cover" />
                                ) : (
                                  <div className="flex h-full items-center justify-center">
                                    <BookOpen className="h-10 w-10 text-muted" />
                                  </div>
                                )}
                                <span className="absolute left-2 top-2 rounded-md bg-black/60 px-1.5 py-0.5 text-[10px] text-white">
                                  {group.type === "novel" ? "小说" : "漫画"}
                                </span>
                                <span className="absolute right-2 top-2 inline-flex items-center gap-1 rounded-md bg-accent/90 px-1.5 py-0.5 text-[10px] text-accent-foreground">
                                  <Layers className="h-3 w-3" />
                                  {group.sources.length} 源
                                </span>
                              </div>
                              <div className="px-2.5 pt-2">
                                <p className="line-clamp-2 text-sm text-foreground group-hover:text-accent">{group.title}</p>
                                {group.author && <p className="mt-1 truncate text-xs text-muted">{group.author}</p>}
                                <p className="mt-0.5 truncate text-[11px] text-muted/70" title={`默认使用最快的书源：${primary.instanceName}`}>
                                  {primary.instanceName}
                                  {primary.latencyMs && primary.latencyMs > 0 ? ` · ${primary.latencyMs} ms` : " · 未测速"}
                                </p>
                                {(group.description || primary.book.description) && (
                                  <p className="mt-1 line-clamp-2 text-[11px] leading-4 text-muted/70">
                                    {group.description || primary.book.description}
                                  </p>
                                )}
                              </div>
                            </Link>
                            <div className="mt-auto flex gap-1.5 px-2.5 pb-2.5 pt-2">
                              <button
                                type="button"
                                disabled={pending}
                                onClick={() => void handleToggleLibrary(group)}
                                aria-pressed={inLibrary}
                                className={`inline-flex flex-1 items-center justify-center gap-1 rounded-lg border px-2 py-1.5 text-xs transition disabled:opacity-60 ${
                                  inLibrary
                                    ? "border-accent/40 bg-accent/10 text-accent hover:bg-accent/15"
                                    : "border-border text-muted hover:border-accent hover:text-accent"
                                }`}
                              >
                                {pending ? (
                                  <Loader2 className="h-3.5 w-3.5 animate-spin" />
                                ) : inLibrary ? (
                                  <Check className="h-3.5 w-3.5" />
                                ) : (
                                  <Plus className="h-3.5 w-3.5" />
                                )}
                                {inLibrary ? "已在书库" : "加入书库"}
                              </button>
                              <Link
                                href={`/online/${virtualId}`}
                                className="inline-flex items-center justify-center rounded-lg border border-border px-2 py-1.5 text-xs text-muted transition hover:border-accent hover:text-accent"
                              >
                                详情
                              </Link>
                            </div>
                            </div>
                          </Fragment>
                        );
                        },
                      )}
                    </div>

                    {lowRelevanceCount > 0 && !showLowRelevance && (
                      <div className="mt-4 flex justify-center">
                        <button
                          type="button"
                          onClick={() => setShowLowRelevance(true)}
                          className="inline-flex items-center gap-1.5 rounded-lg border border-dashed border-border px-3 py-1.5 text-[11px] text-muted transition hover:border-accent hover:text-accent"
                        >
                          <ChevronDown className="h-3.5 w-3.5" />
                          还有 {lowRelevanceCount} 个标题不含关键词的结果（可能不相关）
                        </button>
                      </div>
                    )}

                    <div className="mt-6 flex items-center justify-center gap-2">
                      <button
                        type="button"
                        disabled={page <= 1 || loading}
                        onClick={() => void runSearch(submittedQuery, page - 1)}
                        className="inline-flex items-center gap-1 rounded-lg border border-border px-3 py-1.5 text-xs text-muted disabled:opacity-40"
                      >
                        <ChevronLeft className="h-3.5 w-3.5" /> 上一页
                      </button>
                      <span className="text-xs text-muted">第 {page} 页</span>
                      <button
                        type="button"
                        disabled={loading}
                        onClick={() => void runSearch(submittedQuery, page + 1)}
                        className="inline-flex items-center gap-1 rounded-lg border border-border px-3 py-1.5 text-xs text-muted disabled:opacity-40"
                      >
                        下一页 <ChevronRight className="h-3.5 w-3.5" />
                      </button>
                    </div>
                  </>
                )}
              </>
            ) : (
              <>
                {discoverable.length === 0 ? (
                  <div className="rounded-2xl border border-dashed border-border p-12 text-center">
                    <Compass className="mx-auto mb-3 h-10 w-10 text-muted" />
                    <p className="text-foreground">当前书源都没有配置「发现」规则</p>
                    <p className="mt-1 text-sm text-muted">
                      书源 JSON 中的 exploreUrl 决定发现页内容；可以用搜索功能查找作品。
                    </p>
                  </div>
                ) : (
                  <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-3">
                    {discoverable.map((instance) => (
                      <Link
                        key={instance.id}
                        href={`/sources/discover/${instance.id}`}
                        className="group flex flex-col gap-3 rounded-xl border border-border bg-card p-4 transition hover:border-accent"
                      >
                        <div className="flex items-start gap-3">
                          <span className="flex h-10 w-10 shrink-0 items-center justify-center rounded-lg bg-background text-accent">
                            <Globe2 className="h-5 w-5" />
                          </span>
                          <div className="min-w-0 flex-1">
                            <p className="truncate text-sm font-medium text-foreground group-hover:text-accent">
                              {instance.name}
                            </p>
                            <p className="mt-0.5 truncate text-xs text-muted">{hostOf(instance.baseUrl)}</p>
                          </div>
                          {instance.adult && (
                            <span className="inline-flex shrink-0 items-center gap-1 rounded bg-rose-500/10 px-1.5 py-0.5 text-[10px] text-rose-600 dark:text-rose-300">
                              <ShieldAlert className="h-3 w-3" /> 成人
                            </span>
                          )}
                        </div>
                        <div className="flex flex-wrap gap-1.5">
                          {(instance.capabilities || []).slice(0, 4).map((capability) => (
                            <span
                              key={capability}
                              className="rounded border border-border/60 px-1.5 py-0.5 text-[11px] text-muted"
                            >
                              {capability === "explore"
                                ? "发现"
                                : capability === "search"
                                  ? "搜索"
                                  : capability === "manifest"
                                    ? "目录"
                                    : capability === "content"
                                      ? "正文"
                                      : capability}
                            </span>
                          ))}
                        </div>
                        <span className="mt-auto inline-flex items-center gap-1 text-xs text-accent">
                          进入发现页 <ChevronRight className="h-3.5 w-3.5" />
                        </span>
                      </Link>
                    ))}
                  </div>
                )}
              </>
            )}
          </>
        )}
      </PageContent>
    </>
  );
}
