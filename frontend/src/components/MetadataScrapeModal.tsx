"use client";

import { apiPath } from "@/lib/base-path";
import React, { useCallback, useEffect, useMemo, useState } from "react";
import { useTranslation, useLocale } from "@/lib/i18n";
import {
  Search,
  Loader2,
  FileSearch,
  Filter,
  Check,
  X,
  ArrowRight,
  Image as ImageIcon,
  Download,
  AlertCircle,
} from "lucide-react";
import { emitScrapeApplied } from "@/lib/sync-event";
import { useSiteSettings } from "@/hooks/useSiteSettings";

/* ── 类型 ── */

interface MetadataResult {
  title?: string;
  author?: string;
  publisher?: string;
  year?: number;
  description?: string;
  language?: string;
  genre?: string;
  coverUrl?: string;
  source: string;
  score?: number;
  externalRating?: number;
  externalRatingMax?: number;
}

interface ProviderInfo {
  id: string;
  displayName: string;
  contentType: string;
  enabled: boolean;
  adult: boolean;
}

/** 详情页当前的元数据，用于差异预览的「当前值」一侧。 */
export interface ScrapeCurrentComic {
  id: string;
  title: string;
  filename: string;
  type?: string;
  author?: string;
  publisher?: string;
  year?: number | null;
  description?: string;
  language?: string;
  genre?: string;
  metadataSource?: string;
  externalRating?: number | null;
  externalRatingMax?: number | null;
}

interface FieldDef {
  key: string;
  /** 当前值（用于对比） */
  current: (c: ScrapeCurrentComic) => string;
  /** 候选结果里的新值 */
  next: (r: MetadataResult) => string;
}

/* ── 工具函数 ── */

function isNovelFile(filename?: string): boolean {
  if (!filename) return false;
  const ext = filename.toLowerCase();
  return (
    ext.endsWith(".txt") ||
    ext.endsWith(".epub") ||
    ext.endsWith(".mobi") ||
    ext.endsWith(".azw3") ||
    ext.endsWith(".html") ||
    ext.endsWith(".htm")
  );
}

function norm(v: unknown): string {
  if (v === null || v === undefined) return "";
  return String(v).trim();
}

function scoreTone(score: number): string {
  if (score >= 85) return "bg-emerald-500/15 text-emerald-600 dark:text-emerald-400";
  if (score >= 40) return "bg-amber-500/15 text-amber-600 dark:text-amber-400";
  return "bg-zinc-500/15 text-zinc-500 dark:text-zinc-400";
}

interface Props {
  comic: ScrapeCurrentComic;
  open: boolean;
  onClose: () => void;
  onApplied?: () => void;
}

export function MetadataScrapeModal({ comic, open, onClose, onApplied }: Props) {
  const t = useTranslation();
  const { locale } = useLocale();
  const { adultSourcesEnabled } = useSiteSettings();

  const isNovel = comic.type ? comic.type === "novel" : isNovelFile(comic.filename);

  const [query, setQuery] = useState(comic.title || "");
  const [results, setResults] = useState<MetadataResult[]>([]);
  const [searching, setSearching] = useState(false);
  const [scanning, setScanning] = useState(false);
  const [applying, setApplying] = useState(false);
  const [error, setError] = useState("");
  const [notice, setNotice] = useState("");

  const [providers, setProviders] = useState<ProviderInfo[]>([]);
  const [enabledSources, setEnabledSources] = useState<string[]>([]);
  const [showSourceFilter, setShowSourceFilter] = useState(false);

  const [selectedIndex, setSelectedIndex] = useState<number | null>(null);
  const [checkedFields, setCheckedFields] = useState<string[]>([]);
  const [writeBack, setWriteBack] = useState(true);

  const getSourceName = useCallback(
    (id: string) => {
      const fromI18n = (t.metadata?.sources as Record<string, string> | undefined)?.[id];
      if (fromI18n) return fromI18n;
      return providers.find((p) => p.id === id)?.displayName || id;
    },
    [t, providers]
  );

  /* ── 数据源：从接口动态拉取 ── */

  useEffect(() => {
    if (!open) return;
    let cancelled = false;
    (async () => {
      try {
        const res = await fetch(apiPath("/api/metadata/providers"));
        if (!res.ok) return;
        const data = await res.json();
        if (cancelled) return;
        const list: ProviderInfo[] = data.providers || [];
        setProviders(list);
        const usable = list.filter(
          (p) =>
            p.enabled &&
            p.contentType === (isNovel ? "novel" : "comic") &&
            (!p.adult || adultSourcesEnabled)
        );
        setEnabledSources(usable.map((p) => p.id));
      } catch {
        /* 拉取失败时保持空列表，搜索按钮会因无可用源而禁用 */
      }
    })();
    return () => {
      cancelled = true;
    };
  }, [open, isNovel, adultSourcesEnabled]);

  /* ── 打开时重置状态 ── */

  useEffect(() => {
    if (open) {
      setQuery(comic.title || "");
      setResults([]);
      setSelectedIndex(null);
      setCheckedFields([]);
      setError("");
      setNotice("");
    }
  }, [open, comic.title]);

  const visibleProviders = useMemo(
    () =>
      providers.filter(
        (p) => p.contentType === (isNovel ? "novel" : "comic") && (!p.adult || adultSourcesEnabled)
      ),
    [providers, isNovel, adultSourcesEnabled]
  );

  const toggleSource = (id: string) => {
    setEnabledSources((prev) => (prev.includes(id) ? prev.filter((s) => s !== id) : [...prev, id]));
  };

  /* ── 搜索 ── */

  const handleSearch = async () => {
    if (!query.trim() || enabledSources.length === 0) return;
    setSearching(true);
    setError("");
    setNotice("");
    setResults([]);
    setSelectedIndex(null);
    setCheckedFields([]);
    try {
      const params = new URLSearchParams({
        q: query,
        sources: enabledSources.join(","),
        lang: locale,
        contentType: isNovel ? "novel" : "comic",
      });
      const res = await fetch(apiPath(`/api/metadata/search?${params}`));
      const data = await res.json();
      if (!res.ok) throw new Error(data.error);
      const list: MetadataResult[] = data.results || [];
      setResults(list);
      if (list.length === 0) setError(t.metadata?.noResults || "未找到结果");
    } catch (err) {
      setError(err instanceof Error ? err.message : "搜索失败");
    } finally {
      setSearching(false);
    }
  };

  /* ── 本地提取 ── */

  const handleScanArchive = async () => {
    setScanning(true);
    setError("");
    setNotice("");
    try {
      const scanUrl = isNovel ? "/api/metadata/novel-scan" : "/api/metadata/scan";
      const res = await fetch(apiPath(scanUrl), {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ comicId: comic.id, lang: locale }),
      });
      const data = await res.json();
      if (!res.ok) throw new Error(data.error);
      if (data.source && data.source !== "none") {
        setNotice(
          isNovel
            ? t.metadata?.appliedFromNovelScan || "小说元数据应用成功"
            : t.metadata?.appliedFromArchive || "已从 ComicInfo.xml 应用元数据"
        );
        emitScrapeApplied(comic.id, "detail", { source: data.source });
        onApplied?.();
      } else {
        setError(
          data.message ||
            (isNovel
              ? t.metadata?.noEpubMetadata || "未找到 EPUB 元数据或在线搜索结果"
              : t.metadata?.noComicInfo || "未找到 ComicInfo.xml")
        );
      }
    } catch (err) {
      setError(err instanceof Error ? err.message : "提取失败");
    } finally {
      setScanning(false);
    }
  };

  /* ── 字段定义与差异 ── */

  const fields: FieldDef[] = useMemo(
    () => [
      { key: "title", current: (c) => norm(c.title), next: (r) => norm(r.title) },
      { key: "author", current: (c) => norm(c.author), next: (r) => norm(r.author) },
      { key: "publisher", current: (c) => norm(c.publisher), next: (r) => norm(r.publisher) },
      { key: "year", current: (c) => norm(c.year), next: (r) => norm(r.year) },
      { key: "language", current: (c) => norm(c.language), next: (r) => norm(r.language) },
      { key: "genre", current: (c) => norm(c.genre), next: (r) => norm(r.genre) },
      { key: "description", current: (c) => norm(c.description), next: (r) => norm(r.description) },
      { key: "cover", current: () => "", next: (r) => norm(r.coverUrl) },
      {
        key: "source",
        current: (c) => norm(c.metadataSource),
        next: (r) => norm(r.source),
      },
      {
        key: "rating",
        current: (c) =>
          c.externalRating != null
            ? `${c.externalRating}${c.externalRatingMax ? ` / ${c.externalRatingMax}` : ""}`
            : "",
        next: (r) =>
          r.externalRating != null
            ? `${r.externalRating}${r.externalRatingMax ? ` / ${r.externalRatingMax}` : ""}`
            : "",
      },
    ],
    []
  );

  const fieldLabel = (key: string): string => {
    switch (key) {
      case "title":
        return t.metadata?.fieldTitle || "标题";
      case "author":
        return t.metadata?.author || "作者";
      case "publisher":
        return t.metadata?.publisher || "原作";
      case "year":
        return t.metadata?.year || "年份";
      case "language":
        return t.metadata?.language || "语言";
      case "genre":
        return t.metadata?.genre || "类型";
      case "description":
        return t.metadata?.description || "简介";
      case "cover":
        return t.metadata?.fieldCover || "封面";
      case "source":
        return t.metadata?.metadataSource || "数据来源";
      case "rating":
        return t.metadata?.fieldRating || "外部评分";
      default:
        return key;
    }
  };

  const selected = selectedIndex !== null ? results[selectedIndex] : null;

  const diffRows = useMemo(() => {
    if (!selected) return [];
    return fields
      .map((f) => {
        const cur = f.current(comic);
        const nxt = f.next(selected);
        return { key: f.key, current: cur, next: nxt, changed: cur !== nxt, hasNew: nxt !== "" };
      })
      .filter((row) => row.hasNew);
  }, [fields, comic, selected]);

  // 选中一条结果时，默认勾上所有「有值且与当前不同」的字段。
  const selectResult = (index: number) => {
    setSelectedIndex(index);
    setError("");
    setNotice("");
    const r = results[index];
    const defaults = fields
      .map((f) => ({ key: f.key, cur: f.current(comic), nxt: f.next(r) }))
      .filter((x) => x.nxt !== "" && x.cur !== x.nxt)
      .map((x) => x.key);
    setCheckedFields(defaults);
  };

  const toggleField = (key: string) => {
    setCheckedFields((prev) => (prev.includes(key) ? prev.filter((k) => k !== key) : [...prev, key]));
  };

  /* ── 应用 ── */

  const applyWith = async (fieldsToApply: string[], label: string) => {
    if (!selected) return;
    if (fieldsToApply.length === 0) {
      setError(t.metadata?.noFieldSelected || "请至少选择一个字段");
      return;
    }
    setApplying(true);
    setError("");
    setNotice("");
    try {
      const res = await fetch(apiPath("/api/metadata/apply"), {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          comicId: comic.id,
          metadata: selected,
          lang: locale,
          overwrite: true,
          fields: fieldsToApply,
          writeBack,
        }),
      });
      const data = await res.json();
      if (!res.ok) throw new Error(data.error);

      let msg = label;
      if (data.writtenBack) {
        msg += ` · ${t.metadata?.writtenBack || "已写回原文件"}`;
      } else if (data.writeBackError) {
        msg += ` · ${t.metadata?.writeBackFailed || "写回失败"}: ${data.writeBackError}`;
      }
      setNotice(msg);

      emitScrapeApplied(comic.id, "detail", {
        title: selected.title,
        author: selected.author,
        source: selected.source,
      });
      onApplied?.();
    } catch (err) {
      setError(err instanceof Error ? err.message : "应用失败");
    } finally {
      setApplying(false);
    }
  };

  if (!open) return null;

  return (
    <>
      <div
        className="fixed inset-0 z-50 bg-black/60 animate-backdrop-in"
        onClick={() => {
          if (!applying) onClose();
        }}
      />
      <div className="fixed left-1/2 top-1/2 z-50 flex max-h-[90vh] w-[calc(100%-2rem)] max-w-4xl -translate-x-1/2 -translate-y-1/2 flex-col overflow-hidden rounded-2xl bg-zinc-900 shadow-2xl animate-modal-in">
        {/* 头部 */}
        <div className="flex items-center justify-between border-b border-border/30 px-5 py-3.5">
          <div>
            <h3 className="text-base font-semibold text-foreground">
              {t.metadata?.scrapeMetadata || "刮削元数据"}
            </h3>
            <p className="mt-0.5 truncate text-xs text-muted">{comic.title}</p>
          </div>
          <button
            onClick={onClose}
            disabled={applying}
            className="rounded-lg p-1.5 text-muted transition-colors hover:bg-card-hover hover:text-foreground disabled:opacity-50"
          >
            <X className="h-4 w-4" />
          </button>
        </div>

        {/* 搜索栏 */}
        <div className="border-b border-border/30 px-5 py-3">
          <div className="flex flex-wrap gap-2">
            <div className="relative min-w-0 flex-1">
              <Search className="pointer-events-none absolute left-3 top-1/2 h-4 w-4 -translate-y-1/2 text-muted" />
              <input
                type="text"
                value={query}
                onChange={(e) => setQuery(e.target.value)}
                onKeyDown={(e) => e.key === "Enter" && handleSearch()}
                placeholder={t.metadata?.searchPlaceholder || "搜索元数据..."}
                className="w-full rounded-lg border border-border bg-card py-2 pl-9 pr-3 text-sm text-foreground placeholder:text-muted focus:border-accent focus:outline-none"
              />
            </div>
            <div className="flex shrink-0 gap-1.5">
              <button
                onClick={handleSearch}
                disabled={searching || !query.trim() || enabledSources.length === 0}
                className="flex items-center gap-1.5 rounded-lg bg-accent px-3 py-2 text-sm text-white hover:opacity-90 disabled:opacity-50"
              >
                {searching ? <Loader2 className="h-4 w-4 animate-spin" /> : <Search className="h-4 w-4" />}
                <span>{searching ? t.metadata?.searching || "搜索中..." : t.metadata?.search || "搜索"}</span>
              </button>
              <button
                onClick={() => setShowSourceFilter(!showSourceFilter)}
                className={`rounded-lg px-2 py-2 text-sm transition-colors ${
                  showSourceFilter ? "bg-accent text-white" : "bg-card-hover text-foreground/70 hover:bg-surface"
                }`}
                title={t.metadata?.selectSources || "选择数据源"}
              >
                <Filter className="h-4 w-4" />
              </button>
              <button
                onClick={handleScanArchive}
                disabled={scanning}
                className="flex items-center gap-1.5 rounded-lg bg-card-hover px-2.5 py-2 text-sm text-foreground/70 hover:bg-surface disabled:opacity-50"
                title={
                  isNovel
                    ? t.metadata?.scanNovel || "刮削小说元数据（EPUB 本地 + 在线搜索）"
                    : t.metadata?.scanArchive || "从压缩包提取 ComicInfo.xml"
                }
              >
                {scanning ? <Loader2 className="h-4 w-4 animate-spin" /> : <FileSearch className="h-4 w-4" />}
              </button>
            </div>
          </div>

          {showSourceFilter && (
            <div className="mt-2 flex flex-wrap gap-1.5 rounded-lg border border-border bg-card p-2">
              {visibleProviders.length === 0 && (
                <span className="text-xs text-muted">{t.metadata?.sourcesLoading || "加载数据源..."}</span>
              )}
              {visibleProviders.map((p) => {
                const on = enabledSources.includes(p.id);
                return (
                  <button
                    key={p.id}
                    onClick={() => p.enabled && toggleSource(p.id)}
                    disabled={!p.enabled}
                    title={p.enabled ? undefined : t.metadata?.sourceDisabled || "该数据源未启用"}
                    className={`flex items-center gap-1 rounded px-2 py-1 text-xs transition-colors ${
                      on
                        ? "bg-accent/20 text-accent"
                        : "bg-card-hover text-muted opacity-60"
                    } disabled:cursor-not-allowed disabled:opacity-40`}
                  >
                    {p.adult && <span className="text-[9px] font-semibold">18+</span>}
                    <span>{getSourceName(p.id)}</span>
                  </button>
                );
              })}
            </div>
          )}
        </div>

        {/* 主体：左结果列表，右差异预览 */}
        <div className="grid min-h-0 flex-1 grid-cols-1 overflow-hidden md:grid-cols-12">
          {/* 结果列表 */}
          <div className="min-h-0 overflow-y-auto border-b border-border/30 p-4 md:col-span-7 md:border-b-0 md:border-r">
            {results.length === 0 && !searching && (
              <div className="flex h-full min-h-[160px] flex-col items-center justify-center gap-2 text-center text-xs text-muted">
                <Search className="h-5 w-5 opacity-40" />
                <span>{t.metadata?.searchHint || "输入关键词后搜索，选中一条结果可预览差异"}</span>
              </div>
            )}
            <div className="space-y-2">
              {results.map((result, i) => {
                const score = result.score ?? 0;
                const isSelected = selectedIndex === i;
                return (
                  <button
                    key={i}
                    onClick={() => selectResult(i)}
                    className={`flex w-full items-start gap-3 rounded-lg border p-3 text-left transition-colors ${
                      isSelected
                        ? "border-accent bg-accent/5"
                        : "border-border bg-card hover:border-border/80 hover:bg-card-hover/40"
                    }`}
                  >
                    {result.coverUrl ? (
                      <img
                        src={/^(https?:|blob:|data:)/i.test(result.coverUrl) ? result.coverUrl : apiPath(result.coverUrl)}
                        alt={result.title || "cover"}
                        className="h-20 w-14 flex-shrink-0 rounded bg-card-hover object-cover"
                        onError={(e) => {
                          (e.target as HTMLImageElement).style.display = "none";
                        }}
                      />
                    ) : (
                      <div className="flex h-20 w-14 flex-shrink-0 items-center justify-center rounded bg-card-hover">
                        <ImageIcon className="h-4 w-4 text-muted/50" />
                      </div>
                    )}
                    <div className="min-w-0 flex-1">
                      <div className="mb-1 flex flex-wrap items-center gap-1.5">
                        <span className="truncate text-sm font-medium text-foreground">
                          {result.title || "Unknown"}
                        </span>
                        <span className="rounded bg-card-hover px-1.5 py-0.5 text-[10px] text-muted">
                          {getSourceName(result.source)}
                        </span>
                        <span className={`rounded px-1.5 py-0.5 text-[10px] font-medium ${scoreTone(score)}`}>
                          {t.metadata?.matchScore || "匹配度"} {score}
                        </span>
                      </div>
                      {result.author && (
                        <div className="truncate text-xs text-foreground/70">
                          {t.metadata?.author || "作者"}: {result.author}
                        </div>
                      )}
                      {(result.year || result.publisher || result.language) && (
                        <div className="truncate text-xs text-muted">
                          {[result.year, result.publisher, result.language].filter(Boolean).join(" · ")}
                        </div>
                      )}
                      {result.description && (
                        <div className="mt-1 line-clamp-2 text-xs text-muted">{result.description}</div>
                      )}
                    </div>
                  </button>
                );
              })}
            </div>
          </div>

          {/* 差异预览 + 应用 */}
          <div className="flex min-h-0 flex-col overflow-y-auto p-4 md:col-span-5">
            {!selected ? (
              <div className="flex h-full min-h-[160px] flex-col items-center justify-center gap-2 text-center text-xs text-muted">
                <ArrowRight className="h-5 w-5 opacity-40" />
                <span>{t.metadata?.diffHint || "在左侧选中一条结果，这里会列出字段差异"}</span>
              </div>
            ) : (
              <>
                <div className="mb-2 flex items-center justify-between">
                  <span className="text-xs font-medium uppercase tracking-wider text-muted">
                    {t.metadata?.diffPreview || "差异预览"}
                  </span>
                  <div className="flex gap-1.5 text-[11px]">
                    <button
                      onClick={() => setCheckedFields(diffRows.map((r) => r.key))}
                      className="text-accent hover:underline"
                    >
                      {t.metadata?.selectAll || "全选"}
                    </button>
                    <span className="text-muted">/</span>
                    <button
                      onClick={() => setCheckedFields([])}
                      className="text-muted hover:text-foreground hover:underline"
                    >
                      {t.metadata?.clearAll || "清空"}
                    </button>
                  </div>
                </div>

                <div className="space-y-1.5">
                  {diffRows.map((row) => {
                    const checked = checkedFields.includes(row.key);
                    return (
                      <label
                        key={row.key}
                        className={`flex cursor-pointer items-start gap-2 rounded-lg border p-2 transition-colors ${
                          checked ? "border-accent/50 bg-accent/5" : "border-border/50 bg-card/50"
                        }`}
                      >
                        <input
                          type="checkbox"
                          checked={checked}
                          onChange={() => toggleField(row.key)}
                          className="mt-0.5 h-3.5 w-3.5 rounded border-border accent-accent"
                        />
                        <div className="min-w-0 flex-1">
                          <div className="flex items-center gap-1.5">
                            <span className="text-[11px] font-medium text-foreground">{fieldLabel(row.key)}</span>
                            {row.changed ? (
                              <span className="rounded bg-amber-500/15 px-1 text-[9px] text-amber-600 dark:text-amber-400">
                                {t.metadata?.changed || "有变化"}
                              </span>
                            ) : (
                              <span className="rounded bg-zinc-500/15 px-1 text-[9px] text-muted">
                                {t.metadata?.sameValue || "相同"}
                              </span>
                            )}
                          </div>
                          {row.key === "cover" ? (
                            <div className="mt-1 flex items-center gap-2">
                              {selected.coverUrl && (
                                <img
                                  src={
                                    /^(https?:|blob:|data:)/i.test(selected.coverUrl)
                                      ? selected.coverUrl
                                      : apiPath(selected.coverUrl)
                                  }
                                  alt="new cover"
                                  className="h-16 w-12 rounded bg-card-hover object-cover"
                                  onError={(e) => {
                                    (e.target as HTMLImageElement).style.display = "none";
                                  }}
                                />
                              )}
                              <span className="text-[11px] text-muted">
                                {t.metadata?.coverWillReplace || "将替换当前封面"}
                              </span>
                            </div>
                          ) : (
                            <div className="mt-0.5 space-y-0.5">
                              <div className="truncate text-[11px] text-muted line-through">
                                {row.current || t.metadata?.emptyValue || "（空）"}
                              </div>
                              <div className="line-clamp-3 text-[11px] text-foreground">{row.next}</div>
                            </div>
                          )}
                        </div>
                      </label>
                    );
                  })}
                </div>

                {/* 写回开关 */}
                <label className="mt-3 flex cursor-pointer items-center gap-2 select-none">
                  <input
                    type="checkbox"
                    checked={writeBack}
                    onChange={(e) => setWriteBack(e.target.checked)}
                    className="h-3.5 w-3.5 rounded border-border accent-accent"
                  />
                  <span className="text-xs text-muted">
                    {t.metadata?.writeBackLabel || "写回原文件"}
                    <span className="ml-1 text-[10px] opacity-70">
                      {t.metadata?.writeBackDesc || "（ComicInfo.xml / OPF）"}
                    </span>
                  </span>
                </label>

                {/* 应用按钮 */}
                <div className="mt-3 flex flex-wrap gap-2">
                  <button
                    onClick={() =>
                      applyWith(checkedFields, t.metadata?.appliedFields || "已应用所选字段")
                    }
                    disabled={applying || checkedFields.length === 0}
                    className="flex flex-1 items-center justify-center gap-1.5 rounded-lg bg-accent px-3 py-2 text-sm text-white hover:opacity-90 disabled:opacity-50"
                  >
                    {applying ? <Loader2 className="h-4 w-4 animate-spin" /> : <Download className="h-4 w-4" />}
                    <span>
                      {t.metadata?.applySelected || "应用所选字段"}
                      {checkedFields.length > 0 ? `（${checkedFields.length}）` : ""}
                    </span>
                  </button>
                  <button
                    onClick={() => applyWith(["cover"], t.metadata?.appliedCover || "已替换封面")}
                    disabled={applying || !selected.coverUrl}
                    className="flex items-center gap-1.5 rounded-lg bg-card-hover px-3 py-2 text-sm text-foreground/80 hover:bg-surface disabled:opacity-50"
                  >
                    <ImageIcon className="h-4 w-4" />
                    <span>{t.metadata?.applyCoverOnly || "仅换封面"}</span>
                  </button>
                </div>
              </>
            )}

            {error && (
              <div className="mt-3 flex items-start gap-1.5 text-xs text-red-400">
                <AlertCircle className="mt-0.5 h-3.5 w-3.5 flex-shrink-0" />
                <span>{error}</span>
              </div>
            )}
            {notice && (
              <div className="mt-3 flex items-start gap-1.5 text-xs text-emerald-400">
                <Check className="mt-0.5 h-3.5 w-3.5 flex-shrink-0" />
                <span>{notice}</span>
              </div>
            )}
          </div>
        </div>
      </div>
    </>
  );
}
