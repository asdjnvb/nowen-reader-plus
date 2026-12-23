"use client";

import { useState, useEffect, useMemo } from "react";
import { apiPath } from "@/lib/base-path";
import { useSiteSettings } from "@/hooks/useSiteSettings";

export interface MetadataProviderOption {
  id: string;
  displayName: string;
  contentType: string; // "comic" | "novel" | "both"
  enabled: boolean;
  adult: boolean;
}

const SOURCE_ICONS: Record<string, string> = {
  anilist: "🅰",
  anilist_novel: "🅰",
  bangumi: "🅱",
  bangumi_novel: "🅱",
  mangadex: "📖",
  mangaupdates: "📋",
  kitsu: "🦊",
  googlebooks: "📚",
  bika: "18+",
  jm: "18+",
};

export function metadataSourceIcon(id: string, adult = false): string {
  return SOURCE_ICONS[id] || (adult ? "18+" : "🌐");
}

/**
 * 刮削数据源统一入口：以 /api/metadata/providers 为准，
 * 该接口已叠加「元数据与翻译」里的逐源启停、成人源总开关与凭据状态。
 * 站点设置变化后自动重新拉取，避免各面板各自维护写死的源列表。
 */
export function useMetadataProviders() {
  const { scraperEnabled, adultSourcesEnabled, metadataDisabledSources } = useSiteSettings();
  const [providers, setProviders] = useState<MetadataProviderOption[]>([]);
  const [loading, setLoading] = useState(true);

  useEffect(() => {
    let cancelled = false;
    setLoading(true);
    (async () => {
      try {
        const res = await fetch(apiPath("/api/metadata/providers"), { credentials: "include" });
        const data = res.ok ? await res.json() : null;
        if (!cancelled) setProviders(Array.isArray(data?.providers) ? data.providers : []);
      } catch {
        if (!cancelled) setProviders([]);
      } finally {
        if (!cancelled) setLoading(false);
      }
    })();
    return () => {
      cancelled = true;
    };
  }, [scraperEnabled, adultSourcesEnabled, metadataDisabledSources]);

  const usableProviders = useMemo(
    () => providers.filter((p) => p.enabled && (!p.adult || adultSourcesEnabled)),
    [providers, adultSourcesEnabled]
  );

  return { providers, usableProviders, loading };
}
