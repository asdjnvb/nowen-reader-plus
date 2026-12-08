"use client";

import { useState, useEffect } from "react";
import { apiPath } from "@/lib/base-path";

interface SiteSettings {
  siteName: string;
  siteIcon: string;
  scraperEnabled: boolean;
  adultSourcesEnabled: boolean;
  /** 被站点关闭的刮削数据源 ID 列表；空数组表示全部可用。 */
  metadataDisabledSources: string[];
  /** 站点代理地址（密码已掩码）与「地址是否合法可用」。 */
  metadataProxy: string;
  metadataProxyEffective: boolean;
  /** 刮削链路是否默认走代理；为 false 时面板上的「本次走代理」才有意义。 */
  metadataProxyEnabled: boolean;
  iconVersion: number;
  /** 阅读页压缩的站点级总开关与默认值。 */
  pageCompressEnabled: boolean;
  /** 是否允许第三方客户端（?client=1）主动请求压缩，独立于网页总开关。 */
  pageCompressClientEnabled: boolean;
  pageCompressThresholdKB: number;
  pageCompressMaxWidth: number;
  /** 站点默认目标体积（KB），0 表示站点未启用目标体积模式。 */
  pageCompressTargetKB: number;
}

// 模块级图标版本号：仅在会话初始化或站点设置失效时更新，避免重渲染反复请求图标
let iconVersion = Date.now();

const defaultSettings: SiteSettings = {
  siteName: "NowenReader",
  siteIcon: "",
  scraperEnabled: false,
  adultSourcesEnabled: false,
  metadataDisabledSources: [],
  metadataProxy: "",
  metadataProxyEffective: false,
  metadataProxyEnabled: true,
  iconVersion,
  pageCompressEnabled: true,
  pageCompressClientEnabled: false,
  pageCompressThresholdKB: 1024,
  pageCompressMaxWidth: 1600,
  pageCompressTargetKB: 0,
};

// 模块级缓存，避免每个组件都重复请求
let cachedSettings: SiteSettings | null = null;
let fetchPromise: Promise<SiteSettings> | null = null;
const listeners = new Set<(settings: SiteSettings) => void>();

async function fetchSiteSettings(): Promise<SiteSettings> {
  const version = iconVersion;
  try {
    const res = await fetch(apiPath("/api/site-settings"));
    if (!res.ok) return { ...defaultSettings, iconVersion: version };
    const data = await res.json();
    return {
      siteName: data.siteName || "NowenReader",
      siteIcon: data.siteIcon || "",
      scraperEnabled: data.scraperEnabled ?? false,
      adultSourcesEnabled: data.adultSourcesEnabled ?? false,
      metadataDisabledSources: Array.isArray(data.metadataDisabledSources) ? data.metadataDisabledSources : [],
      metadataProxy: data.metadataProxy || "",
      // 接口回传的是掩码后的地址字符串，空串表示「没有可用代理」。
      metadataProxyEffective: Boolean(data.metadataProxyEffective),
      metadataProxyEnabled: data.metadataProxyEnabled ?? true,
      iconVersion: version,
      pageCompressEnabled: data.pageCompressEnabled ?? true,
      pageCompressClientEnabled: data.pageCompressClientEnabled ?? false,
      pageCompressThresholdKB: data.pageCompressThresholdKB || 1024,
      pageCompressMaxWidth: data.pageCompressMaxWidth || 1600,
      pageCompressTargetKB: data.pageCompressTargetKB || 0,
    };
  } catch {
    return { ...defaultSettings, iconVersion: version };
  }
}

function loadSiteSettings(): Promise<SiteSettings> {
  if (!fetchPromise) {
    const requestVersion = iconVersion;
    const pending = fetchSiteSettings().then((s) => {
      if (requestVersion === iconVersion) {
        cachedSettings = s;
      }
      if (fetchPromise === pending) {
        fetchPromise = null;
      }
      return s;
    });
    fetchPromise = pending;
  }
  return fetchPromise;
}

/**
 * 获取站点设置的 hook，主要用于获取 scraperEnabled 等全局开关状态。
 * 使用模块级缓存，多个组件共享同一份数据。
 * 同时自动同步浏览器 favicon 为用户上传的站点图标。
 */
export function useSiteSettings(): SiteSettings {
  const [settings, setSettings] = useState<SiteSettings>(
    () => cachedSettings || { ...defaultSettings, iconVersion }
  );

  useEffect(() => {
    let cancelled = false;
    listeners.add(setSettings);
    if (cachedSettings) {
      setSettings(cachedSettings);
    } else {
      loadSiteSettings().then((s) => {
        if (!cancelled && s.iconVersion === iconVersion) {
          setSettings(s);
        }
      });
    }
    return () => {
      cancelled = true;
      listeners.delete(setSettings);
    };
  }, []);

  // 同步浏览器 favicon
  useEffect(() => {
    const link = document.querySelector("link[rel~='icon']") as HTMLLinkElement;
    if (!link) return;

    if (settings.siteIcon) {
      link.href = apiPath(`/api/site-settings/icon?t=${settings.iconVersion}`);
    } else {
      link.href = "./icons/icon-192.png";
    }
  }, [settings.siteIcon, settings.iconVersion]);

  return settings;
}

/**
 * 使缓存失效，下次调用 useSiteSettings 时会重新请求，并刷新图标版本号。
 */
export function invalidateSiteSettings() {
  cachedSettings = null;
  fetchPromise = null;
  iconVersion = Math.max(iconVersion + 1, Date.now());
  const version = iconVersion;
  if (listeners.size > 0) {
    loadSiteSettings().then((s) => {
      if (version === iconVersion) {
        listeners.forEach((listener) => listener(s));
      }
    });
  }
}
