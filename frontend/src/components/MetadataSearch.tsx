"use client";

import { apiPath } from "@/lib/base-path";
import React, { useState, useEffect } from "react";
import { useTranslation, useLocale } from "@/lib/i18n";
import { Search, Download, Check, Loader2, BookOpen, FileSearch, Filter } from "lucide-react";
import { emitScrapeApplied } from "@/lib/sync-event";
import { useMetadataProviders, metadataSourceIcon } from "@/hooks/useMetadataProviders";

interface MetadataResult {
  title?: string;
  author?: string;
  publisher?: string;
  year?: number;
  description?: string;
  language?: string;
  genre?: string;
  seriesName?: string;
  coverUrl?: string;
  source: string;
}

function isNovelFile(filename?: string): boolean {
  if (!filename) return false;
  const ext = filename.toLowerCase();
  return ext.endsWith(".txt") || ext.endsWith(".epub") || ext.endsWith(".mobi") || ext.endsWith(".azw3") || ext.endsWith(".html") || ext.endsWith(".htm");
}

const SOURCE_COLORS: Record<string, string> = {
  anilist: "bg-blue-500/15 text-blue-600 dark:text-blue-400",
  anilist_novel: "bg-blue-500/15 text-blue-600 dark:text-blue-400",
  bangumi: "bg-pink-500/15 text-pink-600 dark:text-pink-400",
  bangumi_novel: "bg-pink-500/15 text-pink-600 dark:text-pink-400",
  mangadex: "bg-orange-500/15 text-orange-600 dark:text-orange-400",
  mangaupdates: "bg-purple-500/15 text-purple-600 dark:text-purple-400",
  kitsu: "bg-amber-500/15 text-amber-600 dark:text-amber-400",
  googlebooks: "bg-emerald-500/15 text-emerald-600 dark:text-emerald-400",
  comicinfo: "bg-gray-500/15 text-gray-600 dark:text-gray-400",
};

interface Props {
  comicId: string;
  comicTitle: string;
  filename?: string;
  comicType?: string; // "comic" | "novel" — 优先使用此字段判断类型
  onApplied?: () => void;
}

export function MetadataSearch({ comicId, comicTitle, filename, comicType, onApplied }: Props) {
  const t = useTranslation();
  const { locale } = useLocale();
  const { providers, usableProviders, loading: providersLoading } = useMetadataProviders();

  // 优先使用数据库 type 字段判断，fallback 到文件后缀
  const isNovel = comicType ? comicType === "novel" : isNovelFile(filename);
  const matchesType = (p: { contentType: string }) =>
    p.contentType === (isNovel ? "novel" : "comic") || p.contentType === "both";
  const availableProviders = providers.filter(matchesType);
  const defaultSourceIds = usableProviders.filter(matchesType).map((p) => p.id);

  const getSourceName = (id: string) => {
    return (t.metadata?.sources as Record<string, string>)?.[id] ||
      providers.find((p) => p.id === id)?.displayName ||
      id;
  };
  const [query, setQuery] = useState(comicTitle);
  const [results, setResults] = useState<MetadataResult[]>([]);
  const [searching, setSearching] = useState(false);
  const [scanning, setScanning] = useState(false);
  const [applying, setApplying] = useState<number | null>(null);
  const [applied, setApplied] = useState<number | null>(null);
  const [error, setError] = useState("");
  const [enabledSources, setEnabledSources] = useState<string[]>([]);
  const [showSourceFilter, setShowSourceFilter] = useState(false);
  const [skipCover, setSkipCover] = useState(false); // P2-A: 不替换封面

  const defaultSourceKey = defaultSourceIds.join(",");
  useEffect(() => {
    setEnabledSources(defaultSourceKey ? defaultSourceKey.split(",") : []);
  }, [defaultSourceKey]);

  const toggleSource = (id: string) => {
    setEnabledSources((prev) =>
      prev.includes(id)
        ? prev.filter((s) => s !== id)
        : [...prev, id]
    );
  };

  const handleSearch = async () => {
    if (!query.trim() || enabledSources.length === 0) return;
    setSearching(true);
    setError("");
    setResults([]);
    setApplied(null);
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
      setResults(data.results || []);
      if (data.results?.length === 0) {
        setError(t.metadata?.noResults || "No results found");
      }
    } catch (err) {
      setError(err instanceof Error ? err.message : "Search failed");
    } finally {
      setSearching(false);
    }
  };

  const handleScanArchive = async () => {
    setScanning(true);
    setError("");
    try {
      // 小说使用专用刮削接口，漫画使用通用刮削接口
      const scanUrl = isNovel ? "/api/metadata/novel-scan" : "/api/metadata/scan";
      const res = await fetch(apiPath(scanUrl), {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ comicId, lang: locale, skipCover }),
      });
      const data = await res.json();
      if (!res.ok) throw new Error(data.error);
      if (data.source && data.source !== "none") {
        setApplied(-1);
        // 广播同步事件：扫描结果已应用
        emitScrapeApplied(comicId, "scraper", { source: data.source });
        onApplied?.();
      } else {
        setError(data.message || (isNovel
          ? (t.metadata?.noEpubMetadata || "No EPUB metadata or online results found")
          : (t.metadata?.noComicInfo || "No ComicInfo.xml found")));
      }
    } catch (err) {
      setError(err instanceof Error ? err.message : "Scan failed");
    } finally {
      setScanning(false);
    }
  };

  const handleApply = async (index: number) => {
    setApplying(index);
    try {
      const res = await fetch(apiPath("/api/metadata/apply"), {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ comicId, metadata: results[index], lang: locale, overwrite: true, skipCover }),
      });
      const data = await res.json();
      if (!res.ok) throw new Error(data.error);
      setApplied(index);
      // 广播同步事件：刮削结果已应用
      emitScrapeApplied(comicId, "scraper", {
        title: results[index].title,
        author: results[index].author,
        source: results[index].source,
      });
      onApplied?.();
    } catch (err) {
      setError(err instanceof Error ? err.message : "Apply failed");
    } finally {
      setApplying(null);
    }
  };

  return (
    <div className="space-y-3">
      <div className="flex flex-wrap gap-2">
        <div className="flex-1 min-w-0 relative">
          <Search className="absolute left-3 top-1/2 -translate-y-1/2 w-4 h-4 text-muted" />
          <input
            type="text"
            value={query}
            onChange={(e) => setQuery(e.target.value)}
            onKeyDown={(e) => e.key === "Enter" && handleSearch()}
            placeholder={t.metadata?.searchPlaceholder || "Search metadata..."}
            className="w-full pl-9 pr-3 py-2 bg-card border border-border rounded-lg text-sm text-foreground placeholder:text-muted focus:outline-none focus:border-accent"
          />
        </div>
        <div className="flex gap-1.5 shrink-0">
          <button
            onClick={handleSearch}
            disabled={searching || !query.trim() || enabledSources.length === 0}
            className="px-2.5 sm:px-3 py-2 bg-accent text-white rounded-lg text-sm hover:opacity-90 disabled:opacity-50 flex items-center gap-1.5"
          >
            {searching ? <Loader2 className="w-4 h-4 animate-spin" /> : <Search className="w-4 h-4" />}
            <span className="hidden sm:inline">{t.metadata?.search || "Search"}</span>
          </button>
          <button
            onClick={() => setShowSourceFilter(!showSourceFilter)}
            className={`px-2 py-2 rounded-lg text-sm flex items-center transition-colors ${
              showSourceFilter
                ? "bg-accent text-white"
                : "bg-card-hover text-foreground/70 hover:bg-surface"
            }`}
            title={t.metadata?.selectSources || "Select sources"}
          >
            <Filter className="w-4 h-4" />
          </button>
          <button
            onClick={handleScanArchive}
            disabled={scanning}
            className="px-2.5 sm:px-3 py-2 bg-card-hover text-foreground/70 rounded-lg text-sm hover:bg-surface disabled:opacity-50 flex items-center gap-1.5"
            title={isNovel
              ? (t.metadata?.scanNovel || "Scan novel metadata (EPUB OPF + online)")
              : (t.metadata?.scanArchive || "Scan archive for ComicInfo.xml")}
          >
            {scanning ? <Loader2 className="w-4 h-4 animate-spin" /> : <FileSearch className="w-4 h-4" />}
          </button>
        </div>
      </div>

      {/* Source filter panel：全部显示，站点关闭的源默认不勾选且不可选 */}
      {showSourceFilter && (
        <div className="flex flex-wrap gap-1.5 p-2 bg-card border border-border rounded-lg">
          {availableProviders.map((src) => (
            <button
              key={src.id}
              disabled={!src.enabled}
              title={src.enabled ? getSourceName(src.id) : `${getSourceName(src.id)}（已在「元数据与翻译」中关闭）`}
              onClick={() => toggleSource(src.id)}
              className={`px-2 py-1 rounded text-xs flex items-center gap-1 transition-colors ${
                enabledSources.includes(src.id)
                  ? SOURCE_COLORS[src.id] || "bg-accent/20 text-accent"
                  : "bg-card-hover text-muted opacity-50"
              } ${src.enabled ? "" : "cursor-not-allowed opacity-35"}`}
            >
              <span>{metadataSourceIcon(src.id, src.adult)}</span>
              <span>{getSourceName(src.id)}</span>
            </button>
          ))}
          {!providersLoading && availableProviders.length === 0 && (
            <span className="text-[11px] text-muted">正在读取数据源…</span>
          )}
          {!providersLoading && availableProviders.length > 0 && defaultSourceIds.length === 0 && (
            <span className="text-[11px] text-muted">
              当前无启用数据源，请在「设置 → 元数据与翻译」中开启对应刮削源
            </span>
          )}
        </div>
      )}

      {/* P2-A: 不替换封面开关 */}
      <label className="flex items-center gap-2 cursor-pointer select-none">
        <input
          type="checkbox"
          checked={skipCover}
          onChange={(e) => setSkipCover(e.target.checked)}
          className="h-3.5 w-3.5 rounded border-border accent-accent"
        />
        <span className="text-xs text-muted">
          {t.metadata?.skipCover || "不替换书籍封面"}
        </span>
      </label>

      {error && <div className="text-sm text-red-400">{error}</div>}

      {applied === -1 && (
        <div className="text-sm text-green-400 flex items-center gap-1.5">
          <Check className="w-4 h-4" />
          {isNovel
            ? (t.metadata?.appliedFromNovelScan || "Novel metadata applied successfully")
            : (t.metadata?.appliedFromArchive || "Metadata applied from ComicInfo.xml")}
        </div>
      )}

      {results.length > 0 && (
        <div className="space-y-2 max-h-80 overflow-y-auto">
          {results.map((result, i) => (
            <div
              key={i}
              className="p-3 bg-card border border-border rounded-lg"
            >
              <div className="flex items-start justify-between gap-2">
                {result.coverUrl && (
                  <img
                    src={/^(https?:|blob:|data:)/i.test(result.coverUrl) ? result.coverUrl : apiPath(result.coverUrl)}
                    alt={result.title || "cover"}
                    className="w-12 h-16 object-cover rounded flex-shrink-0 bg-card-hover"
                    onError={(e) => { (e.target as HTMLImageElement).style.display = "none"; }}
                  />
                )}
                <div className="flex-1 min-w-0">
                  <div className="flex items-center gap-2 mb-1">
                    <BookOpen className="w-4 h-4 text-accent flex-shrink-0" />
                    <span className="font-medium text-sm text-foreground truncate">
                      {result.title || "Unknown"}
                    </span>
                    <span className={`text-xs px-1.5 py-0.5 rounded ${SOURCE_COLORS[result.source] || "bg-card-hover text-muted"}`}>
                      {getSourceName(result.source)}
                    </span>
                  </div>
                  {result.author && (
                    <div className="text-xs text-foreground/70">
                      {t.metadata?.author || "Author"}: {result.author}
                    </div>
                  )}
                  {result.year && (
                    <div className="text-xs text-muted">
                      {result.year}
                      {result.publisher && ` · ${result.publisher}`}
                      {result.language && ` · ${result.language}`}
                    </div>
                  )}
                  {result.description && (
                    <div className="text-xs text-muted mt-1 line-clamp-2">
                      {result.description}
                    </div>
                  )}
                  {result.genre && (
                    <div className="flex flex-wrap gap-1 mt-1">
                      {result.genre.split(",").slice(0, 5).map((g) => (
                        <span key={g} className="text-xs px-1.5 py-0.5 bg-card-hover rounded text-muted">
                          {g.trim()}
                        </span>
                      ))}
                    </div>
                  )}
                </div>
                <button
                  onClick={() => handleApply(i)}
                  disabled={applying !== null}
                  className={`flex-shrink-0 px-2 py-1.5 rounded text-xs flex items-center gap-1 ${
                    applied === i
                      ? "bg-green-500/20 text-green-400"
                      : "bg-accent text-white hover:opacity-90"
                  } disabled:opacity-50`}
                >
                  {applying === i ? (
                    <Loader2 className="w-3 h-3 animate-spin" />
                  ) : applied === i ? (
                    <Check className="w-3 h-3" />
                  ) : (
                    <Download className="w-3 h-3" />
                  )}
                  {applied === i
                    ? (t.metadata?.applied || "Applied")
                    : (t.metadata?.apply || "Apply")}
                </button>
              </div>
            </div>
          ))}
        </div>
      )}
    </div>
  );
}
