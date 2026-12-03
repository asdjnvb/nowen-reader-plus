"use client";

import { useCallback, useEffect, useMemo, useState } from "react";
import Link from "next/link";
import { useParams } from "next/navigation";
import {
  ArrowLeft,
  BookOpen,
  Check,
  ChevronLeft,
  ChevronRight,
  Compass,
  Loader2,
  Plus,
  RefreshCw,
} from "lucide-react";
import { PageContent, PageHeader } from "@/components/PageHeader";
import { useToast } from "@/components/Toast";
import { apiPath } from "@/lib/base-path";
import { onlineComicId } from "@/lib/online-id";
import {
  exploreSource,
  fetchExploreCategories,
  fetchSourceCatalog,
  setOnlineLibrary,
  type ExploreCategory,
  type SourceBook,
} from "@/api/sources";

export default function SourceDiscoverPage() {
  const params = useParams();
  const instanceId = String(params.id || "");
  const toast = useToast();

  const [sourceName, setSourceName] = useState("");
  const [categories, setCategories] = useState<ExploreCategory[]>([]);
  const [categoryIndex, setCategoryIndex] = useState(0);
  const [page, setPage] = useState(1);
  const [books, setBooks] = useState<SourceBook[]>([]);
  const [libraryIds, setLibraryIds] = useState<Set<string>>(() => new Set());
  const [pendingIds, setPendingIds] = useState<Set<string>>(() => new Set());
  const [categoriesLoading, setCategoriesLoading] = useState(true);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState("");
  const [categoryError, setCategoryError] = useState("");

  // Load the source name and its discover categories once.
  useEffect(() => {
    if (!instanceId) return;
    let cancelled = false;
    fetchSourceCatalog()
      .then((catalog) => {
        if (cancelled) return;
        const instance = catalog.instances.find((item) => item.id === instanceId);
        setSourceName(instance?.name || instanceId);
      })
      .catch(() => {
        if (!cancelled) setSourceName(instanceId);
      });
    fetchExploreCategories(instanceId)
      .then((list) => {
        if (cancelled) return;
        setCategories(list);
        if (list.length === 0) setCategoryError("该书源没有声明可用的发现分类");
      })
      .catch((fetchError) => {
        if (!cancelled) {
          setCategoryError(fetchError instanceof Error ? fetchError.message : "无法加载发现分类");
        }
      })
      .finally(() => {
        if (!cancelled) setCategoriesLoading(false);
      });
    return () => {
      cancelled = true;
    };
  }, [instanceId]);

  const loadBooks = useCallback(
    async (index: number, targetPage: number) => {
      if (!instanceId) return;
      setLoading(true);
      setError("");
      try {
        const found = await exploreSource(instanceId, index, targetPage);
        setBooks(found);
        setCategoryIndex(index);
        setPage(targetPage);
        setLibraryIds(
          new Set(
            found.filter((book) => book.inLibrary).map((book) => onlineComicId(instanceId, book.id)),
          ),
        );
      } catch (fetchError) {
        setBooks([]);
        setError(fetchError instanceof Error ? fetchError.message : "加载失败");
      } finally {
        setLoading(false);
      }
    },
    [instanceId],
  );

  // Load the first category as soon as the category list is known.
  useEffect(() => {
    if (categoriesLoading || categories.length === 0) return;
    void loadBooks(0, 1);
  }, [categoriesLoading, categories.length, loadBooks]);

  const handleToggleLibrary = useCallback(
    async (book: SourceBook) => {
      const virtualId = onlineComicId(instanceId, book.id);
      if (pendingIds.has(virtualId)) return;
      const next = !libraryIds.has(virtualId);
      setPendingIds((prev) => new Set(prev).add(virtualId));
      try {
        const response = await setOnlineLibrary(virtualId, {
          inLibrary: next,
          title: book.title,
          author: book.author,
          description: book.description,
          coverUrl: book.coverUrl,
          type: book.type,
        });
        setLibraryIds((prev) => {
          const updated = new Set(prev);
          if (response.inLibrary) updated.add(virtualId);
          else updated.delete(virtualId);
          return updated;
        });
        toast.success(response.inLibrary ? "已加入「在线书源」书库" : "已从书库移除");
      } catch (toggleError) {
        toast.error(toggleError instanceof Error ? toggleError.message : "操作失败，请重试");
      } finally {
        setPendingIds((prev) => {
          const updated = new Set(prev);
          updated.delete(virtualId);
          return updated;
        });
      }
    },
    [instanceId, libraryIds, pendingIds, toast],
  );

  const activeCategory = useMemo(() => categories[categoryIndex], [categories, categoryIndex]);

  return (
    <>
      <PageHeader
        title={sourceName ? `${sourceName} · 发现` : "发现"}
        description="按网站浏览分类榜单，点卡片查看详情，也可直接加入书库"
      />
      <PageContent>
        <div className="mb-4 flex flex-wrap items-center gap-3">
          <Link
            href="/sources"
            className="inline-flex items-center gap-1.5 rounded-lg border border-border px-3 py-1.5 text-xs text-muted transition hover:border-accent hover:text-accent"
          >
            <ArrowLeft className="h-3.5 w-3.5" /> 返回在线书源
          </Link>
          <button
            type="button"
            disabled={loading || categories.length === 0}
            onClick={() => void loadBooks(categoryIndex, page)}
            className="inline-flex items-center gap-1.5 rounded-lg border border-border px-3 py-1.5 text-xs text-muted transition hover:border-accent hover:text-accent disabled:opacity-40"
          >
            {loading ? <Loader2 className="h-3.5 w-3.5 animate-spin" /> : <RefreshCw className="h-3.5 w-3.5" />}
            刷新
          </button>
        </div>

        {categoriesLoading ? (
          <div className="flex items-center justify-center gap-2 py-16 text-muted">
            <Loader2 className="h-5 w-5 animate-spin" /> 正在加载分类…
          </div>
        ) : categories.length === 0 ? (
          <div className="rounded-2xl border border-dashed border-border p-12 text-center">
            <Compass className="mx-auto mb-3 h-10 w-10 text-muted" />
            <p className="text-foreground">这个书源暂无可用的发现页</p>
            <p className="mt-1 text-sm text-muted">{categoryError || "书源 JSON 中没有 exploreUrl，或站点已改版"}</p>
            <Link
              href="/sources"
              className="mt-4 inline-flex rounded-xl bg-accent px-4 py-2 text-sm text-accent-foreground"
            >
              去搜索
            </Link>
          </div>
        ) : (
          <>
            <div className="mb-4 flex flex-wrap gap-2">
              {categories.map((category, index) => (
                <button
                  key={`${category.title}-${index}`}
                  type="button"
                  onClick={() => void loadBooks(index, 1)}
                  aria-pressed={index === categoryIndex}
                  className={`rounded-full border px-3 py-1.5 text-xs transition ${
                    index === categoryIndex
                      ? "border-accent bg-accent/10 text-accent"
                      : "border-border text-muted hover:border-accent hover:text-accent"
                  }`}
                >
                  {category.title || `分类 ${index + 1}`}
                </button>
              ))}
            </div>

            {activeCategory && (
              <p className="mb-3 text-xs text-muted">
                当前分类：{activeCategory.title || `分类 ${categoryIndex + 1}`} · 第 {page} 页
              </p>
            )}

            {error && (
              <div className="mb-4 rounded-xl border border-rose-500/30 bg-rose-500/10 px-4 py-3 text-xs text-rose-600 dark:text-rose-300">
                {error}
                <button
                  type="button"
                  onClick={() => void loadBooks(categoryIndex, page)}
                  className="ml-2 underline"
                >
                  重试
                </button>
              </div>
            )}

            {loading ? (
              <div className="flex items-center justify-center gap-2 py-16 text-muted">
                <Loader2 className="h-5 w-5 animate-spin" /> 正在加载作品…
              </div>
            ) : books.length === 0 ? (
              <p className="py-12 text-center text-sm text-muted">
                {error ? "该分类加载失败，可切换分类或稍后重试" : "该分类暂无作品"}
              </p>
            ) : (
              <>
                <div className="grid grid-cols-2 gap-4 sm:grid-cols-3 lg:grid-cols-5 xl:grid-cols-6">
                  {books.map((book) => {
                    const virtualId = onlineComicId(instanceId, book.id);
                    const inLibrary = libraryIds.has(virtualId);
                    const pending = pendingIds.has(virtualId);
                    const cover = book.coverUrl
                      ? apiPath(
                          `/api/sources/instances/${encodeURIComponent(instanceId)}/image?url=${encodeURIComponent(book.coverUrl)}`,
                        )
                      : "";
                    return (
                      <div
                        key={book.id}
                        className="group flex flex-col overflow-hidden rounded-xl border border-border bg-card transition hover:border-accent"
                      >
                        <Link href={`/online/${virtualId}`} className="block">
                          <div className="relative aspect-[3/4] overflow-hidden bg-muted/30">
                            {cover ? (
                              // eslint-disable-next-line @next/next/no-img-element
                              <img src={cover} alt={book.title} loading="lazy" className="h-full w-full object-cover" />
                            ) : (
                              <div className="flex h-full items-center justify-center">
                                <BookOpen className="h-10 w-10 text-muted" />
                              </div>
                            )}
                            <span className="absolute left-2 top-2 rounded-md bg-black/60 px-1.5 py-0.5 text-[10px] text-white">
                              {book.type === "novel" ? "小说" : "漫画"}
                            </span>
                          </div>
                          <div className="px-2.5 pt-2">
                            <p className="line-clamp-2 text-sm text-foreground group-hover:text-accent">{book.title}</p>
                            {book.author && <p className="mt-1 truncate text-xs text-muted">{book.author}</p>}
                          </div>
                        </Link>
                        <div className="mt-auto px-2.5 pb-2.5 pt-2">
                          <button
                            type="button"
                            disabled={pending}
                            onClick={() => void handleToggleLibrary(book)}
                            aria-pressed={inLibrary}
                            className={`inline-flex w-full items-center justify-center gap-1 rounded-lg border px-2 py-1.5 text-xs transition disabled:opacity-60 ${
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
                        </div>
                      </div>
                    );
                  })}
                </div>

                <div className="mt-6 flex items-center justify-center gap-2">
                  <button
                    type="button"
                    disabled={page <= 1 || loading}
                    onClick={() => void loadBooks(categoryIndex, page - 1)}
                    className="inline-flex items-center gap-1 rounded-lg border border-border px-3 py-1.5 text-xs text-muted disabled:opacity-40"
                  >
                    <ChevronLeft className="h-3.5 w-3.5" /> 上一页
                  </button>
                  <span className="text-xs text-muted">第 {page} 页</span>
                  <button
                    type="button"
                    disabled={loading}
                    onClick={() => void loadBooks(categoryIndex, page + 1)}
                    className="inline-flex items-center gap-1 rounded-lg border border-border px-3 py-1.5 text-xs text-muted disabled:opacity-40"
                  >
                    下一页 <ChevronRight className="h-3.5 w-3.5" />
                  </button>
                </div>
              </>
            )}
          </>
        )}
      </PageContent>
    </>
  );
}
