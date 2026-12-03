"use client";

import { useCallback, useEffect, useState } from "react";
import Link from "next/link";
import { BookOpen, Globe2, Loader2, Search, ShieldAlert } from "lucide-react";
import { PageContent, PageHeader } from "@/components/PageHeader";
import { useToast } from "@/components/Toast";
import { apiPath } from "@/lib/base-path";
import { onlineComicId } from "@/lib/online-id";
import { fetchSourceCatalog, searchSource, type SourceBook } from "@/api/sources";

type InstanceView = { id: string; name: string; provider: string; adult?: boolean };

export default function OnlineSourcesPage() {
  const toast = useToast();
  const [instances, setInstances] = useState<InstanceView[]>([]);
  const [instanceId, setInstanceId] = useState("");
  const [query, setQuery] = useState("");
  const [books, setBooks] = useState<SourceBook[]>([]);
  const [loading, setLoading] = useState(false);
  const [catalogLoading, setCatalogLoading] = useState(true);

  useEffect(() => {
    let cancelled = false;
    fetchSourceCatalog()
      .then((catalog) => {
        if (cancelled) return;
        const available = catalog.instances.filter((item) => item.enabled);
        setInstances(available);
        if (available.length > 0) setInstanceId(available[0].id);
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

  const handleSearch = useCallback(
    async (event?: React.FormEvent) => {
      event?.preventDefault();
      if (!instanceId || !query.trim()) return;
      setLoading(true);
      try {
        setBooks(await searchSource(instanceId, query.trim(), 1));
      } catch (error) {
        toast.error(error instanceof Error ? error.message : "搜索失败");
      } finally {
        setLoading(false);
      }
    },
    [instanceId, query, toast],
  );

  const selected = instances.find((item) => item.id === instanceId);

  return (
    <>
      <PageHeader title="在线书源" description="搜索在线书源并直接在原阅读器中阅读" />
      <PageContent>
        {catalogLoading ? (
          <div className="flex items-center justify-center gap-2 py-16 text-muted">
            <Loader2 className="h-5 w-5 animate-spin" /> 正在加载书源…
          </div>
        ) : instances.length === 0 ? (
          <div className="rounded-2xl border border-dashed border-border p-12 text-center">
            <Globe2 className="mx-auto mb-3 h-10 w-10 text-muted" />
            <p className="text-foreground">还没有可用的在线书源</p>
            <p className="mt-1 text-sm text-muted">
              请到 设置 → 在线书源 添加并启用一个书源实例
            </p>
            <Link
              href="/settings"
              className="mt-4 inline-flex rounded-xl bg-accent px-4 py-2 text-sm text-accent-foreground"
            >
              去设置
            </Link>
          </div>
        ) : (
          <>
            <form onSubmit={handleSearch} className="mb-6 flex flex-wrap gap-3">
              <select
                value={instanceId}
                onChange={(event) => setInstanceId(event.target.value)}
                className="rounded-xl border border-border bg-background px-3 py-2 text-sm text-foreground"
                aria-label="选择书源"
              >
                {instances.map((item) => (
                  <option key={item.id} value={item.id}>
                    {item.name}（{item.provider}）
                  </option>
                ))}
              </select>
              <input
                value={query}
                onChange={(event) => setQuery(event.target.value)}
                placeholder="搜索书名、作者…"
                className="min-w-[220px] flex-1 rounded-xl border border-border bg-background px-4 py-2 text-sm text-foreground"
              />
              <button
                type="submit"
                disabled={loading || !query.trim()}
                className="inline-flex items-center gap-2 rounded-xl bg-accent px-4 py-2 text-sm text-accent-foreground disabled:opacity-50"
              >
                {loading ? <Loader2 className="h-4 w-4 animate-spin" /> : <Search className="h-4 w-4" />}
                搜索
              </button>
            </form>

            {selected?.adult && (
              <div className="mb-4 flex items-center gap-2 rounded-xl border border-amber-500/30 bg-amber-500/10 p-3 text-sm text-amber-600">
                <ShieldAlert className="h-4 w-4" /> 该书源包含成人向内容，请自行确认浏览环境。
              </div>
            )}

            {books.length === 0 && !loading ? (
              <p className="py-12 text-center text-sm text-muted">
                输入关键词开始搜索在线书籍
              </p>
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
      </PageContent>
    </>
  );
}
