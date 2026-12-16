"use client";

import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { useParams } from "next/navigation";
import {
  ArrowUp,
  BookOpen,
  ChevronLeft,
  ChevronRight,
  Download,
  Eye,
  Loader2,
  Lock,
  RefreshCw,
} from "lucide-react";
import SanitizedHtmlContent from "@/components/reader/SanitizedHtmlContent";
import { apiPath } from "@/lib/base-path";
import {
  fetchPublicShare,
  fetchShareChapter,
  ShareApiError,
  type ShareChapterContent,
  type SharePublicInfo,
} from "@/api/shares";

const SHARE_EPUB_STYLES = `
  .share-epub-content, .share-epub-content p, .share-epub-content li, .share-epub-content blockquote {
    line-height: inherit;
    letter-spacing: inherit;
  }
  .share-epub-content p { margin-bottom: 1em; text-indent: 2em; }
  .share-epub-content h1, .share-epub-content h2, .share-epub-content h3,
  .share-epub-content h4, .share-epub-content h5, .share-epub-content h6 {
    font-weight: 600; margin: 1.5em 0 0.6em; text-indent: 0;
  }
  .share-epub-content h1 { font-size: 1.5em; }
  .share-epub-content h2 { font-size: 1.3em; }
  .share-epub-content h3 { font-size: 1.15em; }
  .share-epub-content em, .share-epub-content i { font-style: italic; }
  .share-epub-content strong, .share-epub-content b { font-weight: 600; }
  .share-epub-content blockquote {
    border-left: 3px solid currentColor; opacity: 0.75;
    padding-left: 1em; margin: 1em 0; text-indent: 0;
  }
  .share-epub-content ul, .share-epub-content ol { padding-left: 2em; margin: 0.5em 0; text-indent: 0; }
  .share-epub-content li { margin-bottom: 0.3em; }
  .share-epub-content img {
    max-width: 100%; height: auto; display: block;
    margin: 1em auto; border-radius: 6px;
  }
  .share-epub-content svg { width: 100%; max-width: 100%; height: auto; display: block; margin: 1em auto; }
  .share-epub-content a { color: inherit; text-decoration: underline; opacity: 0.8; }
  .share-epub-content hr { border: none; border-top: 1px solid currentColor; opacity: 0.2; margin: 2em 0; }
  .share-epub-content pre, .share-epub-content code { font-family: ui-monospace, monospace; font-size: 0.9em; }
  .share-epub-content pre { padding: 1em; border-radius: 6px; overflow-x: auto; background: rgba(127,127,127,0.12); text-indent: 0; }
  .share-epub-content table { border-collapse: collapse; width: 100%; margin: 1em 0; }
  .share-epub-content td, .share-epub-content th { border: 1px solid rgba(127,127,127,0.35); padding: 0.5em; }
  .share-epub-content sup { font-size: 0.75em; vertical-align: super; }
  .share-epub-content sub { font-size: 0.75em; vertical-align: sub; }
  .share-epub-content figure { margin: 1em 0; text-align: center; }
  .share-epub-content figcaption { font-size: 0.85em; opacity: 0.7; margin-top: 0.5em; }
`;

function FullScreenSpinner() {
  return (
    <div className="flex min-h-dvh items-center justify-center bg-background">
      <div className="flex flex-col items-center gap-3 text-muted">
        <Loader2 className="h-7 w-7 animate-spin text-accent" />
        <span className="text-xs">正在打开只读分享…</span>
      </div>
    </div>
  );
}

function ShareUnavailable({ message }: { message: string }) {
  return (
    <div className="flex min-h-dvh items-center justify-center bg-background px-4">
      <div className="w-full max-w-sm rounded-2xl border border-border bg-card p-6 text-center shadow-sm">
        <div className="mx-auto mb-4 flex h-12 w-12 items-center justify-center rounded-2xl bg-muted/20 text-muted">
          <Lock className="h-6 w-6" />
        </div>
        <h1 className="text-base font-semibold text-foreground">无法访问该分享</h1>
        <p className="mt-2 text-sm leading-relaxed text-muted">{message}</p>
        <p className="mt-4 text-xs leading-relaxed text-muted/70">
          链接可能已被撤销、停用或过期，请联系分享者重新获取。
        </p>
      </div>
    </div>
  );
}

/* ── 漫画分页图片 ── */
function SharePageImage({
  src,
  index,
  total,
  fit,
}: {
  src: string;
  index: number;
  total: number;
  fit: "width" | "height";
}) {
  const [loaded, setLoaded] = useState(false);
  const [failed, setFailed] = useState(false);
  const [retry, setRetry] = useState(0);

  const finalSrc = retry > 0 ? `${src}${src.includes("?") ? "&" : "?"}r=${retry}` : src;

  return (
    <div
      className={`relative mx-auto w-full overflow-hidden rounded-lg bg-card ${
        loaded || failed ? "" : "aspect-[5/7] animate-pulse"
      }`}
    >
      {failed ? (
        <div className="flex aspect-[5/7] flex-col items-center justify-center gap-3 text-xs text-muted">
          <span>第 {index + 1} 页加载失败</span>
          <button
            type="button"
            onClick={() => {
              setFailed(false);
              setRetry((n) => n + 1);
            }}
            className="inline-flex items-center gap-1.5 rounded-lg border border-border px-3 py-1.5 text-xs text-foreground transition-colors hover:border-accent hover:text-accent"
          >
            <RefreshCw className="h-3.5 w-3.5" />
            重试
          </button>
        </div>
      ) : (
        <img
          src={finalSrc}
          alt={`第 ${index + 1} 页 / 共 ${total} 页`}
          loading={index < 3 ? "eager" : "lazy"}
          decoding="async"
          draggable={false}
          onLoad={() => setLoaded(true)}
          onError={() => setFailed(true)}
          className={`block h-auto w-full select-none transition-opacity duration-200 ${
            loaded ? "opacity-100" : "opacity-0"
          } ${fit === "height" ? "mx-auto max-h-[calc(100dvh-5rem)] w-auto max-w-full object-contain" : ""}`}
        />
      )}
    </div>
  );
}

/* ── 分享信息头 ── */
function ShareHeader({
  info,
  fit,
  onFitChange,
}: {
  info: SharePublicInfo;
  fit: "width" | "height";
  onFitChange?: (f: "width" | "height") => void;
}) {
  return (
    <header className="sticky top-0 z-30 border-b border-border/60 bg-background/85 backdrop-blur-md">
      <div className="mx-auto flex h-14 max-w-5xl items-center gap-3 px-4">
        <span className="flex h-8 w-8 shrink-0 items-center justify-center rounded-lg bg-accent/10 text-accent">
          <BookOpen className="h-4 w-4" />
        </span>
        <div className="min-w-0 flex-1">
          <h1 className="truncate text-sm font-semibold text-foreground">{info.title}</h1>
          <p className="truncate text-[11px] text-muted">
            {info.author ? `${info.author} · ` : ""}
            <span className="inline-flex items-center gap-0.5 text-accent/90">
              <Eye className="h-3 w-3" />
              只读分享
            </span>
          </p>
        </div>
        {info.allowDownload && info.downloadUrl && (
          <a
            href={info.downloadUrl}
            aria-label="下载原文件"
            title="下载原文件"
            className="inline-flex h-8 shrink-0 items-center gap-1 rounded-lg border border-border bg-card px-2.5 text-[11px] font-medium text-foreground transition-colors hover:border-accent hover:text-accent"
          >
            <Download className="h-3.5 w-3.5" />
            <span className="hidden sm:inline">下载</span>
          </a>
        )}
        {!info.isNovel && onFitChange && (
          <div className="flex shrink-0 items-center rounded-lg border border-border bg-card p-0.5 text-[11px]">
            <button
              type="button"
              onClick={() => onFitChange("width")}
              aria-pressed={fit === "width"}
              className={`rounded-md px-2 py-1 font-medium transition-colors ${
                fit === "width" ? "bg-accent text-white" : "text-muted hover:text-foreground"
              }`}
            >
              适应宽度
            </button>
            <button
              type="button"
              onClick={() => onFitChange("height")}
              aria-pressed={fit === "height"}
              className={`rounded-md px-2 py-1 font-medium transition-colors ${
                fit === "height" ? "bg-accent text-white" : "text-muted hover:text-foreground"
              }`}
            >
              适应高度
            </button>
          </div>
        )}
      </div>
    </header>
  );
}

/* ── 漫画阅读 ── */
function ShareComicView({ info }: { info: SharePublicInfo }) {
  const [fit, setFit] = useState<"width" | "height">(() => {
    if (typeof window !== "undefined") {
      return localStorage.getItem("shareReaderFit") === "height" ? "height" : "width";
    }
    return "width";
  });
  const [currentPage, setCurrentPage] = useState(0);
  const [coverFailed, setCoverFailed] = useState(false);
  const pageRefs = useRef<(HTMLDivElement | null)[]>([]);

  const changeFit = useCallback((f: "width" | "height") => {
    setFit(f);
    try {
      localStorage.setItem("shareReaderFit", f);
    } catch {
      // ignore
    }
  }, []);

  useEffect(() => {
    const els = pageRefs.current.filter((el): el is HTMLDivElement => Boolean(el));
    if (els.length === 0 || typeof IntersectionObserver === "undefined") return;
    const observer = new IntersectionObserver(
      (entries) => {
        for (const entry of entries) {
          if (!entry.isIntersecting) continue;
          const idx = Number((entry.target as HTMLElement).dataset.page);
          if (!Number.isNaN(idx)) setCurrentPage(idx);
        }
      },
      { rootMargin: "-45% 0px -45% 0px", threshold: 0 }
    );
    els.forEach((el) => observer.observe(el));
    return () => observer.disconnect();
  }, [info.totalPages]);

  const goToPage = useCallback((index: number) => {
    const target = pageRefs.current[index];
    if (!target) return;
    target.scrollIntoView({ behavior: "smooth", block: "start" });
  }, []);

  const total = info.totalPages;

  return (
    <div className="min-h-dvh bg-background text-foreground">
      <ShareHeader info={info} fit={fit} onFitChange={changeFit} />

      <main className="mx-auto max-w-4xl px-3 pb-24 pt-4 sm:px-6">
        {/* 作品信息卡 */}
        <section className="mb-5 flex gap-4 rounded-2xl border border-border/70 bg-card p-4">
          {!coverFailed && (
            <img
              src={apiPath(info.coverUrl)}
              alt={`${info.title} 封面`}
              className="hidden h-32 w-[92px] shrink-0 rounded-lg object-cover shadow-sm sm:block"
              onError={() => setCoverFailed(true)}
            />
          )}
          <div className="min-w-0 flex-1">
            <h2 className="text-base font-semibold leading-snug text-foreground sm:text-lg">{info.title}</h2>
            {info.author && <p className="mt-1 text-xs text-muted">{info.author}</p>}
            {info.description && (
              <p className="mt-2 line-clamp-4 whitespace-pre-line text-xs leading-relaxed text-muted">
                {info.description}
              </p>
            )}
            <div className="mt-2.5 flex flex-wrap items-center gap-2 text-[11px] text-muted">
              <span className="rounded-full bg-accent/10 px-2 py-0.5 font-medium text-accent">
                共 {total} 页
              </span>
              <span>只读浏览 · {info.allowDownload ? "可下载原文件" : "不支持下载"} · 不可修改</span>
            </div>
          </div>
        </section>

        {/* 页面列表 */}
        {total === 0 ? (
          <div className="rounded-2xl border border-dashed border-border px-6 py-14 text-center text-sm text-muted">
            这本作品没有可显示的页面
          </div>
        ) : (
          <div className={fit === "width" ? "space-y-3" : "space-y-4"}>
            {info.pages.map((page, i) => (
              <div
                key={page.index}
                data-page={i}
                ref={(el) => {
                  pageRefs.current[i] = el;
                }}
                className="scroll-mt-16"
              >
                <SharePageImage
                  src={page.url}
                  index={i}
                  total={total}
                  fit={fit}
                />
              </div>
            ))}
            <div className="py-6 text-center text-xs text-muted">— 已到最后一页 —</div>
          </div>
        )}
      </main>

      {/* 悬浮页码 / 翻页 */}
      <div className="fixed bottom-4 left-1/2 z-30 flex -translate-x-1/2 items-center gap-1 rounded-full border border-border bg-card/90 px-1.5 py-1 shadow-lg backdrop-blur">
        <button
          type="button"
          onClick={() => goToPage(Math.max(0, currentPage - 1))}
          disabled={currentPage <= 0}
          aria-label="上一页"
          className="flex h-8 w-8 items-center justify-center rounded-full text-muted transition-colors hover:bg-card-hover hover:text-foreground disabled:opacity-35"
        >
          <ChevronLeft className="h-4 w-4" />
        </button>
        <span className="min-w-[64px] text-center text-xs font-medium tabular-nums text-foreground">
          {total > 0 ? `${Math.min(currentPage + 1, total)} / ${total}` : "0 / 0"}
        </span>
        <button
          type="button"
          onClick={() => goToPage(Math.min(total - 1, currentPage + 1))}
          disabled={currentPage >= total - 1}
          aria-label="下一页"
          className="flex h-8 w-8 items-center justify-center rounded-full text-muted transition-colors hover:bg-card-hover hover:text-foreground disabled:opacity-35"
        >
          <ChevronRight className="h-4 w-4" />
        </button>
        <button
          type="button"
          onClick={() => window.scrollTo({ top: 0, behavior: "smooth" })}
          aria-label="回到顶部"
          title="回到顶部"
          className="ml-0.5 flex h-8 w-8 items-center justify-center rounded-full text-muted transition-colors hover:bg-card-hover hover:text-foreground"
        >
          <ArrowUp className="h-4 w-4" />
        </button>
      </div>
    </div>
  );
}

/* ── 小说阅读 ── */
function ShareNovelView({ info }: { info: SharePublicInfo }) {
  const storageKey = `share-chapter:${info.token}`;
  const [chapterIndex, setChapterIndex] = useState<number>(() => {
    if (typeof window !== "undefined") {
      const saved = Number(window.sessionStorage.getItem(storageKey));
      if (Number.isInteger(saved) && saved >= 0 && saved < info.totalPages) return saved;
    }
    return 0;
  });
  const [chapter, setChapter] = useState<ShareChapterContent | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState("");
  const cacheRef = useRef<Map<number, ShareChapterContent>>(new Map());
  const contentRef = useRef<HTMLDivElement>(null);

  const total = info.totalPages;

  const loadChapter = useCallback(
    async (index: number, signal?: AbortSignal, force = false) => {
      if (!force) {
        const cached = cacheRef.current.get(index);
        if (cached) {
          setChapter(cached);
          setError("");
          setLoading(false);
          return;
        }
      }
      setLoading(true);
      setError("");
      try {
        const data = await fetchShareChapter(info.token, index, signal);
        if (signal?.aborted) return;
        cacheRef.current.set(index, data);
        setChapter(data);
      } catch (err) {
        if ((err as Error)?.name === "AbortError") return;
        setChapter(null);
        setError(err instanceof Error ? err.message : "章节加载失败");
      } finally {
        if (!signal?.aborted) setLoading(false);
      }
    },
    [info.token]
  );

  useEffect(() => {
    const controller = new AbortController();
    void loadChapter(chapterIndex, controller.signal);
    try {
      window.sessionStorage.setItem(storageKey, String(chapterIndex));
    } catch {
      // ignore
    }
    contentRef.current?.scrollIntoView({ block: "start" });
    return () => controller.abort();
  }, [chapterIndex, loadChapter, storageKey]);

  const goChapter = useCallback(
    (index: number) => {
      if (index < 0 || index >= total) return;
      setChapterIndex(index);
    },
    [total]
  );

  const chapterTitle = useMemo(() => {
    if (chapter?.title) return chapter.title;
    const item = info.pages[chapterIndex];
    return item?.title || `第 ${chapterIndex + 1} 章`;
  }, [chapter, chapterIndex, info.pages]);

  const isHtml = Boolean(chapter?.mimeType && chapter.mimeType.toLowerCase().includes("html"));
  // EPUB 章节正文自带标题时不再额外重复一行标题。
  const contentAlreadyTitled = isHtml && Boolean(chapter?.content && chapterTitle && chapter.content.includes(chapterTitle));

  return (
    <div className="min-h-dvh bg-background text-foreground">
      <ShareHeader info={info} fit="width" />

      <main ref={contentRef} className="mx-auto max-w-3xl scroll-mt-14 px-4 pb-28 pt-4 sm:px-6">
        <div className="mb-4 flex flex-wrap items-center justify-between gap-2">
          <div className="min-w-0">
            <p className="text-[11px] text-muted">
              {info.author ? `${info.author} · ` : ""}共 {total} 章
            </p>
            <h2 className="mt-0.5 truncate text-sm font-medium text-muted">
              第 {chapterIndex + 1} / {total} 章
            </h2>
          </div>
          {total > 1 && (
            <select
              value={chapterIndex}
              onChange={(e) => goChapter(Number(e.target.value))}
              aria-label="选择章节"
              className="max-w-[55vw] rounded-lg border border-border bg-card px-2.5 py-1.5 text-xs text-foreground outline-none focus:border-accent/60 sm:max-w-xs"
            >
              {info.pages.map((p, i) => (
                <option key={p.index} value={i}>
                  {p.title || `第 ${i + 1} 章`}
                </option>
              ))}
            </select>
          )}
        </div>

        <article className="rounded-2xl border border-border/70 bg-card px-4 py-6 sm:px-8 sm:py-8">
          {!contentAlreadyTitled && (
            <h3 className="mb-6 text-center text-lg font-semibold leading-snug text-foreground sm:text-xl">
              {chapterTitle}
            </h3>
          )}

          {loading ? (
            <div className="flex items-center justify-center gap-2 py-16 text-xs text-muted">
              <Loader2 className="h-4 w-4 animate-spin text-accent" />
              正在加载本章…
            </div>
          ) : error ? (
            <div className="flex flex-col items-center gap-3 py-12 text-sm text-muted">
              <span>{error}</span>
              <button
                type="button"
                onClick={() => void loadChapter(chapterIndex, undefined, true)}
                className="inline-flex items-center gap-1.5 rounded-lg border border-border px-3 py-1.5 text-xs text-foreground transition-colors hover:border-accent hover:text-accent"
              >
                <RefreshCw className="h-3.5 w-3.5" />
                重试
              </button>
            </div>
          ) : isHtml ? (
            <div className="text-[17px] leading-8 text-foreground">
              <style>{SHARE_EPUB_STYLES}</style>
              <SanitizedHtmlContent className="share-epub-content" html={chapter?.content || ""} />
            </div>
          ) : (
            <div className="whitespace-pre-wrap break-words text-[17px] leading-8 text-foreground">
              {chapter?.content || "（本章暂无内容）"}
            </div>
          )}
        </article>

        {/* 底部章节导航 */}
        <div className="mt-5 flex items-center justify-between gap-3">
          <button
            type="button"
            onClick={() => goChapter(chapterIndex - 1)}
            disabled={chapterIndex <= 0}
            className="inline-flex items-center gap-1 rounded-xl border border-border bg-card px-3.5 py-2 text-xs font-medium text-foreground transition-colors hover:border-accent hover:text-accent disabled:cursor-not-allowed disabled:opacity-40"
          >
            <ChevronLeft className="h-4 w-4" />
            上一章
          </button>
          <span className="text-[11px] tabular-nums text-muted">
            {chapterIndex + 1} / {total}
          </span>
          <button
            type="button"
            onClick={() => goChapter(chapterIndex + 1)}
            disabled={chapterIndex >= total - 1}
            className="inline-flex items-center gap-1 rounded-xl border border-border bg-card px-3.5 py-2 text-xs font-medium text-foreground transition-colors hover:border-accent hover:text-accent disabled:cursor-not-allowed disabled:opacity-40"
          >
            下一章
            <ChevronRight className="h-4 w-4" />
          </button>
        </div>

        <p className="mt-4 text-center text-[11px] text-muted/70">
          只读分享 · 无法访问站内其他内容
        </p>
      </main>
    </div>
  );
}

/* ── 页面入口 ── */
export default function PublicSharePage() {
  const params = useParams();
  const token = typeof params.token === "string" ? params.token : "";
  const [info, setInfo] = useState<SharePublicInfo | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState("");

  useEffect(() => {
    if (!token) {
      setError("缺少分享码");
      setLoading(false);
      return;
    }
    const controller = new AbortController();
    setLoading(true);
    setError("");
    fetchPublicShare(token, controller.signal)
      .then((data) => {
        if (!controller.signal.aborted) setInfo(data);
      })
      .catch((err) => {
        if ((err as Error)?.name === "AbortError") return;
        const message =
          err instanceof ShareApiError
            ? err.message
            : err instanceof Error
              ? err.message
              : "分享链接不可用";
        setError(message);
      })
      .finally(() => {
        if (!controller.signal.aborted) setLoading(false);
      });
    return () => controller.abort();
  }, [token]);

  useEffect(() => {
    if (info?.title) document.title = `${info.title} · 只读分享`;
  }, [info?.title]);

  if (loading) return <FullScreenSpinner />;
  if (error || !info) return <ShareUnavailable message={error || "分享链接不可用"} />;
  if (info.isNovel) return <ShareNovelView info={info} />;
  return <ShareComicView info={info} />;
}
