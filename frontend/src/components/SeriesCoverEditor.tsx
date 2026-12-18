"use client";

import { useCallback, useRef, useState } from "react";
import { Download, Globe, ImagePlus, Layers, RefreshCw, X } from "lucide-react";
import { apiPath } from "@/lib/base-path";
import { invalidateSwCache } from "@/lib/pwa";
import { invalidateComicsCache } from "@/hooks/useComicList";
import { useTranslation } from "@/lib/i18n";
import { isNovelComic } from "@/lib/comic-utils";
import PdfRendererBanner from "@/components/PdfRendererBanner";

interface SeriesCoverEditorProps {
  seriesId: string;
  title: string;
  canManage: boolean;
  progress: number;
  comics: Array<{ id: string; title: string; type?: string; filename?: string }>;
}

/**
 * 系列封面展示 + 编辑组件。
 * 方案与独立作品（漫画/小说）封面完全一致：上传本地图片 / 输入 URL /
 * 从平台获取 / 使用第一张图 / 从内页或内嵌图选择 / 恢复默认。
 * 差别在于写入的是系列专用封面缓存（POST /api/series/:id/cover），
 * 从内页取图时需通过 comicId 指定系列内某一卷。
 */
export default function SeriesCoverEditor({
  seriesId,
  title,
  canManage,
  progress,
  comics,
}: SeriesCoverEditorProps) {
  const t = useTranslation();
  const [coverKey, setCoverKey] = useState(() => Date.now());
  const [showCoverMenu, setShowCoverMenu] = useState(false);
  const [showCoverUrlInput, setShowCoverUrlInput] = useState(false);
  const [coverUrlInput, setCoverUrlInput] = useState("");
  const [coverLoading, setCoverLoading] = useState(false);
  const coverFileRef = useRef<HTMLInputElement>(null);

  const [showCoverPicker, setShowCoverPicker] = useState(false);
  const [pickerComicId, setPickerComicId] = useState("");
  const [pickerMode, setPickerMode] = useState<"page" | "embedded">("page");
  const [pickerPages, setPickerPages] = useState(0);
  const [embeddedImages, setEmbeddedImages] = useState<{ index: number; path: string }[]>([]);

  const coverUrl = apiPath(`/api/comics/series_${seriesId}/thumbnail?v=${coverKey}`);
  const coverApi = apiPath(`/api/series/${seriesId}/cover`);

  const afterChange = useCallback(() => {
    invalidateSwCache(`/api/comics/series_${seriesId}/thumbnail`);
    invalidateComicsCache();
    setCoverKey(Date.now());
    setShowCoverMenu(false);
    setShowCoverUrlInput(false);
    setCoverUrlInput("");
  }, [seriesId]);

  const handleCoverUpload = useCallback(async (e: React.ChangeEvent<HTMLInputElement>) => {
    const file = e.target.files?.[0];
    if (!file) return;
    setCoverLoading(true);
    try {
      const formData = new FormData();
      formData.append("file", file);
      const res = await fetch(coverApi, { method: "POST", body: formData });
      if (res.ok) afterChange();
    } catch (err) {
      console.error("Series cover upload failed:", err);
    } finally {
      setCoverLoading(false);
      if (coverFileRef.current) coverFileRef.current.value = "";
    }
  }, [coverApi, afterChange]);

  const handleCoverFromUrl = useCallback(async () => {
    if (!coverUrlInput.trim()) return;
    setCoverLoading(true);
    try {
      const res = await fetch(coverApi, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ url: coverUrlInput.trim() }),
      });
      if (res.ok) afterChange();
    } catch (err) {
      console.error("Series cover fetch failed:", err);
    } finally {
      setCoverLoading(false);
    }
  }, [coverApi, coverUrlInput, afterChange]);

  const handleCoverReset = useCallback(async () => {
    setCoverLoading(true);
    try {
      const res = await fetch(coverApi, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ reset: true }),
      });
      if (res.ok) afterChange();
    } catch (err) {
      console.error("Series cover reset failed:", err);
    } finally {
      setCoverLoading(false);
    }
  }, [coverApi, afterChange]);

  const loadPickerForComic = useCallback(async (comicId: string) => {
    const comic = comics.find((c) => c.id === comicId);
    const novel = isNovelComic(comic ?? {});
    setPickerMode(novel ? "embedded" : "page");
    try {
      if (novel) {
        const res = await fetch(apiPath(`/api/comics/${comicId}/embedded-images`));
        if (!res.ok) return;
        const data = await res.json();
        const imgs: { index: number; path: string }[] = data.images || [];
        setEmbeddedImages(imgs);
        setPickerPages(imgs.length);
      } else {
        const res = await fetch(apiPath(`/api/comics/${comicId}/pages`));
        if (!res.ok) return;
        const data = await res.json();
        setPickerPages(data.totalPages || 0);
      }
    } catch {
      // ignore
    }
  }, [comics]);

  const handleOpenCoverPicker = useCallback(async () => {
    setShowCoverMenu(false);
    setCoverKey(Date.now());
    if (comics.length === 0) return;
    const firstId = comics[0].id;
    setPickerComicId(firstId);
    await loadPickerForComic(firstId);
    setShowCoverPicker(true);
  }, [comics, loadPickerForComic]);

  const handlePickerComicChange = useCallback(async (comicId: string) => {
    setPickerComicId(comicId);
    setEmbeddedImages([]);
    setPickerPages(0);
    await loadPickerForComic(comicId);
  }, [loadPickerForComic]);

  const handleSelectCoverPage = useCallback(async (pageIndex: number) => {
    setCoverLoading(true);
    try {
      const res = await fetch(coverApi, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ pageIndex, comicId: pickerComicId }),
      });
      if (res.ok) {
        afterChange();
        setShowCoverPicker(false);
      }
    } catch (err) {
      console.error("Series cover select failed:", err);
    } finally {
      setCoverLoading(false);
    }
  }, [coverApi, pickerComicId, afterChange]);

  const handleSelectEmbeddedImage = useCallback(async (embeddedImageIndex: number) => {
    setCoverLoading(true);
    try {
      const res = await fetch(coverApi, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ embeddedImageIndex, comicId: pickerComicId }),
      });
      if (res.ok) {
        afterChange();
        setShowCoverPicker(false);
      }
    } catch (err) {
      console.error("Series cover embedded select failed:", err);
    } finally {
      setCoverLoading(false);
    }
  }, [coverApi, pickerComicId, afterChange]);

  const handleCoverFromFirstPage = useCallback(async () => {
    if (!pickerComicId && comics.length > 0) setPickerComicId(comics[0].id);
    const sourceId = pickerComicId || comics[0]?.id || "";
    if (!sourceId) return;
    setCoverLoading(true);
    setShowCoverMenu(false);
    try {
      const res = await fetch(coverApi, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ useFirstPage: true, comicId: sourceId }),
      });
      if (res.ok) {
        afterChange();
      } else {
        const data = await res.json().catch(() => ({}));
        alert((data && data.error) || ((t.comicDetail as any)?.coverFirstPageFailed || "获取第一张图失败"));
      }
    } catch (err) {
      console.error("Series cover first-page failed:", err);
    } finally {
      setCoverLoading(false);
    }
  }, [coverApi, pickerComicId, comics, afterChange, t]);

  const handleCoverFromPlatform = useCallback(async () => {
    setCoverLoading(true);
    setShowCoverMenu(false);
    try {
      const res = await fetch(apiPath("/api/metadata/search"), {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ query: title, sources: ["anilist", "bangumi", "mangadex", "kitsu"] }),
      });
      if (res.ok) {
        const data = await res.json();
        const results = data.results || [];
        for (const r of results) {
          if (r.coverUrl) {
            const coverRes = await fetch(coverApi, {
              method: "POST",
              headers: { "Content-Type": "application/json" },
              body: JSON.stringify({ url: r.coverUrl }),
            });
            if (coverRes.ok) {
              afterChange();
              break;
            }
          }
        }
      }
    } catch (err) {
      console.error("Series platform cover fetch failed:", err);
    } finally {
      setCoverLoading(false);
    }
  }, [coverApi, title, afterChange]);

  return (
    <>
      <div className="motion-cover group relative aspect-[5/7] w-full overflow-hidden rounded-2xl bg-card shadow-lg">
        {/* eslint-disable-next-line @next/next/no-img-element */}
        <img src={coverUrl} alt={title} className="h-full w-full object-cover" />
        {canManage && (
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
        )}

        {showCoverMenu && (
          <div className="absolute inset-x-0 bottom-0 z-10 rounded-b-2xl bg-zinc-900/95 p-3 backdrop-blur-sm">
            <div className="space-y-1.5">
              <button onClick={() => coverFileRef.current?.click()} disabled={coverLoading} className="flex w-full items-center gap-2 rounded-lg px-3 py-2 text-xs text-zinc-200 transition-colors hover:bg-zinc-700/60">
                <ImagePlus className="h-3.5 w-3.5" />
                {t.comicDetail.uploadCover || "上传本地图片"}
              </button>
              <button onClick={() => setShowCoverUrlInput(!showCoverUrlInput)} disabled={coverLoading} className="flex w-full items-center gap-2 rounded-lg px-3 py-2 text-xs text-zinc-200 transition-colors hover:bg-zinc-700/60">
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
                  <button onClick={handleCoverFromUrl} disabled={coverLoading || !coverUrlInput.trim()} className="rounded-md bg-accent px-2 py-1.5 text-xs text-white disabled:opacity-50">
                    OK
                  </button>
                </div>
              )}
              <button onClick={handleCoverFromPlatform} disabled={coverLoading} className="flex w-full items-center gap-2 rounded-lg px-3 py-2 text-xs text-zinc-200 transition-colors hover:bg-zinc-700/60">
                <Download className="h-3.5 w-3.5" />
                {t.comicDetail.coverFromPlatform || "从漫画平台获取"}
              </button>
              <button onClick={handleCoverFromFirstPage} disabled={coverLoading || comics.length === 0} className="flex w-full items-center gap-2 rounded-lg px-3 py-2 text-xs text-zinc-200 transition-colors hover:bg-zinc-700/60 disabled:opacity-50">
                <ImagePlus className="h-3.5 w-3.5" />
                {(t.comicDetail as any)?.coverUseFirstPage || "使用第一张图"}
              </button>
              <button onClick={handleOpenCoverPicker} disabled={coverLoading || comics.length === 0} className="flex w-full items-center gap-2 rounded-lg px-3 py-2 text-xs text-zinc-200 transition-colors hover:bg-zinc-700/60 disabled:opacity-50">
                <Layers className="h-3.5 w-3.5" />
                {(t.comicDetail as any)?.coverFromArchive || "从内页选择"}
              </button>
              <button onClick={handleCoverReset} disabled={coverLoading} className="flex w-full items-center gap-2 rounded-lg px-3 py-2 text-xs text-zinc-200 transition-colors hover:bg-zinc-700/60">
                <RefreshCw className="h-3.5 w-3.5" />
                {t.comicDetail.resetCover || "恢复默认封面"}
              </button>
            </div>
          </div>
        )}

        <input ref={coverFileRef} type="file" accept="image/*" className="hidden" onChange={handleCoverUpload} />
        <div className="absolute inset-x-0 bottom-0 h-1.5 bg-black/30"><div className="h-full bg-accent" style={{ width: `${progress}%` }} /></div>
      </div>

      {showCoverPicker && (
        <>
          <div className="fixed inset-0 z-50 bg-black/70 animate-backdrop-in" onClick={() => setShowCoverPicker(false)} />
          <div className="fixed inset-4 z-50 flex flex-col rounded-2xl bg-zinc-900 shadow-2xl animate-modal-in sm:inset-8 lg:inset-16">
            <div className="flex items-center justify-between border-b border-border/40 px-4 py-3">
              <div className="flex items-center gap-3">
                <h3 className="text-base font-semibold text-foreground">
                  {pickerMode === "embedded"
                    ? ((t.comicDetail as any)?.coverFromEmbedded || "从内嵌图选择封面")
                    : (t.comicDetail?.coverFromArchive || "从内页选择封面")}
                </h3>
                {comics.length > 1 && (
                  <select
                    value={pickerComicId}
                    onChange={(e) => handlePickerComicChange(e.target.value)}
                    className="max-w-[220px] rounded-md bg-zinc-800 px-2 py-1 text-xs text-zinc-200 focus:outline-none"
                  >
                    {comics.map((c) => (
                      <option key={c.id} value={c.id}>{c.title}</option>
                    ))}
                  </select>
                )}
              </div>
              <button onClick={() => setShowCoverPicker(false)} className="rounded-lg p-1.5 text-muted hover:text-foreground">
                <X className="h-5 w-5" />
              </button>
            </div>
            {pickerMode !== "embedded" && (
              <div className="px-4 pt-3"><PdfRendererBanner compact /></div>
            )}
            <div className="flex-1 overflow-y-auto p-4">
              <div className="grid grid-cols-3 sm:grid-cols-4 md:grid-cols-5 lg:grid-cols-6 gap-3">
                {pickerMode === "embedded"
                  ? embeddedImages.slice(0, 50).map((img) => (
                      <button key={img.index} onClick={() => handleSelectEmbeddedImage(img.index)} disabled={coverLoading} title={img.path} className="group relative aspect-[5/7] overflow-hidden rounded-lg border-2 border-transparent bg-zinc-800 transition-all hover:border-accent hover:shadow-lg">
                        {/* eslint-disable-next-line @next/next/no-img-element */}
                        <img src={apiPath(`/api/comics/${pickerComicId}/embedded-image/${img.index}?v=${coverKey}`)} alt={`Image ${img.index + 1}`} className="h-full w-full object-cover" loading="lazy" />
                        <div className="absolute inset-0 flex items-center justify-center bg-black/0 transition-colors group-hover:bg-black/30">
                          <span className="rounded-full bg-black/60 px-2 py-0.5 text-xs font-medium text-white opacity-0 transition-opacity group-hover:opacity-100">{img.index + 1}</span>
                        </div>
                      </button>
                    ))
                  : Array.from({ length: Math.min(pickerPages, 50) }, (_, i) => (
                      <button key={i} onClick={() => handleSelectCoverPage(i)} disabled={coverLoading} className="group relative aspect-[5/7] overflow-hidden rounded-lg border-2 border-transparent bg-zinc-800 transition-all hover:border-accent hover:shadow-lg">
                        {/* eslint-disable-next-line @next/next/no-img-element */}
                        <img src={apiPath(`/api/comics/${pickerComicId}/page/${i}?v=${coverKey}`)} alt={`Page ${i + 1}`} className="h-full w-full object-cover" loading="lazy" />
                        <div className="absolute inset-0 flex items-center justify-center bg-black/0 transition-colors group-hover:bg-black/30">
                          <span className="rounded-full bg-black/60 px-2 py-0.5 text-xs font-medium text-white opacity-0 transition-opacity group-hover:opacity-100">{i + 1}</span>
                        </div>
                      </button>
                    ))}
              </div>
              {pickerPages > 50 && (
                <p className="mt-4 text-center text-xs text-muted">
                  {t.comicDetail?.coverPickerLimitMsg || `仅显示前 50 个，共 ${pickerPages} 个`}
                </p>
              )}
            </div>
          </div>
        </>
      )}
    </>
  );
}
