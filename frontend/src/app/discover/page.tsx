"use client";

import { useEffect, useMemo, useState } from "react";
import Link from "next/link";
import { ChevronRight, Compass, Globe2, Loader2, RefreshCw, ShieldAlert } from "lucide-react";
import { PageContent, PageHeader } from "@/components/PageHeader";
import { useToast } from "@/components/Toast";
import { UNGROUPED_FILTER, loadGroupPref, matchesGroupFilter, saveGroupPref } from "@/lib/source-group-pref";
import {
  fetchSourceCatalog,
  fetchSourceGroups,
  type SourceGroupInfo,
  type SourceInstance,
} from "@/api/sources";

function hostOf(baseUrl?: string): string {
  if (!baseUrl) return "";
  try {
    return new URL(baseUrl).host;
  } catch {
    return baseUrl;
  }
}

const CAPABILITY_LABELS: Record<string, string> = {
  search: "搜索",
  detail: "详情",
  manifest: "目录",
  content: "正文",
  explore: "发现",
  image: "图片代理",
};

/**
 * 发现首页：每个网站一张卡片，点进去才是该书源自己的发现页。
 * 早先这里会自动选中第一个书源并直接展示书籍，分类抓取失败时整页就空白了。
 */
export default function DiscoverPage() {
  const toast = useToast();
  const [instances, setInstances] = useState<SourceInstance[]>([]);
  const [groups, setGroups] = useState<SourceGroupInfo[]>([]);
  const [groupFilter, setGroupFilter] = useState(() => loadGroupPref("discover"));
  const [loading, setLoading] = useState(true);

  useEffect(() => {
    let cancelled = false;
    fetchSourceCatalog()
      .then((catalog) => {
        if (!cancelled) setInstances((catalog.instances || []).filter((item) => item.enabled));
      })
      .catch((error) => {
        if (!cancelled) toast.error(error instanceof Error ? error.message : "无法加载在线书源列表");
      })
      .finally(() => {
        if (!cancelled) setLoading(false);
      });
    fetchSourceGroups()
      .then((result) => {
        if (!cancelled) setGroups(result.groups || []);
      })
      .catch(() => {
        // 分组只是筛选便利，取不到时按“全部分组”展示即可。
      });
    return () => {
      cancelled = true;
    };
  }, [toast]);

  // 「未分组」用哨兵值表示：空串是「不过滤」，两者不能混为一谈。
  const visible = useMemo(
    () => instances.filter((item) => matchesGroupFilter(item.group, groupFilter)),
    [instances, groupFilter],
  );

  const ungroupedCount = useMemo(
    () => instances.filter((item) => !(item.group || "").trim()).length,
    [instances],
  );

  const { withExplore, withoutExplore } = useMemo(() => {
    const supported: SourceInstance[] = [];
    const unsupported: SourceInstance[] = [];
    for (const instance of visible) {
      if ((instance.capabilities || []).includes("explore")) supported.push(instance);
      else unsupported.push(instance);
    }
    return { withExplore: supported, withoutExplore: unsupported };
  }, [visible]);

  return (
    <>
      <PageHeader title="发现" description="选择一个网站，进入它自己的分类榜单" />
      <PageContent>
        {loading ? (
          <div className="flex items-center justify-center gap-2 py-16 text-muted">
            <Loader2 className="h-5 w-5 animate-spin" /> 正在加载书源…
          </div>
        ) : instances.length === 0 ? (
          <div className="rounded-2xl border border-dashed border-border p-12 text-center">
            <Compass className="mx-auto mb-3 h-10 w-10 text-muted" />
            <p className="text-foreground">还没有可用的在线书源</p>
            <p className="mt-1 text-sm text-muted">请到 设置 → 在线书源 添加并启用书源后再来发现。</p>
            <Link
              href="/settings"
              className="mt-4 inline-flex rounded-xl bg-accent px-4 py-2 text-sm text-accent-foreground"
            >
              去配置书源
            </Link>
          </div>
        ) : (
          <div className="space-y-6">
            <div className="flex flex-wrap items-center gap-2">
              <span className="text-xs text-muted">分组</span>
              <select
                value={groupFilter}
                onChange={(event) => {
                  const next = event.target.value;
                  setGroupFilter(next);
                  saveGroupPref("discover", next);
                }}
                aria-label="按分组筛选网站"
                className="h-9 min-w-[7.5rem] rounded-xl border border-border bg-background px-3 text-sm text-foreground outline-none focus:border-accent"
              >
                <option value="">全部分组（{instances.length}）</option>
                <option value={UNGROUPED_FILTER}>未分组（{ungroupedCount}）</option>
                {groups.map((group) => (
                  <option key={group.name} value={group.name}>
                    {group.name}（{group.count}）
                  </option>
                ))}
                {groups.length === 0 && (
                  <option value="" disabled>
                    还没有分组，去设置里建
                  </option>
                )}
              </select>
              <span className="text-[11px] text-muted">搜索页和这里各记各的</span>
              {groups.length === 0 && (
                <Link
                  href="/settings"
                  className="text-xs text-accent underline-offset-2 hover:underline"
                >
                  管理分组
                </Link>
              )}
            </div>

            {groupFilter && visible.length === 0 && (
              <p className="rounded-xl border border-dashed border-border p-8 text-center text-sm text-muted">
                {groupFilter === UNGROUPED_FILTER
                  ? "所有书源都已分组，「未分组」里暂时没有网站。"
                  : `分组「${groupFilter}」里还没有启用的书源。`}
              </p>
            )}

            {withExplore.length > 0 && (
              <section>
                <h2 className="mb-3 text-sm font-semibold text-foreground">
                  可浏览发现的网站（{withExplore.length}）
                </h2>
                <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-3">
                  {withExplore.map((instance) => (
                    <Link
                      key={instance.id}
                      href={`/sources/discover/${instance.id}`}
                      className="group flex flex-col gap-3 rounded-xl border border-border bg-card p-4 transition hover:border-accent"
                    >
                      <div className="flex items-start gap-3">
                        <span className="flex h-10 w-10 shrink-0 items-center justify-center rounded-lg bg-background text-accent">
                          <Globe2 className="h-5 w-5" />
                        </span>
                        <div className="min-w-0 flex-1">
                          <p className="truncate text-sm font-medium text-foreground group-hover:text-accent">
                            {instance.name}
                          </p>
                          <p className="mt-0.5 truncate text-xs text-muted">{hostOf(instance.baseUrl)}</p>
                        </div>
                        {instance.adult && (
                          <span className="inline-flex shrink-0 items-center gap-1 rounded bg-rose-500/10 px-1.5 py-0.5 text-[10px] text-rose-600 dark:text-rose-300">
                            <ShieldAlert className="h-3 w-3" /> 成人
                          </span>
                        )}
                      </div>
                      <div className="flex flex-wrap gap-1.5">
                        {(instance.capabilities || []).slice(0, 4).map((capability) => (
                          <span
                            key={capability}
                            className="rounded border border-border/60 px-1.5 py-0.5 text-[11px] text-muted"
                          >
                            {CAPABILITY_LABELS[capability] || capability}
                          </span>
                        ))}
                      </div>
                      <span className="mt-auto inline-flex items-center gap-1 text-xs text-accent">
                        进入发现页 <ChevronRight className="h-3.5 w-3.5" />
                      </span>
                    </Link>
                  ))}
                </div>
              </section>
            )}

            {withoutExplore.length > 0 && (
              <section>
                <h2 className="mb-3 text-sm font-semibold text-foreground">
                  未配置发现规则的网站（{withoutExplore.length}）
                </h2>
                <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-3">
                  {withoutExplore.map((instance) => (
                    <div key={instance.id} className="rounded-xl border border-border/60 bg-card/50 p-4">
                      <div className="flex items-start gap-3">
                        <span className="flex h-10 w-10 shrink-0 items-center justify-center rounded-lg bg-background text-muted">
                          <RefreshCw className="h-5 w-5" />
                        </span>
                        <div className="min-w-0 flex-1">
                          <p className="truncate text-sm text-foreground">{instance.name}</p>
                          <p className="mt-0.5 truncate text-xs text-muted">{hostOf(instance.baseUrl)}</p>
                          <p className="mt-2 text-xs leading-5 text-muted/80">
                            书源 JSON 中没有 exploreUrl，只能搜索；可到设置里换用带发现规则的书源。
                          </p>
                        </div>
                      </div>
                    </div>
                  ))}
                </div>
              </section>
            )}
          </div>
        )}
      </PageContent>
    </>
  );
}
