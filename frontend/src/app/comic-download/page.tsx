"use client";

import { useCallback, useEffect, useMemo, useRef, useState, type FormEvent } from "react";
import Link from "next/link";
import {
  AlertTriangle,
  Ban,
  CheckCircle2,
  Download,
  Globe2,
  FolderOpen,
  Image as ImageIcon,
  Layers,
  Loader2,
  RefreshCw,
  Search,
  Trash2,
  X,
} from "lucide-react";

import { PageContent, PageHeader } from "@/components/PageHeader";
import { useToast } from "@/components/Toast";
import { apiPath } from "@/lib/base-path";
import { fetchLibraries, type Library } from "@/api/libraries";
import {
  cancelComicDownload,
  deleteComicDownload,
  downloadComic,
  fetchComicDownloadJobs,
  retryComicDownload,
  searchComicSources,
  type ComicDownloadJob,
  type ComicSourceItem,
} from "@/api/comicSources";

const SOURCE_LABEL: Record<string, string> = { bika: "哔咔", jm: "禁漫" };

const SOURCE_OPTIONS: { value: "all" | "bika" | "jm"; label: string }[] = [
  { value: "all", label: "全部源" },
  { value: "bika", label: "哔咔" },
  { value: "jm", label: "禁漫" },
];

const JOB_STATUS_META: Record<
  ComicDownloadJob["status"],
  { label: string; className: string }
> = {
  queued: { label: "排队中", className: "bg-muted/15 text-muted" },
  running: { label: "下载中", className: "bg-accent/15 text-accent" },
  done: { label: "已完成", className: "bg-emerald-500/15 text-emerald-600 dark:text-emerald-400" },
  skipped: { label: "已存在·跳过", className: "bg-amber-500/15 text-amber-600 dark:text-amber-400" },
  failed: { label: "失败", className: "bg-red-500/15 text-red-600 dark:text-red-400" },
  cancelled: { label: "已取消", className: "bg-muted/15 text-muted" },
};

const ACTIVE_STATUSES = new Set<ComicDownloadJob["status"]>(["queued", "running"]);

function isActiveJob(job: ComicDownloadJob): boolean {
  return ACTIVE_STATUSES.has(job.status);
}

/** 与服务端默认命名保持一致的预览（仅用于界面提示，最终以服务端清理为准）。 */
function namingPreview(item: ComicSourceItem, library?: Library): string {
  const clean = (raw?: string) =>
    (raw || "")
      .trim()
      .replace(/[\\/:*?"<>|]/g, "_")
      .replace(/\s+/g, " ")
      .slice(0, 80);
  const author = clean(item.author) || "未知作者";
  const title = clean(item.title) || "未命名作品";
  const base = `[${author}] ${title}`;
  const multi = (item.episodeCount ?? 1) > 1;
  const suffix = multi ? `${base}/第01话.cbz … 第NN话.cbz` : `${base}.cbz`;
  return library ? `目标路径预览：${library.name}/${suffix}` : suffix;
}

export default function ComicDownloadPage() {
  const toast = useToast();
  const [source, setSource] = useState<"all" | "bika" | "jm">("all");
  const [query, setQuery] = useState("");
  const [loading, setLoading] = useState(false);
  const [loadingMore, setLoadingMore] = useState(false);
  const [results, setResults] = useState<ComicSourceItem[]>([]);
  const [sourceErrors, setSourceErrors] = useState<Record<string, string>>({});
  const [searchedQuery, setSearchedQuery] = useState("");
  const [page, setPage] = useState(1);

  const [libraries, setLibraries] = useState<Library[]>([]);
  const [librariesLoading, setLibrariesLoading] = useState(true);
  const [selectedItem, setSelectedItem] = useState<ComicSourceItem | null>(null);
  const [selectedLibraryId, setSelectedLibraryId] = useState("");
  const [submitting, setSubmitting] = useState(false);

  const [jobs, setJobs] = useState<ComicDownloadJob[]>([]);
  const [jobsLoading, setJobsLoading] = useState(true);
  const [cancellingId, setCancellingId] = useState("");
  const [retryingId, setRetryingId] = useState("");
  const [deletingId, setDeletingId] = useState("");

  const searchAbortRef = useRef<AbortController | null>(null);
  const activeJobIds = useMemo(
    () => new Set(jobs.filter(isActiveJob).map((job) => job.id)),
    [jobs],
  );

  const comicLibraries = useMemo(
    () =>
      libraries.filter(
        (lib) =>
          lib.type === "comic" &&
          lib.layout !== "calibre" &&
          !lib.locked &&
          lib.enabled !== false &&
          lib.canManage !== false,
      ),
    [libraries],
  );

  const loadLibraries = useCallback(async () => {
    setLibrariesLoading(true);
    try {
      const list = await fetchLibraries();
      setLibraries(Array.isArray(list) ? list : []);
    } catch (err) {
      toast.error((err as { message?: string })?.message || "加载书库列表失败");
    } finally {
      setLibrariesLoading(false);
    }
  }, [toast]);

  const loadJobs = useCallback(async (silent = false) => {
    if (!silent) setJobsLoading(true);
    try {
      const data = await fetchComicDownloadJobs(50);
      setJobs(data.jobs || []);
    } catch (err) {
      if (!silent) toast.error((err as { message?: string })?.message || "加载下载任务失败");
    } finally {
      if (!silent) setJobsLoading(false);
    }
  }, [toast]);

  useEffect(() => {
    void loadLibraries();
    void loadJobs();
    return () => {
      searchAbortRef.current?.abort();
    };
  }, [loadLibraries, loadJobs]);

  // 有进行中的任务时才轮询，全部结束后自动停下。
  useEffect(() => {
    if (activeJobIds.size === 0) return;
    const timer = window.setTimeout(() => {
      void loadJobs(true);
    }, 1500);
    return () => window.clearTimeout(timer);
  }, [activeJobIds, jobs, loadJobs]);

  const runSearch = useCallback(
    async (nextPage: number, append: boolean) => {
      const keyword = query.trim();
      if (!keyword) {
        toast.error("请输入搜索关键词（禁漫也支持直接输入 PID/本子编号）");
        return;
      }
      searchAbortRef.current?.abort();
      const controller = new AbortController();
      searchAbortRef.current = controller;
      if (append) setLoadingMore(true);
      else setLoading(true);
      try {
        const data = await searchComicSources(keyword, source, nextPage, controller.signal);
        const items = data.results || [];
        setResults((prev) => (append ? [...prev, ...items] : items));
        setSourceErrors(data.errors || {});
        setSearchedQuery(keyword);
        setPage(nextPage);
        if (items.length === 0 && Object.keys(data.errors || {}).length === 0) {
          toast.info("没有找到匹配的作品");
        }
      } catch (err) {
        if ((err as { name?: string })?.name === "AbortError") return;
        const message = (err as { message?: string })?.message || "搜索失败，请稍后重试";
        if (!append) {
          setResults([]);
          setSourceErrors({});
        }
        toast.error(message);
      } finally {
        if (append) setLoadingMore(false);
        else setLoading(false);
      }
    },
    [query, source, toast],
  );

  const handleSubmit = (event: FormEvent) => {
    event.preventDefault();
    void runSearch(1, false);
  };

  const openDownloadDialog = (item: ComicSourceItem) => {
    setSelectedItem(item);
    if (!selectedLibraryId) {
      setSelectedLibraryId(comicLibraries[0]?.id || "");
    }
  };

  const handleConfirmDownload = async () => {
    if (!selectedItem) return;
    if (!selectedLibraryId) {
      toast.error("请选择目标漫画书库（标准布局的漫画书库）");
      return;
    }
    setSubmitting(true);
    try {
      const { job } = await downloadComic(selectedItem.source, selectedItem.id, selectedLibraryId);
      toast.success(`已创建下载任务：${selectedItem.title}`);
      setSelectedItem(null);
      setJobs((prev) => [job, ...prev.filter((item) => item.id !== job.id)]);
      void loadJobs(true);
    } catch (err) {
      toast.error((err as { message?: string })?.message || "创建下载任务失败");
    } finally {
      setSubmitting(false);
    }
  };

  const handleCancelJob = async (job: ComicDownloadJob) => {
    setCancellingId(job.id);
    try {
      await cancelComicDownload(job.id);
      toast.info("已发送取消请求");
      void loadJobs(true);
    } catch (err) {
      toast.error((err as { message?: string })?.message || "取消失败");
    } finally {
      setCancellingId("");
    }
  };

  const handleRetryJob = async (job: ComicDownloadJob) => {
    setRetryingId(job.id);
    try {
      const { job: next } = await retryComicDownload(job.id);
      toast.success(next.donePages > 0 ? "已继续下载（从断点续传）" : "已重新开始下载");
      setJobs((prev) => [next, ...prev.filter((item) => item.id !== next.id)]);
      void loadJobs(true);
    } catch (err) {
      toast.error((err as { message?: string })?.message || "继续下载失败");
    } finally {
      setRetryingId("");
    }
  };

  const handleDeleteJob = async (job: ComicDownloadJob) => {
    const active = isActiveJob(job);
    const confirmed = window.confirm(
      active
        ? `任务「${job.title || job.comicId}」仍在下载中，删除会先取消任务并清理未完成的临时文件。\n已写入书库的文件不受影响，确定删除？`
        : `确定删除任务「${job.title || job.comicId}」？\n会同时清理该任务未完成的临时缓存；已写入书库的漫画不受影响。`,
    );
    if (!confirmed) return;
    setDeletingId(job.id);
    try {
      await deleteComicDownload(job.id);
      setJobs((prev) => prev.filter((item) => item.id !== job.id));
      toast.success("已删除下载任务");
      void loadJobs(true);
    } catch (err) {
      toast.error((err as { message?: string })?.message || "删除任务失败");
    } finally {
      setDeletingId("");
    }
  };

  const selectedLibrary = comicLibraries.find((lib) => lib.id === selectedLibraryId);

  return (
    <>
      <PageHeader
        title="书源"
        description="从哔咔 / 禁漫搜索整本漫画并下载到本地书库"
        icon={Download}
        actions={
          <button
            type="button"
            onClick={() => {
              void loadJobs();
              void loadLibraries();
            }}
            className="inline-flex min-h-9 items-center gap-1.5 rounded-lg border border-border px-3 text-xs text-muted transition-colors hover:bg-card-hover hover:text-foreground"
          >
            <RefreshCw className="h-3.5 w-3.5" />
            刷新
          </button>
        }
      />
      <PageContent width="wide">
        <div className="mb-5 flex gap-1 rounded-xl border border-border bg-card/60 p-1">
          <Link
            href="/sources"
            className="inline-flex flex-1 items-center justify-center gap-2 rounded-lg px-4 py-2 text-sm text-muted transition hover:text-foreground"
          >
            <Globe2 className="h-4 w-4" /> 在线书源
          </Link>
          <Link
            href="/comic-download"
            aria-current="page"
            className="inline-flex flex-1 items-center justify-center gap-2 rounded-lg bg-accent px-4 py-2 text-sm text-accent-foreground"
          >
            <Download className="h-4 w-4" /> 漫画下载
          </Link>
        </div>
        <div className="space-y-5">
          {/* 独立搜索框（不与在线书源搜索/聚合混用） */}
          <section className="rounded-xl border border-border bg-card p-4 shadow-[var(--card-shadow)]">
            <form onSubmit={handleSubmit} className="flex flex-col gap-3">
              <div className="flex flex-wrap items-center gap-2">
                <div className="flex rounded-lg border border-border p-0.5" role="tablist" aria-label="漫画源">
                  {SOURCE_OPTIONS.map((item) => {
                    const active = source === item.value;
                    return (
                      <button
                        key={item.value}
                        type="button"
                        role="tab"
                        aria-selected={active}
                        onClick={() => setSource(item.value)}
                        className={`min-h-8 rounded-md px-3 text-xs font-medium transition-colors ${
                          active ? "bg-accent text-white" : "text-muted hover:bg-card-hover hover:text-foreground"
                        }`}
                      >
                        {item.label}
                      </button>
                    );
                  })}
                </div>
                <span className="text-xs text-muted">
                  搜索与下载共用「元数据与翻译」里的刮削代理开关
                </span>
              </div>
              <div className="flex gap-2">
                <div className="flex min-h-11 flex-1 items-center gap-2 rounded-lg border border-border bg-background px-3 focus-within:border-accent">
                  <Search className="h-4 w-4 shrink-0 text-muted" />
                  <input
                    value={query}
                    onChange={(event) => setQuery(event.target.value)}
                    placeholder="输入书名 / 作者搜索哔咔、禁漫；禁漫可直接输入 PID（如 123456 或 JM123456）"
                    className="min-w-0 flex-1 bg-transparent text-sm text-foreground outline-none placeholder:text-muted"
                    aria-label="漫画下载搜索关键词"
                  />
                  {query && (
                    <button
                      type="button"
                      aria-label="清空关键词"
                      onClick={() => setQuery("")}
                      className="text-muted transition-colors hover:text-foreground"
                    >
                      <X className="h-4 w-4" />
                    </button>
                  )}
                </div>
                <button
                  type="submit"
                  disabled={loading}
                  className="inline-flex min-h-11 items-center gap-1.5 rounded-lg bg-accent px-4 text-sm font-medium text-white transition-opacity hover:opacity-90 disabled:opacity-50"
                >
                  {loading ? <Loader2 className="h-4 w-4 animate-spin" /> : <Search className="h-4 w-4" />}
                  搜索
                </button>
              </div>
            </form>
            {(sourceErrors.bika || sourceErrors.jm) && (
              <div className="mt-3 space-y-1 rounded-lg border border-amber-500/30 bg-amber-500/10 p-3 text-xs text-amber-600 dark:text-amber-400">
                {sourceErrors.bika && (
                  <p className="flex items-start gap-1.5">
                    <AlertTriangle className="mt-0.5 h-3.5 w-3.5 shrink-0" />
                    哔咔：{sourceErrors.bika}
                  </p>
                )}
                {sourceErrors.jm && (
                  <p className="flex items-start gap-1.5">
                    <AlertTriangle className="mt-0.5 h-3.5 w-3.5 shrink-0" />
                    禁漫：{sourceErrors.jm}
                  </p>
                )}
              </div>
            )}
          </section>

          {/* 搜索结果 */}
          <section className="space-y-3">
            <div className="flex flex-wrap items-center justify-between gap-2">
              <h2 className="text-sm font-semibold text-foreground">
                {searchedQuery ? `「${searchedQuery}」的搜索结果` : "搜索结果"}
                {results.length > 0 && <span className="ml-2 text-xs font-normal text-muted">共 {results.length} 条</span>}
              </h2>
            </div>
            {loading ? (
              <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-3 xl:grid-cols-4 2xl:grid-cols-5">
                {Array.from({ length: 8 }).map((_, index) => (
                  <div key={index} className="overflow-hidden rounded-xl border border-border bg-card">
                    <div className="aspect-[3/4] animate-pulse bg-muted/10" />
                    <div className="space-y-2 p-3">
                      <div className="h-4 w-3/4 animate-pulse rounded bg-muted/10" />
                      <div className="h-3 w-1/2 animate-pulse rounded bg-muted/10" />
                    </div>
                  </div>
                ))}
              </div>
            ) : results.length === 0 ? (
              <div className="rounded-xl border border-dashed border-border bg-card p-10 text-center text-sm text-muted">
                {searchedQuery
                  ? "没有找到结果，换个关键词或切换源试试。"
                  : "输入关键词开始搜索（哔咔需先在「设置 → 元数据与翻译 → 哔咔」配置账号）。"}
              </div>
            ) : (
              <>
                <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-3 xl:grid-cols-4 2xl:grid-cols-5">
                  {results.map((item) => (
                    <article
                      key={`${item.source}-${item.id}`}
                      className="group flex flex-col overflow-hidden rounded-xl border border-border bg-card shadow-[var(--card-shadow)] transition-colors hover:border-accent/50"
                    >
                      <div className="relative aspect-[3/4] overflow-hidden bg-muted/10">
                        {item.cover ? (
                          <img
                            src={apiPath(item.cover)}
                            alt={item.title}
                            loading="lazy"
                            className="h-full w-full object-cover transition-transform duration-300 group-hover:scale-[1.02]"
                            onError={(event) => {
                              event.currentTarget.style.display = "none";
                            }}
                          />
                        ) : (
                          <div className="flex h-full w-full flex-col items-center justify-center gap-2 p-4 text-center text-muted">
                            <ImageIcon className="h-8 w-8 opacity-40" />
                            <span className="line-clamp-3 text-xs">{item.title}</span>
                          </div>
                        )}
                        <span className="absolute left-2 top-2 rounded-full bg-black/70 px-2 py-0.5 text-[10px] font-medium text-white">
                          {SOURCE_LABEL[item.source] || item.source}
                        </span>
                      </div>
                      <div className="flex flex-1 flex-col gap-2 p-3">
                        <div className="min-w-0">
                          <h3 className="line-clamp-2 text-sm font-semibold leading-snug text-foreground" title={item.title}>
                            {item.title}
                          </h3>
                          <p className="mt-1 truncate text-xs text-muted" title={item.author || "未知作者"}>
                            {item.author || "未知作者"}
                          </p>
                        </div>
                        <div className="flex flex-wrap gap-1.5 text-[10px] text-muted">
                          {typeof item.episodeCount === "number" && item.episodeCount > 0 && (
                            <span className="rounded-full bg-muted/10 px-2 py-0.5">{item.episodeCount} 话</span>
                          )}
                          {typeof item.pageCount === "number" && item.pageCount > 0 && (
                            <span className="rounded-full bg-muted/10 px-2 py-0.5">{item.pageCount} 页</span>
                          )}
                          {item.finished && (
                            <span className="rounded-full bg-emerald-500/10 px-2 py-0.5 text-emerald-600 dark:text-emerald-400">已完结</span>
                          )}
                        </div>
                        <button
                          type="button"
                          onClick={() => openDownloadDialog(item)}
                          className="mt-auto inline-flex min-h-9 items-center justify-center gap-1.5 rounded-lg bg-accent px-3 text-xs font-medium text-white transition-opacity hover:opacity-90"
                        >
                          <Download className="h-3.5 w-3.5" />
                          下载到书库
                        </button>
                      </div>
                    </article>
                  ))}
                </div>
                {results.length >= 10 && (
                  <div className="flex justify-center">
                    <button
                      type="button"
                      disabled={loadingMore}
                      onClick={() => void runSearch(page + 1, true)}
                      className="inline-flex min-h-9 items-center gap-1.5 rounded-lg border border-border px-4 text-xs text-foreground transition-colors hover:bg-card-hover disabled:opacity-50"
                    >
                      {loadingMore && <Loader2 className="h-3.5 w-3.5 animate-spin" />}
                      加载更多
                    </button>
                  </div>
                )}
              </>
            )}
          </section>

          {/* 下载任务 */}
          <section className="space-y-3">
            <div className="flex items-center justify-between">
              <h2 className="flex items-center gap-2 text-sm font-semibold text-foreground">
                <Layers className="h-4 w-4 text-accent" />
                下载任务
                {activeJobIds.size > 0 && (
                  <span className="rounded-full bg-accent/15 px-2 py-0.5 text-[10px] font-medium text-accent">
                    {activeJobIds.size} 个进行中
                  </span>
                )}
              </h2>
              <button
                type="button"
                onClick={() => void loadJobs()}
                disabled={jobsLoading}
                className="inline-flex min-h-8 items-center gap-1.5 rounded-lg border border-border px-2.5 text-xs text-muted transition-colors hover:bg-card-hover hover:text-foreground disabled:opacity-50"
              >
                <RefreshCw className={`h-3.5 w-3.5 ${jobsLoading ? "animate-spin" : ""}`} />
                刷新任务
              </button>
            </div>
            {jobs.length === 0 ? (
              <div className="rounded-xl border border-dashed border-border bg-card p-8 text-center text-sm text-muted">
                还没有下载任务。搜索作品后点击「下载到书库」即可开始。
              </div>
            ) : (
              <div className="space-y-2">
                {jobs.map((job) => {
                  const statusMeta = JOB_STATUS_META[job.status] || { label: job.status, className: "bg-muted/15 text-muted" };
                  const total = Math.max(job.totalPages, 0);
                  const percent = total > 0 ? Math.min(100, Math.round((job.donePages / total) * 100)) : job.status === "done" ? 100 : 0;
                  const active = isActiveJob(job);
                  return (
                    <article key={job.id} className="rounded-xl border border-border bg-card p-3.5 shadow-[var(--card-shadow)]">
                      <div className="flex flex-wrap items-start justify-between gap-2">
                        <div className="min-w-0 flex-1">
                          <div className="flex flex-wrap items-center gap-1.5">
                            <span className="rounded-full bg-accent/10 px-2 py-0.5 text-[10px] font-medium text-accent">
                              {SOURCE_LABEL[job.source] || job.source}
                            </span>
                            <h3 className="truncate text-sm font-semibold text-foreground" title={job.title || job.comicId}>
                              {job.title || `作品 ${job.comicId}`}
                            </h3>
                            <span className={`rounded-full px-2 py-0.5 text-[10px] font-medium ${statusMeta.className}`}>
                              {statusMeta.label}
                            </span>
                            {job.mode && (
                              <span className="rounded-full bg-muted/10 px-2 py-0.5 text-[10px] text-muted">
                                {job.mode === "series" ? "多话系列" : "单文件"}
                              </span>
                            )}
                          </div>
                          <p className="mt-1 truncate text-xs text-muted" title={job.author}>
                            {job.author || "未知作者"}
                            {job.targetPath ? ` · ${job.targetPath}` : ""}
                          </p>
                          {job.message && <p className="mt-1 text-xs text-muted">{job.message}</p>}
                        </div>
                        <div className="flex shrink-0 items-center gap-1.5">
                          {active && (
                            <button
                              type="button"
                              disabled={cancellingId === job.id}
                              onClick={() => void handleCancelJob(job)}
                              className="inline-flex min-h-8 items-center gap-1 rounded-lg border border-border px-2.5 text-xs text-muted transition-colors hover:border-red-500/40 hover:text-red-500 disabled:opacity-50"
                            >
                              {cancellingId === job.id ? (
                                <Loader2 className="h-3.5 w-3.5 animate-spin" />
                              ) : (
                                <Ban className="h-3.5 w-3.5" />
                              )}
                              取消
                            </button>
                          )}
                          {(job.status === "failed" || job.status === "cancelled") && (
                            <button
                              type="button"
                              disabled={retryingId === job.id}
                              onClick={() => void handleRetryJob(job)}
                              className="inline-flex min-h-8 items-center gap-1 rounded-lg border border-border px-2.5 text-xs text-foreground transition-colors hover:bg-card-hover disabled:opacity-50"
                            >
                              {retryingId === job.id ? (
                                <Loader2 className="h-3.5 w-3.5 animate-spin" />
                              ) : (
                                <RefreshCw className="h-3.5 w-3.5" />
                              )}
                              {job.donePages > 0 ? "继续下载" : "重新下载"}
                            </button>
                          )}
                          <button
                            type="button"
                            disabled={deletingId === job.id}
                            onClick={() => void handleDeleteJob(job)}
                            title="删除任务（清理未完成的临时缓存）"
                            aria-label={`删除任务 ${job.title || job.comicId}`}
                            className="inline-flex min-h-8 items-center gap-1 rounded-lg border border-border px-2.5 text-xs text-muted transition-colors hover:border-red-500/40 hover:text-red-500 disabled:opacity-50"
                          >
                            {deletingId === job.id ? (
                              <Loader2 className="h-3.5 w-3.5 animate-spin" />
                            ) : (
                              <Trash2 className="h-3.5 w-3.5" />
                            )}
                            删除
                          </button>
                        </div>
                      </div>
                      {(active || job.status === "done") && total > 0 && (
                        <div className="mt-3 flex items-center gap-2">
                          <div className="h-1.5 flex-1 overflow-hidden rounded-full bg-muted/15">
                            <div
                              className="h-full rounded-full bg-accent transition-[width] duration-500"
                              style={{ width: `${percent}%` }}
                            />
                          </div>
                          <span className="shrink-0 text-[11px] tabular-nums text-muted">
                            {job.donePages}/{job.totalPages} 页
                            {job.totalChapters > 0 && ` · ${job.doneChapters}/${job.totalChapters} 话`}
                          </span>
                        </div>
                      )}
                    </article>
                  );
                })}
              </div>
            )}
          </section>
        </div>
      </PageContent>

      {/* 下载确认弹窗 */}
      {selectedItem && (
        <div
          className="fixed inset-0 z-[80] flex items-center justify-center bg-black/50 p-4"
          role="dialog"
          aria-modal="true"
          aria-label="下载漫画到书库"
          onClick={(event) => {
            if (event.target === event.currentTarget) setSelectedItem(null);
          }}
        >
          <div className="w-full max-w-md rounded-xl border border-border bg-card p-5 shadow-xl">
            <div className="flex items-start justify-between gap-3">
              <div className="min-w-0">
                <h2 className="text-base font-semibold text-foreground">下载到书库</h2>
                <p className="mt-1 line-clamp-2 text-xs text-muted" title={selectedItem.title}>
                  {SOURCE_LABEL[selectedItem.source] || selectedItem.source} · {selectedItem.title}
                </p>
              </div>
              <button
                type="button"
                aria-label="关闭"
                onClick={() => setSelectedItem(null)}
                className="rounded-lg p-1 text-muted transition-colors hover:bg-card-hover hover:text-foreground"
              >
                <X className="h-4 w-4" />
              </button>
            </div>
            <div className="mt-4 space-y-3">
              <label className="block space-y-1.5">
                <span className="text-xs font-medium text-foreground">目标漫画书库</span>
                {librariesLoading ? (
                  <div className="flex min-h-10 items-center gap-2 rounded-lg border border-border px-3 text-xs text-muted">
                    <Loader2 className="h-3.5 w-3.5 animate-spin" />
                    正在加载书库…
                  </div>
                ) : comicLibraries.length === 0 ? (
                  <div className="rounded-lg border border-amber-500/30 bg-amber-500/10 p-3 text-xs text-amber-600 dark:text-amber-400">
                    没有可用的标准布局漫画书库（需为非锁定、已启用的漫画类型书库）。请先到「设置 → 书库管理」创建。
                  </div>
                ) : (
                  <select
                    value={selectedLibraryId}
                    onChange={(event) => setSelectedLibraryId(event.target.value)}
                    className="min-h-10 w-full rounded-lg border border-border bg-background px-3 text-sm text-foreground outline-none focus:border-accent"
                  >
                    {comicLibraries.map((lib) => (
                      <option key={lib.id} value={lib.id}>
                        {lib.name}
                      </option>
                    ))}
                  </select>
                )}
              </label>
              <div className="rounded-lg border border-border bg-background/60 p-3 text-xs text-muted">
                <p className="flex items-start gap-1.5">
                  <FolderOpen className="mt-0.5 h-3.5 w-3.5 shrink-0 text-accent" />
                  <span className="break-all">{namingPreview(selectedItem, selectedLibrary)}</span>
                </p>
                <ul className="mt-2 space-y-1 pl-5 text-[11px] leading-relaxed">
                  <li>单话作品保存为单个 CBZ（`[作者] 书名.cbz`）。</li>
                  <li>多话作品自动拆成多个 CBZ 放进 `[作者] 书名/` 文件夹，由书库识别为系列。</li>
                  <li>同名目标已存在时直接跳过；下载失败或取消可重新下载。</li>
                  <li>文件内嵌 ComicInfo.xml 元数据，并补写作者/标签/简介。</li>
                </ul>
              </div>
            </div>
            <div className="mt-5 flex items-center justify-end gap-2">
              <button
                type="button"
                onClick={() => setSelectedItem(null)}
                className="inline-flex min-h-10 items-center rounded-lg border border-border px-4 text-sm text-muted transition-colors hover:bg-card-hover hover:text-foreground"
              >
                取消
              </button>
              <button
                type="button"
                disabled={submitting || comicLibraries.length === 0 || !selectedLibraryId}
                onClick={() => void handleConfirmDownload()}
                className="inline-flex min-h-10 items-center gap-1.5 rounded-lg bg-accent px-4 text-sm font-medium text-white transition-opacity hover:opacity-90 disabled:opacity-50"
              >
                {submitting ? <Loader2 className="h-4 w-4 animate-spin" /> : <CheckCircle2 className="h-4 w-4" />}
                开始下载
              </button>
            </div>
          </div>
        </div>
      )}
    </>
  );
}
