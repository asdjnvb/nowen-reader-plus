"use client";

import { useCallback, useEffect, useState } from "react";
import Link from "next/link";
import { BookOpen, Compass, Globe2, Loader2 } from "lucide-react";
import { PageContent, PageHeader } from "@/components/PageHeader";
import { useToast } from "@/components/Toast";
import { apiPath } from "@/lib/base-path";
import { onlineComicId } from "@/lib/online-id";
import {
  exploreSource,
  fetchExploreCategories,
  fetchSourceCatalog,
  type ExploreCategory,
  type SourceBook,
  type SourceInstance,
} from "@/api/sources";

export default function DiscoverPage() {
  const toast = useToast();
  const [instances, setInstances] = useState<SourceInstance[]>([]);
  const [instanceId, setInstanceId] = useState("");
  const [categories, setCategories] = useState<ExploreCategory[]>([]);
  const [categoryIndex, setCategoryIndex] = useState(0);
  const [books, setBooks] = useState<SourceBook[]>([]);
  const [loadingCategories, setLoadingCategories] = useState(true);
  const [loadingBooks, setLoadingBooks] = useState(false);

  useEffect(() => {
    let cancelled = false;
    fetchSourceCatalog()
      .then((catalog) => {
        if (cancelled) return;
        const available = (catalog.instances || []).filter(
          (item) => item.enabled && (item.capabilities || []).includes("explore"),
        );
        setInstances(available);
        if (available.length > 0) setInstanceId(available[0].id);
      })
      .catch(() => {
        if (!cancelled) toast.error("无法加载在线书源列表");
      })
      .finally(() => {
        if (!cancelled) setLoadingCategories(false);
      });
    return () => {
      cancelled = true;
    };
  }, [toast]);

  const loadCategories = useCallback(
    async (id: string) => {
      if (!id) return;
      setLoadingCategories(true);
      try {
        const list = await fetchExploreCategories(id);
        setCategories(list);
        setCategoryIndex(0);
        setBooks([]);
      } catch (error) {
        setCategories([]);
        toast.error(error instanceof Error ? error.message : "加载发现分类失败");
      } finally {
        setLoadingCategories(false);
      }
    },
    [toast],
  );

  useEffect(() => {
    if (instanceId) void loadCategories(instanceId);
  }, [instanceId, loadCategories]);

  useEffect(() => {
    if (!instanceId || categories.length === 0) return;
    let cancelled = false;
    setLoadingBooks(true);
    exploreSource(instanceId, categoryIndex, 1)
      .then((list) => {
        if (!cancelled) setBooks(list);
      })
      .catch((error) => {
        if (!cancelled) {
          setBooks([]);
          toast.error(error instanceof Error ? error.message : "加载书籍失败");
        }
      })
      .finally(() => {
        if (!cancelled) setLoadingBooks(false);
      });
    return () => {
      cancelled = true;
    };
  }, [instanceId, categoryIndex, categories.length, toast]);

  const selected = instances.find((item) => item.id === instanceId);

  return (
    <>
      <PageHeader title="发现" description="按书源的榜单与分类浏览在线作品" />
      <PageContent>
        {loadingCategories && instances.length === 0 ? (
          <div className="flex items-center justify-center gap-2 py-16 text-muted">
            <Loader2 className="h-5 w-5 animate-spin" /> 正在加载书源…
          </div>
        ) : instances.length === 0 ? (
          <div className="rounded-2xl border border-dashed border-border p-12 text-center">
            <Compass className="mx-auto mb-3 h-10 w-10 text-muted" />
            <p className="text-foreground">还没有支持「发现」的书源</p>
            <p className="mt-1 text-sm text-muted">
              在书源中设置 exploreUrl（发现地址）后，即可在此按分类浏览。
            </p>
            <Link
              href="/settings"
              className="mt-4 inline-flex rounded-xl bg-accent px-4 py-2 text-sm text-accent-foreground"
            >
              去配置书源
            </Link>
          </div>
        ) : (
          <>
            <div className="mb-5 flex flex-wrap items-center gap-3">
              <select
                value={instanceId}
                onChange={(event) => setInstanceId(event.target.value)}
                className="rounded-xl border border-border bg-background px-3 py-2 text-sm text-foreground"
                aria-label="选择书源"
              >
                {instances.map((item) => (
                  <option key={item.id} value={item.id}>
                    {item.name}
                  </option>
                ))}
              </select>
              {selected?.adult && (
                <span className="rounded-lg border border-amber-500/30 bg-amber-500/10 px-3 py-1.5 text-xs text-amber-600">
                  成人向书源
                </span>
              )}
            </div>

            {loadingCategories ? (
              <div className="flex items-center justify-center gap-2 py-12 text-muted">
                <Loader2 className="h-5 w-5 animate-spin" /> 正在加载分类…
              </div>
            ) : categories.length === 0 ? (
              <p className="py-12 text-center text-sm text-muted">该书源没有配置发现分类</p>
            ) : (
              <>
                <div className="mb-6 flex flex-wrap gap-2">
                  {categories.map((category, index) => (
                    <button
                      key={`${category.title}-${index}`}
                      type="button"
                      onClick={() => setCategoryIndex(index)}
                      className={`rounded-full border px-4 py-1.5 text-sm transition-colors ${
                        index === categoryIndex
                          ? "border-accent bg-accent/10 text-accent"
                          : "border-border text-muted hover:text-foreground"
                      }`}
                    >
                      {category.title || `分类 ${index + 1}`}
                    </button>
                  ))}
                </div>

                {loadingBooks ? (
                  <div className="flex items-center justify-center gap-2 py-12 text-muted">
                    <Loader2 className="h-5 w-5 animate-spin" /> 正在加载书籍…
                  </div>
                ) : books.length === 0 ? (
                  <div className="rounded-xl border border-dashed border-border p-10 text-center">
                    <Globe2 className="mx-auto mb-2 h-8 w-8 text-muted" />
                    <p className="text-sm text-muted">该分类暂时没有书籍</p>
                  </div>
                ) : (
                  <div className="grid grid-cols-2 gap-4 sm:grid-cols-3 lg:grid-cols-5 xl:grid-cols-6">
                    {books.map((book) => {
                      const virtualId = onlineComicId(instanceId, book.id);
                      const href = book.type === "novel" ? `/novel/${virtualId}` : `/reader/${virtualId}`;
                      const cover = book.coverUrl
                        ? apiPath(
                            `/api/sources/instances/${encodeURIComponent(instanceId)}/image?url=${encodeURIComponent(book.coverUrl)}`,
                          )
                        : "";
                      return (
                        <Link
                          key={`${instanceId}:${book.id}`}
                          href={href}
                          className="group overflow-hidden rounded-xl border border-border bg-card transition hover:border-accent"
                        >
                          <div className="relative aspect-[3/4] overflow-hidden bg-muted/30">
                            {cover ? (
                              // eslint-disable-next-line @next/next/no-img-element
                              <img
                                src={cover}
                                alt={book.title}
                                loading="lazy"
                                className="h-full w-full object-cover"
                              />
                            ) : (
                              <BookOpen className="m-auto h-10 w-10 text-muted" />
                            )}
                            <span className="absolute left-2 top-2 rounded-md bg-black/60 px-1.5 py-0.5 text-[10px] text-white">
                              {book.type === "novel" ? "小说" : "漫画"}
                            </span>
                          </div>
                          <div className="p-2.5">
                            <p className="line-clamp-2 text-sm text-foreground group-hover:text-accent">
                              {book.title}
                            </p>
                            {book.author && (
                              <p className="mt-1 truncate text-xs text-muted">{book.author}</p>
                            )}
                          </div>
                        </Link>
                      );
                    })}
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
