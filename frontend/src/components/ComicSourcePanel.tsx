"use client";

import { useCallback, useState } from "react";
import Link from "next/link";
import { BookOpen, ExternalLink, Loader2, Plus, RefreshCw, Search, ShieldAlert } from "lucide-react";

import { apiPath } from "@/lib/base-path";
import { onlineComicId } from "@/lib/online-id";
import {
  createSourceInstance,
  searchSource,
  setSourceEnabled,
  type SourceBook,
  type SourceDescriptor,
  type SourceInstance,
} from "@/api/sources";
import { useToast } from "@/components/Toast";

/**
 * 内置漫画源（哔咔 / 禁漫）的独立管理页。
 *
 * 这两个源和 Legado 文字源不是一回事：没有书源 JSON、没有站点地址、也不需要
 * 分组和批量校验，混在「书源列表」里既挤又容易误操作，所以单独一页。
 */

interface SearchState {
  query: string;
  busy: boolean;
  error: string;
  results: SourceBook[];
  done: boolean;
}

interface ComicSourcePanelProps {
  /** 全部已注册的 provider（含 legado，这里只取内置漫画源）。 */
  providers: SourceDescriptor[];
  /** 全部书源实例（含 Legado，这里只取漫画源那部分）。 */
  instances: SourceInstance[];
  /** 站点是否开启「启用成人向刮削源」；关掉时这两个源会被服务端拒绝。 */
  adultEnabled: boolean;
  /** 添加实例或启停之后让父组件重新拉一遍列表。 */
  onRefresh: () => Promise<void> | void;
}

/** 内置漫画源没有地址可填，账号与线路都在站点设置里。 */
const ACCOUNT_TIP: Record<string, string> = {
  bika: "账号在「元数据与翻译 → 哔咔」里配置，线路自动在官方/中转之间切换。",
  jm: "无需账号，游客即可搜索取图；线路与图床域名由服务端自动轮询。",
};

function Switch({
  checked,
  busy,
  label,
  onChange,
}: {
  checked: boolean;
  busy: boolean;
  label: string;
  onChange: () => void;
}) {
  return (
    <button
      type="button"
      role="switch"
      aria-label={label}
      aria-checked={checked}
      disabled={busy}
      onClick={onChange}
      className={`relative h-6 w-11 shrink-0 rounded-full transition-colors ${
        checked ? "bg-accent" : "bg-muted/40"
      } disabled:opacity-50`}
    >
      <span
        className={`absolute left-0.5 top-0.5 flex h-5 w-5 items-center justify-center rounded-full bg-white transition-transform ${
          checked ? "translate-x-5" : "translate-x-0"
        }`}
      >
        {busy && <Loader2 className="h-3 w-3 animate-spin text-muted" />}
      </span>
    </button>
  );
}

/** 搜索结果卡片：封面走服务端图床代理，否则会被防盗链挡住。 */
function ComicResultCard({ instanceId, book }: { instanceId: string; book: SourceBook }) {
  const [broken, setBroken] = useState(false);
  const virtualId = onlineComicId(instanceId, book.id);
  const cover = book.coverUrl
    ? apiPath(
        `/api/sources/instances/${encodeURIComponent(instanceId)}/image?url=${encodeURIComponent(book.coverUrl)}`,
      )
    : "";

  return (
    <Link
      href={`/online/${virtualId}`}
      className="group flex flex-col overflow-hidden rounded-lg border border-border bg-card transition-colors hover:border-accent"
    >
      <div className="relative aspect-[3/4] overflow-hidden bg-muted/30">
        {cover && !broken ? (
          // eslint-disable-next-line @next/next/no-img-element
          <img
            src={cover}
            alt={book.title}
            loading="lazy"
            onError={() => setBroken(true)}
            className="h-full w-full object-cover"
          />
        ) : (
          <div className="flex h-full items-center justify-center">
            <BookOpen className="h-8 w-8 text-muted" />
          </div>
        )}
        <span className="absolute left-1.5 top-1.5 rounded bg-black/60 px-1.5 py-0.5 text-[10px] text-white">漫画</span>
        {book.inLibrary && (
          <span className="absolute right-1.5 top-1.5 rounded bg-accent/90 px-1.5 py-0.5 text-[10px] text-accent-foreground">
            在书库
          </span>
        )}
      </div>
      <div className="p-2">
        <div className="line-clamp-2 text-xs font-medium leading-4 text-foreground">{book.title}</div>
        {book.author && <div className="mt-0.5 truncate text-[11px] text-muted">{book.author}</div>}
      </div>
    </Link>
  );
}

export function ComicSourcePanel({ providers, instances, adultEnabled, onRefresh }: ComicSourcePanelProps) {
  const toast = useToast();
  const [searches, setSearches] = useState<Record<string, SearchState>>({});
  const [drafts, setDrafts] = useState<Record<string, string>>({});
  const [togglingId, setTogglingId] = useState<string | null>(null);
  const [creatingProvider, setCreatingProvider] = useState<string | null>(null);

  /** 除 Legado 之外的都是内置源；目前就是哔咔与禁漫。 */
  const comicProviders = providers.filter((provider) => provider.id !== "legado");

  const addInstance = useCallback(
    async (provider: SourceDescriptor) => {
      setCreatingProvider(provider.id);
      try {
        await createSourceInstance({
          provider: provider.id,
          name: provider.name.replace(/（.*?）/g, ""),
          baseUrl: "",
          enabled: true,
          adult: Boolean(provider.adult),
          group: "内置源",
          options: {},
        });
        toast.success(`已添加「${provider.name}」`);
        await onRefresh();
      } catch (err) {
        toast.error(err instanceof Error ? err.message : "添加失败");
      } finally {
        setCreatingProvider(null);
      }
    },
    [onRefresh, toast],
  );

  const toggle = useCallback(
    async (instance: SourceInstance) => {
      setTogglingId(instance.id);
      try {
        await setSourceEnabled(instance.id, !instance.enabled);
        toast.success(`「${instance.name}」已${instance.enabled ? "停用" : "启用"}`);
        await onRefresh();
      } catch (err) {
        toast.error(err instanceof Error ? err.message : "操作失败");
      } finally {
        setTogglingId(null);
      }
    },
    [onRefresh, toast],
  );

  const runSearch = useCallback(async (instance: SourceInstance, keyword: string) => {
    const query = keyword.trim();
    if (!query) return;
    setSearches((prev) => ({
      ...prev,
      [instance.id]: { query, busy: true, error: "", results: [], done: false },
    }));
    try {
      // 内置源走跨境线路，禁漫一次搜索动辄几十秒，默认 30s 会被前端自己掐断。
      const books = await searchSource(instance.id, query, 1, 120000);
      setSearches((prev) => ({
        ...prev,
        [instance.id]: { query, busy: false, error: "", results: books, done: true },
      }));
    } catch (err) {
      setSearches((prev) => ({
        ...prev,
        [instance.id]: {
          query,
          busy: false,
          error: err instanceof Error ? err.message : "搜索失败",
          results: [],
          done: true,
        },
      }));
    }
  }, []);

  return (
    <div className="space-y-4">
      <p className="rounded-lg border border-border bg-card px-4 py-3 text-xs leading-5 text-muted">
        哔咔与禁漫是内置的在线阅读源，直接搜索就能进漫画阅读器，不占用「书源列表」，也不需要分组和批量校验。
        需要长期保存的漫画可以用详情页的「导入书库」下载到本地。
      </p>

      {!adultEnabled && (
        <div className="flex items-start gap-2 rounded-lg border border-amber-500/30 bg-amber-500/10 p-3 text-xs leading-5 text-amber-700 dark:text-amber-300">
          <ShieldAlert className="mt-0.5 h-4 w-4 shrink-0" />
          <span>
            站点未开启「启用成人向刮削源」，内置漫画源现在会被服务端拒绝。请到
            <Link href="/settings?tab=metadata" className="mx-1 underline underline-offset-2">
              元数据与翻译
            </Link>
            里打开该开关。
          </span>
        </div>
      )}

      {comicProviders.length === 0 && (
        <div className="rounded-lg border border-dashed border-border px-6 py-12 text-center">
          <BookOpen className="mx-auto h-8 w-8 text-muted" />
          <p className="mt-3 text-sm text-foreground">没有可用的内置漫画源</p>
          <p className="mt-1 text-xs text-muted">服务端未注册 bika / jm 适配器，请检查后端版本。</p>
        </div>
      )}

      {comicProviders.map((provider) => {
        const list = instances.filter((instance) => instance.provider === provider.id);
        return (
          <section key={provider.id} className="rounded-lg border border-border bg-card p-4 sm:p-5">
            <div className="flex flex-wrap items-start justify-between gap-3">
              <div className="flex min-w-0 items-start gap-3">
                <span className="mt-0.5 flex h-9 w-9 shrink-0 items-center justify-center rounded-lg bg-accent/10 text-accent">
                  <BookOpen className="h-4 w-4" />
                </span>
                <div className="min-w-0">
                  <div className="flex flex-wrap items-center gap-2">
                    <h3 className="text-sm font-semibold text-foreground">{provider.name}</h3>
                    {provider.adult && (
                      <span className="rounded bg-amber-500/10 px-1.5 py-0.5 text-[10px] text-amber-700 dark:text-amber-300">
                        成人向
                      </span>
                    )}
                    {list.some((instance) => instance.enabled) ? (
                      <span className="rounded bg-emerald-500/10 px-1.5 py-0.5 text-[10px] text-emerald-600 dark:text-emerald-400">
                        可用
                      </span>
                    ) : (
                      <span className="rounded bg-muted/20 px-1.5 py-0.5 text-[10px] text-muted">未启用</span>
                    )}
                  </div>
                  <p className="mt-1 text-[11px] leading-5 text-muted">
                    <span className="font-mono">{provider.id}</span> · v{provider.version} ·{" "}
                    {ACCOUNT_TIP[provider.id] || "内置在线阅读源。"}
                  </p>
                </div>
              </div>
              {list.length === 0 && (
                <button
                  type="button"
                  disabled={creatingProvider === provider.id}
                  onClick={() => void addInstance(provider)}
                  className="inline-flex min-h-9 items-center gap-2 rounded-lg bg-accent px-3 text-xs font-medium text-white transition-colors hover:bg-accent/90 disabled:opacity-40"
                >
                  {creatingProvider === provider.id ? (
                    <Loader2 className="h-4 w-4 animate-spin" />
                  ) : (
                    <Plus className="h-4 w-4" />
                  )}
                  添加
                </button>
              )}
            </div>

            {list.length === 0 && (
              <p className="mt-3 rounded-lg border border-dashed border-border px-3 py-3 text-[11px] leading-5 text-muted">
                还没有添加这个源。点右上角「添加」即可，地址与账号都在站点设置里，无需填写任何 JSON。
              </p>
            )}

            {list.map((instance) => {
              const state = searches[instance.id];
              const draft = drafts[instance.id] ?? "";
              return (
                <div key={instance.id} className="mt-4 rounded-lg border border-border/70 bg-background p-3">
                  <div className="flex flex-wrap items-center justify-between gap-3">
                    <div className="min-w-0">
                      <div className="text-sm font-medium text-foreground">{instance.name}</div>
                      <div className="mt-0.5 truncate font-mono text-[11px] text-muted">
                        {instance.baseUrl || "线路自动选择"}
                      </div>
                    </div>
                    <div className="flex items-center gap-2">
                      <span className="text-[11px] text-muted">{instance.enabled ? "已启用" : "已停用"}</span>
                      <Switch
                        checked={instance.enabled}
                        busy={togglingId === instance.id}
                        label={`启用 ${instance.name}`}
                        onChange={() => void toggle(instance)}
                      />
                    </div>
                  </div>

                  <form
                    className="mt-3 flex gap-2"
                    onSubmit={(event) => {
                      event.preventDefault();
                      void runSearch(instance, draft);
                    }}
                  >
                    <input
                      value={draft}
                      onChange={(event) =>
                        setDrafts((prev) => ({ ...prev, [instance.id]: event.target.value }))
                      }
                      placeholder="搜索一部漫画试读，例如：少女"
                      aria-label={`搜索 ${instance.name}`}
                      className="h-10 min-w-0 flex-1 rounded-lg border border-border bg-card px-3 text-sm text-foreground outline-none focus:border-accent"
                    />
                    <button
                      type="submit"
                      disabled={Boolean(state?.busy) || !draft.trim() || !instance.enabled}
                      className="inline-flex min-h-10 shrink-0 items-center gap-2 rounded-lg bg-accent px-4 text-sm font-medium text-white transition-colors hover:bg-accent/90 disabled:opacity-40"
                    >
                      {state?.busy ? (
                        <Loader2 className="h-4 w-4 animate-spin" />
                      ) : (
                        <Search className="h-4 w-4" />
                      )}
                      搜索
                    </button>
                  </form>

                  {!instance.enabled && (
                    <p className="mt-2 text-[11px] text-muted">源已停用，启用后才能搜索。</p>
                  )}

                  {state?.busy && (
                    <p className="mt-3 flex items-center gap-2 text-xs text-muted">
                      <RefreshCw className="h-3.5 w-3.5 animate-spin" />
                      正在搜索「{state.query}」… 内置源走跨境线路，通常要几秒到几十秒
                    </p>
                  )}

                  {state && !state.busy && state.error && (
                    <p className="mt-3 rounded-lg border border-rose-500/30 bg-rose-500/5 px-3 py-2 text-xs leading-5 text-rose-600 dark:text-rose-400">
                      搜索失败：{state.error}
                    </p>
                  )}

                  {state && !state.busy && !state.error && state.results.length === 0 && (
                    <p className="mt-3 text-xs text-muted">没有搜到「{state.query}」的结果。</p>
                  )}

                  {state && !state.busy && state.results.length > 0 && (
                    <>
                      <div className="mt-3 flex flex-wrap items-center justify-between gap-2 text-[11px] text-muted">
                        <span>
                          「{state.query}」共 {state.results.length} 条，点封面进详情
                        </span>
                        <Link
                          href="/sources"
                          className="inline-flex items-center gap-1 text-accent hover:underline"
                        >
                          去在线搜索页按名字搜
                          <ExternalLink className="h-3 w-3" />
                        </Link>
                      </div>
                      <div className="mt-2 grid grid-cols-3 gap-3 sm:grid-cols-4 lg:grid-cols-6">
                        {state.results.map((book) => (
                          <ComicResultCard key={book.id} instanceId={instance.id} book={book} />
                        ))}
                      </div>
                    </>
                  )}
                </div>
              );
            })}
          </section>
        );
      })}
    </div>
  );
}

export default ComicSourcePanel;
