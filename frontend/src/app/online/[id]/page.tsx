"use client";

import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import Link from "next/link";
import { useParams, useRouter } from "next/navigation";
import {
  ArrowLeft,
  BookOpen,
  Check,
  CloudOff,
  Download,
  HardDrive,
  Layers,
  Loader2,
  Play,
  Plus,
  RefreshCw,
} from "lucide-react";
import { PageContent, PageHeader } from "@/components/PageHeader";
import SourceAlternativesList from "@/components/SourceAlternativesList";
import OnlineImportDialog from "@/components/OnlineImportDialog";
import { useToast } from "@/components/Toast";
import { apiPath } from "@/lib/base-path";
import { onlineComicId } from "@/lib/online-id";
import {
  clearAlternativesCache,
  loadAlternativesCache,
  needsChapterInfo,
  saveAlternativesCache,
  shouldEnrichChapters,
} from "@/lib/source-alternatives-cache";
import {
  cancelChapterCache,
  fetchAlternativeChapters,
  fetchChapterCacheStatus,
  fetchOnlineAlternatives,
  fetchOnlineBook,
  setOnlineLibrary,
  startChapterCache,
  type ChapterCacheStatus,
  type OnlineBookDetail,
  type SourceHit,
} from "@/api/sources";

export default function OnlineBookDetailPage() {
  const params = useParams();
  const router = useRouter();
  const toast = useToast();
  const bookId = String(params.id || "");

  const [detail, setDetail] = useState<OnlineBookDetail | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState("");
  const [pending, setPending] = useState(false);
  const [coverFailed, setCoverFailed] = useState(false);
  const [alternatives, setAlternatives] = useState<SourceHit[]>([]);
  const [sourcesLoading, setSourcesLoading] = useState(false);
  const [sourcesSearched, setSourcesSearched] = useState(false);
  const [sourcesAt, setSourcesAt] = useState<number | null>(null);
  const [sourcesOrigin, setSourcesOrigin] = useState("");
  const [chaptersLoading, setChaptersLoading] = useState(false);
  const alternativesRef = useRef<SourceHit[]>([]);
  const [cacheStatus, setCacheStatus] = useState<ChapterCacheStatus | null>(null);
  const [cacheBusy, setCacheBusy] = useState(false);
  const [importOpen, setImportOpen] = useState(false);

  useEffect(() => {
    alternativesRef.current = alternatives;
  }, [alternatives]);

  const load = useCallback(async (refresh = false) => {
    if (!bookId) return;
    setLoading(true);
    setError("");
    try {
      const response = await fetchOnlineBook(bookId, refresh);
      setDetail(response);
      setCoverFailed(false);
      setSourcesSearched(false);
      setAlternatives([]);
    } catch (loadError) {
      setError(loadError instanceof Error ? loadError.message : "加载失败");
    } finally {
      setLoading(false);
    }
  }, [bookId]);

  /** 只为候选补「最新章节」，列表本身已经先渲染出来了。 */
  const enrichChapters = useCallback(async () => {
    if (!bookId) return;
    setChaptersLoading(true);
    try {
      const items = await fetchAlternativeChapters(bookId);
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
        bookId,
        title: detail?.book?.title,
        author: detail?.book?.author,
        hits: next,
        origin: sourcesOrigin,
        instanceName: detail?.instanceName,
        chaptersAt: Date.now(),
      });
    } catch {
      // 最新章节只是补充信息，拿不到就保持「—」，不影响换源。
    } finally {
      setChaptersLoading(false);
    }
  }, [bookId, detail?.book?.title, detail?.book?.author, sourcesOrigin]);

  const findSources = useCallback(
    async (force = false) => {
      if (!bookId || sourcesLoading) return;
      const title = detail?.book?.title || "";
      const author = detail?.book?.author || "";

      // 先用浏览器缓存秒开：同一个作品在详情页/阅读页/其它书源之间共用。
      if (!force) {
        const cached = loadAlternativesCache({ bookId, title, author });
        if (cached) {
          setAlternatives(cached.hits);
          setSourcesAt(cached.at);
          setSourcesOrigin(cached.origin || "");
          setSourcesSearched(true);
          if (shouldEnrichChapters(cached)) void enrichChapters();
          return;
        }
      } else {
        clearAlternativesCache({ bookId, title, author });
      }

      setSourcesLoading(true);
      try {
        const response = await fetchOnlineAlternatives(bookId, 8, force);
        const hits = response.alternatives || [];
        setAlternatives(hits);
        const at = response.cachedAt ? Date.parse(response.cachedAt) || Date.now() : Date.now();
        setSourcesAt(at);
        setSourcesOrigin(response.origin || "");
        setSourcesSearched(true);
        saveAlternativesCache({
          bookId,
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
    [bookId, sourcesLoading, detail?.book?.title, detail?.book?.author, enrichChapters, toast],
  );

  // 回到详情页时若有缓存，直接显示上次的换源结果，不再等一次网络往返。
  useEffect(() => {
    if (!detail?.book?.title) return;
    const cached = loadAlternativesCache({
      bookId,
      title: detail.book.title,
      author: detail.book.author,
    });
    if (!cached) return;
    setAlternatives(cached.hits);
    setSourcesAt(cached.at);
    setSourcesOrigin(cached.origin || "");
    setSourcesSearched(true);
    if (shouldEnrichChapters(cached)) void enrichChapters();
  }, [detail, bookId, enrichChapters]);

  useEffect(() => {
    void load();
  }, [load]);

  // Cache progress is polled only while a background job is running.
  useEffect(() => {
    if (!bookId) return;
    let cancelled = false;
    const refresh = () => {
      fetchChapterCacheStatus(bookId)
        .then((status) => {
          if (!cancelled) setCacheStatus(status);
        })
        .catch(() => undefined);
    };
    refresh();
    const timer = window.setInterval(refresh, 2000);
    return () => {
      cancelled = true;
      window.clearInterval(timer);
    };
  }, [bookId]);

  const handleCacheAll = useCallback(async () => {
    if (!bookId || cacheBusy) return;
    if ((detail?.book?.type || detail?.meta?.type) === "comic") {
      const confirmed = window.confirm(
        "漫画全本缓存会下载大量图片，可能占用较多磁盘空间且耗时较长。确定继续吗？",
      );
      if (!confirmed) return;
    }
    setCacheBusy(true);
    try {
      await startChapterCache(bookId, "all");
      const status = await fetchChapterCacheStatus(bookId);
      setCacheStatus(status);
      toast.success("已开始后台缓存，可继续浏览其它页面");
    } catch (cacheError) {
      toast.error(cacheError instanceof Error ? cacheError.message : "启动缓存失败");
    } finally {
      setCacheBusy(false);
    }
  }, [bookId, cacheBusy, toast, detail]);

  const handleCancelCache = useCallback(async () => {
    if (!bookId || cacheBusy) return;
    setCacheBusy(true);
    try {
      await cancelChapterCache(bookId);
      const status = await fetchChapterCacheStatus(bookId);
      setCacheStatus(status);
      toast.success("已取消缓存任务");
    } catch (cacheError) {
      toast.error(cacheError instanceof Error ? cacheError.message : "取消失败");
    } finally {
      setCacheBusy(false);
    }
  }, [bookId, cacheBusy, toast]);

  const book = detail?.book;
  const meta = detail?.meta;
  const type: "comic" | "novel" = (book?.type || meta?.type) === "comic" ? "comic" : "novel";
  const description = book?.description || meta?.description || "";
  const chapterCount = meta?.chapterCount || 0;
  const readerHref = type === "comic" ? `/reader/${bookId}` : `/novel/${bookId}`;
  const coverSrc = useMemo(() => {
    if (!detail) return "";
    if (meta?.coverCached) return apiPath(`/api/comics/${encodeURIComponent(bookId)}/thumbnail`);
    if (book?.coverUrl) {
      return apiPath(
        `/api/sources/instances/${encodeURIComponent(detail.instanceId)}/image?url=${encodeURIComponent(book.coverUrl)}`,
      );
    }
    return apiPath(`/api/comics/${encodeURIComponent(bookId)}/thumbnail`);
  }, [detail, meta, book, bookId]);

  const handleToggleLibrary = useCallback(async () => {
    if (!detail || pending) return;
    setPending(true);
    try {
      const response = await setOnlineLibrary(detail.id, {
        inLibrary: !detail.inLibrary,
        title: book?.title,
        author: book?.author,
        description,
        coverUrl: book?.coverUrl,
        type,
      });
      setDetail((current) => (current ? { ...current, inLibrary: response.inLibrary } : current));
      if (response.inLibrary) {
        toast.success(response.cached === false ? "已加入书库（详情暂未抓取）" : "已加入「在线书库」");
        if (response.cached) void load();
      } else {
        toast.success("已从书库移除");
      }
    } catch (toggleError) {
      toast.error(toggleError instanceof Error ? toggleError.message : "操作失败，请重试");
    } finally {
      setPending(false);
    }
  }, [detail, pending, book, description, type, toast, load]);

  return (
    <>
      <PageHeader
        title={book?.title || "在线书籍"}
        description={detail ? `来源：${detail.instanceName}` : "在线书源详情"}
      />
      <PageContent>
        <div className="mb-4 flex flex-wrap items-center gap-2">
          <button
            type="button"
            onClick={() => {
              // 用浏览器历史返回，才能带着 /sources?q=... 回到上一次的搜索结果；
              // 直接跳 /sources 会把刚搜过的列表丢掉。
              if ((window.history.state?.idx ?? 0) > 0) router.back();
              else router.push("/sources");
            }}
            className="inline-flex items-center gap-1.5 rounded-lg border border-border px-3 py-1.5 text-xs text-muted transition hover:border-accent hover:text-accent"
          >
            <ArrowLeft className="h-3.5 w-3.5" /> 返回在线书源
          </button>
          <button
            type="button"
            onClick={() => void load(true)}
            disabled={loading}
            className="inline-flex items-center gap-1.5 rounded-lg border border-border px-3 py-1.5 text-xs text-muted transition hover:border-accent hover:text-accent disabled:opacity-40"
          >
            {loading ? <Loader2 className="h-3.5 w-3.5 animate-spin" /> : <RefreshCw className="h-3.5 w-3.5" />}
            刷新
          </button>
        </div>

        {loading && !detail ? (
          <div className="flex items-center justify-center gap-2 py-20 text-muted">
            <Loader2 className="h-5 w-5 animate-spin" /> 正在读取书籍信息…
          </div>
        ) : error && !detail ? (
          <div className="rounded-2xl border border-rose-500/30 bg-rose-500/10 p-8 text-center">
            <p className="text-sm text-rose-600 dark:text-rose-300">{error}</p>
            <button
              type="button"
              onClick={() => void load()}
              className="mt-4 rounded-xl bg-accent px-4 py-2 text-sm text-accent-foreground"
            >
              重试
            </button>
          </div>
        ) : detail ? (
          <div className="space-y-5">
            {detail.stale && (
              <div className="flex items-start gap-2 rounded-xl border border-amber-500/30 bg-amber-500/10 px-4 py-3 text-xs leading-5 text-amber-700 dark:text-amber-300">
                <CloudOff className="mt-0.5 h-4 w-4 shrink-0" />
                <span>
                  书源暂时无法连接，当前显示的是本地缓存的信息。
                  {detail.warning ? `（${detail.warning}）` : ""}
                </span>
              </div>
            )}

            <section className="flex flex-col gap-5 rounded-2xl border border-border bg-card p-5 sm:flex-row">
              <div className="mx-auto w-40 shrink-0 sm:mx-0">
                <div className="relative aspect-[3/4] overflow-hidden rounded-xl bg-muted/30">
                  {coverSrc && !coverFailed ? (
                    // eslint-disable-next-line @next/next/no-img-element
                    <img
                      src={coverSrc}
                      alt={book?.title || ""}
                      className="h-full w-full object-cover"
                      onError={() => setCoverFailed(true)}
                    />
                  ) : (
                    <div className="flex h-full items-center justify-center">
                      <BookOpen className="h-10 w-10 text-muted" />
                    </div>
                  )}
                </div>
              </div>

              <div className="min-w-0 flex-1">
                <h2 className="text-xl font-semibold text-foreground">{book?.title || "未命名"}</h2>
                <p className="mt-1 text-sm text-muted">
                  {book?.author || "未知作者"} · {type === "comic" ? "漫画" : "小说"}
                </p>

                <div className="mt-3 flex flex-wrap items-center gap-2 text-xs">
                  <span className="rounded-md bg-accent/10 px-2 py-1 text-accent">来源：{detail.instanceName}</span>
                  {chapterCount > 0 && (
                    <span className="rounded-md bg-muted/10 px-2 py-1 text-muted">{chapterCount} 章/页</span>
                  )}
                  {meta?.status && <span className="rounded-md bg-muted/10 px-2 py-1 text-muted">{meta.status}</span>}
                  {meta?.wordCount && (
                    <span className="rounded-md bg-muted/10 px-2 py-1 text-muted">{meta.wordCount}</span>
                  )}
                  {meta?.coverCached && (
                    <span className="rounded-md bg-muted/10 px-2 py-1 text-muted">封面已缓存</span>
                  )}
                </div>

                <div className="mt-5 flex flex-wrap gap-2">
                  <Link
                    href={readerHref}
                    className="inline-flex items-center gap-2 rounded-xl bg-accent px-4 py-2 text-sm font-medium text-accent-foreground"
                  >
                    <Play className="h-4 w-4" /> 开始阅读
                  </Link>
                  <button
                    type="button"
                    disabled={pending}
                    onClick={() => void handleToggleLibrary()}
                    aria-pressed={detail.inLibrary}
                    className={`inline-flex items-center gap-2 rounded-xl border px-4 py-2 text-sm transition disabled:opacity-60 ${
                      detail.inLibrary
                        ? "border-accent/40 bg-accent/10 text-accent"
                        : "border-border text-muted hover:border-accent hover:text-accent"
                    }`}
                  >
                    {pending ? (
                      <Loader2 className="h-4 w-4 animate-spin" />
                    ) : detail.inLibrary ? (
                      <Check className="h-4 w-4" />
                    ) : (
                      <Plus className="h-4 w-4" />
                    )}
                    {detail.inLibrary ? "已在书库" : "加入书库"}
                  </button>
                </div>
              </div>
            </section>

            <section className="rounded-2xl border border-border bg-card p-5">
              <h3 className="text-sm font-semibold text-foreground">简介</h3>
              {description ? (
                <p className="mt-3 whitespace-pre-wrap text-sm leading-6 text-muted">{description}</p>
              ) : (
                <p className="mt-3 text-sm text-muted">
                  该书源没有提供简介。
                  {detail.inLibrary ? "加入书库后会在下次打开时自动补全。" : "加入书库后会缓存简介，方便离线查看。"}
                </p>
              )}
              {meta?.latestChapter && (
                <p className="mt-3 text-xs text-muted">最新：{meta.latestChapter}</p>
              )}
              {meta?.cachedAt && (
                <p className="mt-1 text-xs text-muted/70">信息缓存于 {new Date(meta.cachedAt).toLocaleString()}</p>
              )}
            </section>

            <section className="rounded-2xl border border-border bg-card p-5">
              <div className="flex flex-wrap items-center gap-2">
                <HardDrive className="h-4 w-4 text-accent" />
                <h3 className="text-sm font-semibold text-foreground">离线缓存</h3>
                <span className="text-xs text-muted">
                  已缓存 {cacheStatus?.cachedCount ?? 0}{chapterCount > 0 ? ` / ${chapterCount}` : ""} 章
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
                  disabled={cacheBusy || chapterCount <= 0}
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
                {type === "novel" && (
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
              {type === "comic" && (
                <p className="mt-3 text-xs leading-5 text-muted">
                  漫画章节包含大量图片，全本缓存可能耗时较久并占用较多磁盘空间。
                </p>
              )}
              <p className="mt-2 text-xs leading-5 text-muted/70">
                加入书库后自动缓存前 20 章；阅读时会在后台继续缓存当前及后续 20 章。章节目录中的「已缓存」标识表示可直接离线阅读。
              </p>
            </section>

            <section className="rounded-2xl border border-border bg-card p-5">
              <div className="flex flex-wrap items-center gap-2">
                <Layers className="h-4 w-4 text-accent" />
                <h3 className="text-sm font-semibold text-foreground">切换书源</h3>
                {sourcesSearched && alternatives.length > 0 && (
                  <span className="text-xs text-muted">另外 {alternatives.length} 个书源有这部作品</span>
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

              {sourcesLoading && (
                <p className="mt-3 text-xs text-muted">正在整理其它书源，结果会直接复用刚才的聚合搜索…</p>
              )}
              {!sourcesSearched && !sourcesLoading && (
                <p className="mt-3 text-xs leading-5 text-muted">
                  优先复用聚合搜索的结果，不会为同一部作品再精准搜一遍；搜索结果过期时才回退到换源查询。
                </p>
              )}
              {sourcesSearched && !sourcesLoading && alternatives.length === 0 && (
                <p className="mt-3 text-xs leading-5 text-muted">没有找到其它书源的同名同作者版本。</p>
              )}
              {sourcesSearched && alternatives.length > 0 && (
                <div className="mt-3">
                  <SourceAlternativesList
                    hits={alternatives}
                    currentInstanceId={detail.instanceId}
                    chaptersLoading={chaptersLoading}
                    onRead={(hit) => {
                      const virtualId = onlineComicId(hit.instanceId, hit.book.id);
                      router.push((hit.book.type || "novel") === "comic" ? `/reader/${virtualId}` : `/novel/${virtualId}`);
                    }}
                    onDetail={(hit) => router.push(`/online/${onlineComicId(hit.instanceId, hit.book.id)}`)}
                  />
                </div>
              )}
              {sourcesAt && sourcesSearched && (
                <p className="mt-2 text-[11px] leading-5 text-muted/70">
                  {new Date(sourcesAt).toLocaleString()} 的结果
                  {sourcesOrigin === "search" ? "（复用聚合搜索）" : "（换源查询）"}
                  ，30 分钟内打开都直接读取；点「重新查找」刷新。
                </p>
              )}
            </section>
          </div>
        ) : null}
      </PageContent>
      <OnlineImportDialog
        open={importOpen}
        virtualId={bookId}
        bookTitle={book?.title}
        onClose={() => setImportOpen(false)}
      />
    </>
  );
}
