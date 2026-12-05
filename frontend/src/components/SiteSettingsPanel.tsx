"use client";

import { useCallback, useEffect, useRef, useState } from "react";
import { useSearchParams } from "next/navigation";
import {
  AlertCircle,
  BookOpen,
  BookMarked,
  CheckCircle,
  Database,
  Globe,
  Image,
  ImageDown,
  ImagePlus,
  Languages,
  RefreshCw,
  Save,
  Trash2,
  Undo2,
} from "lucide-react";
import { useTranslation } from "@/lib/i18n";
import { invalidateSiteSettings } from "@/hooks/useSiteSettings";
import { apiPath } from "@/lib/base-path";
import { TranslationSettingsCard } from "@/components/TranslationSettingsCard";

interface SiteConfig {
  siteName: string;
  siteIcon: string;
  thumbnailWidth: number;
  thumbnailHeight: number;
  language: string;
  scraperEnabled: boolean;
  adultSourcesEnabled: boolean;
  localMetadataEnabled: boolean;
  ebookTypeAutoDetect: "off" | "comics" | "all";
  tagScript: "off" | "t2s" | "s2t";
  // 哔咔刮削源：密码只回传「是否已配置」，输入框留空表示不修改。
  bikaEmail: string;
  bikaPasswordSet: boolean;
  bikaApi: string;
  // 禁漫（JM）可选域名覆盖；留空使用内置域名轮询。
  jmApi: string;
  jmImage: string;
  // 阅读页画质压缩：总开关与站点级默认值。
  pageCompressEnabled: boolean;
  pageCompressThresholdKB: number;
  pageCompressMaxWidth: number;
  pageCompressQuality: number;
  /** 站点默认目标体积（KB），0 表示不启用目标体积模式。 */
  pageCompressTargetKB: number;
}

const DEFAULT_CONFIG: SiteConfig = {
  siteName: "NowenReader",
  siteIcon: "",
  thumbnailWidth: 400,
  thumbnailHeight: 560,
  language: "auto",
  scraperEnabled: true,
  adultSourcesEnabled: false,
  localMetadataEnabled: true,
  ebookTypeAutoDetect: "comics",
  tagScript: "off",
  bikaEmail: "",
  bikaPasswordSet: false,
  bikaApi: "",
  jmApi: "",
  jmImage: "",
  pageCompressEnabled: true,
  pageCompressThresholdKB: 1024,
  pageCompressMaxWidth: 1600,
  pageCompressQuality: 75,
  pageCompressTargetKB: 0,
};

function normalizeConfig(data: Partial<SiteConfig>): SiteConfig {
  return { ...DEFAULT_CONFIG, ...data };
}

export function SiteSettingsPanel() {
  const t = useTranslation();
  const searchParams = useSearchParams();
  const [config, setConfig] = useState<SiteConfig | null>(null);
  const [savedConfig, setSavedConfig] = useState<SiteConfig | null>(null);
  const [loading, setLoading] = useState(true);
  const [saving, setSaving] = useState(false);
  const [saved, setSaved] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [uploadingIcon, setUploadingIcon] = useState(false);
  const [iconMessage, setIconMessage] = useState<{ type: "ok" | "error"; text: string } | null>(null);
  const [converting, setConverting] = useState(false);
  // 哔咔密码只存在输入框里，保存成功后清空，不进入 config 状态。
  const [bikaPassword, setBikaPassword] = useState("");
  const [convertMessage, setConvertMessage] = useState<{ type: "ok" | "error"; text: string } | null>(null);
  const iconInputRef = useRef<HTMLInputElement>(null);
  const scraperRef = useRef<HTMLDivElement>(null);

  const loadConfig = useCallback(async () => {
    setLoading(true);
    setError(null);
    try {
      const res = await fetch(apiPath("/api/site-settings"), { credentials: "include" });
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      const next = normalizeConfig(await res.json());
      setConfig(next);
      setSavedConfig(next);
    } catch (err) {
      setError(err instanceof Error ? err.message : "加载站点设置失败");
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => {
    loadConfig();
  }, [loadConfig]);

  useEffect(() => {
    if (loading || searchParams.get("highlight") !== "scraperEnabled") return;
    const timer = window.setTimeout(() => {
      scraperRef.current?.scrollIntoView({ behavior: "smooth", block: "center" });
    }, 80);
    return () => window.clearTimeout(timer);
  }, [loading, searchParams]);

  const dirty = Boolean(config && savedConfig && JSON.stringify(config) !== JSON.stringify(savedConfig));

  useEffect(() => {
    if (!dirty) return;
    const warn = (event: BeforeUnloadEvent) => event.preventDefault();
    window.addEventListener("beforeunload", warn);
    return () => window.removeEventListener("beforeunload", warn);
  }, [dirty]);

  const update = <K extends keyof SiteConfig>(key: K, value: SiteConfig[K]) => {
    setConfig((current) => (current ? { ...current, [key]: value } : current));
    setSaved(false);
  };

  const handleSave = async () => {
    if (!config) return;
    setSaving(true);
    setError(null);
    try {
      const res = await fetch(apiPath("/api/site-settings"), {
        method: "PUT",
        credentials: "include",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          siteName: config.siteName.trim() || DEFAULT_CONFIG.siteName,
          thumbnailWidth: config.thumbnailWidth,
          thumbnailHeight: config.thumbnailHeight,
          language: config.language,
          scraperEnabled: config.scraperEnabled,
          adultSourcesEnabled: config.adultSourcesEnabled,
          localMetadataEnabled: config.localMetadataEnabled,
          ebookTypeAutoDetect: config.ebookTypeAutoDetect,
          tagScript: config.tagScript,
          bikaEmail: config.bikaEmail.trim(),
          bikaApi: config.bikaApi.trim(),
          jmApi: config.jmApi.trim(),
          jmImage: config.jmImage.trim(),
          pageCompressEnabled: config.pageCompressEnabled,
          pageCompressThresholdKB: config.pageCompressThresholdKB,
          pageCompressMaxWidth: config.pageCompressMaxWidth,
          pageCompressQuality: config.pageCompressQuality,
          pageCompressTargetKB: config.pageCompressTargetKB,
          // 留空表示不修改已保存的密码。
          ...(bikaPassword ? { bikaPassword } : {}),
        }),
      });
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      const next = {
        ...config,
        siteName: config.siteName.trim() || DEFAULT_CONFIG.siteName,
        bikaEmail: config.bikaEmail.trim(),
        bikaApi: config.bikaApi.trim(),
        jmApi: config.jmApi.trim(),
        jmImage: config.jmImage.trim(),
        bikaPasswordSet: config.bikaPasswordSet || bikaPassword !== "",
      };
      setConfig(next);
      setSavedConfig(next);
      setBikaPassword("");
      setSaved(true);
      invalidateSiteSettings();
      window.setTimeout(() => setSaved(false), 2000);
    } catch (err) {
      setError(err instanceof Error ? err.message : "保存失败");
    } finally {
      setSaving(false);
    }
  };

  const handleConvertExistingTags = async () => {
    if (!config || config.tagScript === "off") return;
    setConverting(true);
    setConvertMessage(null);
    try {
      const res = await fetch(apiPath("/api/tags/convert-script"), {
        method: "POST",
        credentials: "include",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ mode: config.tagScript }),
      });
      const data = await res.json().catch(() => ({}));
      if (!res.ok) throw new Error(data.error || `HTTP ${res.status}`);
      const renamed = Number(data.renamed || 0);
      const merged = Number(data.merged || 0);
      setConvertMessage({
        type: "ok",
        text:
          renamed === 0
            ? "没有需要转换的标签"
            : `已转换 ${renamed} 个标签${merged > 0 ? `，其中 ${merged} 个与已有标签合并` : ""}`,
      });
    } catch (err) {
      setConvertMessage({ type: "error", text: err instanceof Error ? err.message : "转换失败" });
    } finally {
      setConverting(false);
    }
  };

  const handleIconUpload = async (event: React.ChangeEvent<HTMLInputElement>) => {
    const file = event.target.files?.[0];
    if (!file) return;
    if (!["image/png", "image/jpeg", "image/webp"].includes(file.type)) {
      setIconMessage({ type: "error", text: "仅支持 PNG、JPG 和 WebP 图标" });
      return;
    }
    if (file.size > 2 * 1024 * 1024) {
      setIconMessage({ type: "error", text: "图标文件不能超过 2MB" });
      return;
    }

    setUploadingIcon(true);
    setIconMessage(null);
    try {
      const formData = new FormData();
      formData.append("file", file);
      const res = await fetch(apiPath("/api/site-settings/icon"), { method: "POST", body: formData });
      const data = await res.json().catch(() => ({}));
      if (!res.ok) throw new Error(data.error || "上传失败");
      const iconPath = data.iconPath || "custom";
      setConfig((current) => (current ? { ...current, siteIcon: iconPath } : current));
      setSavedConfig((current) => (current ? { ...current, siteIcon: iconPath } : current));
      setIconMessage({ type: "ok", text: "站点图标已更新并立即生效" });
      invalidateSiteSettings();
    } catch (err) {
      setIconMessage({ type: "error", text: err instanceof Error ? err.message : "上传失败" });
    } finally {
      setUploadingIcon(false);
      if (iconInputRef.current) iconInputRef.current.value = "";
    }
  };

  const handleIconDelete = async () => {
    setIconMessage(null);
    try {
      const res = await fetch(apiPath("/api/site-settings/icon"), { method: "DELETE" });
      if (!res.ok) throw new Error("恢复默认图标失败");
      setConfig((current) => (current ? { ...current, siteIcon: "" } : current));
      setSavedConfig((current) => (current ? { ...current, siteIcon: "" } : current));
      setIconMessage({ type: "ok", text: "已恢复默认图标并立即生效" });
      invalidateSiteSettings();
    } catch (err) {
      setIconMessage({ type: "error", text: err instanceof Error ? err.message : "操作失败" });
    }
  };

  if (loading) {
    return <div className="py-12 text-center text-sm text-muted">{t.common.loading}</div>;
  }

  if (!config) {
    return (
      <div className="rounded-lg border border-red-500/30 bg-red-500/5 p-6 text-center">
        <AlertCircle className="mx-auto h-8 w-8 text-red-500" />
        <h2 className="mt-3 text-sm font-semibold text-foreground">站点设置加载失败</h2>
        <p className="mt-1 text-xs text-muted">{error}</p>
        <button onClick={loadConfig} className="mt-4 inline-flex min-h-10 items-center gap-2 rounded-lg bg-accent px-4 text-sm font-medium text-white">
          <RefreshCw className="h-4 w-4" />
          重试
        </button>
      </div>
    );
  }

  return (
    <div className="max-w-2xl space-y-5">
      <div>
        <h2 className="text-base font-semibold text-foreground">站点配置</h2>
        <p className="mt-1 text-sm text-muted">管理所有用户共享的站点信息与内容处理默认值。</p>
      </div>

      {error && (
        <div className="flex items-center gap-2 rounded-lg border border-red-500/30 bg-red-500/5 px-4 py-3 text-sm text-red-500">
          <AlertCircle className="h-4 w-4" />
          {error}
        </div>
      )}

      <section id="site-identity" className="rounded-lg border border-border bg-card p-5">
        <div className="mb-4 flex items-center gap-2">
          <Globe className="h-4 w-4 text-accent" />
          <h3 className="text-sm font-semibold text-foreground">站点信息</h3>
        </div>
        <label className="block text-sm text-foreground" htmlFor="site-name">站点名称</label>
        <input id="site-name" value={config.siteName} onChange={(event) => update("siteName", event.target.value)} className="mt-2 h-10 w-full rounded-lg border border-border bg-background px-3 text-sm text-foreground outline-none focus:border-accent" />

        <div className="mt-5 border-t border-border pt-5">
          <div className="text-sm text-foreground">站点图标</div>
          <p className="mt-1 text-xs text-muted">PNG、JPG 或 WebP，最大 2MB。上传和恢复操作会立即生效。</p>
          <div className="mt-3 flex flex-wrap items-center gap-3">
            <div className="flex h-14 w-14 items-center justify-center overflow-hidden rounded-lg border border-border bg-background">
              {config.siteIcon ? <img src={apiPath("/api/site-settings/icon")} alt="当前站点图标" className="h-full w-full object-contain" /> : <BookMarked className="h-7 w-7 text-muted" />}
            </div>
            <input ref={iconInputRef} type="file" accept="image/png,image/jpeg,image/webp" onChange={handleIconUpload} className="hidden" />
            <button type="button" onClick={() => iconInputRef.current?.click()} disabled={uploadingIcon} className="inline-flex min-h-10 items-center gap-2 rounded-lg bg-accent/10 px-3 text-sm font-medium text-accent hover:bg-accent/20 disabled:opacity-50">
              {uploadingIcon ? <RefreshCw className="h-4 w-4 animate-spin" /> : <ImagePlus className="h-4 w-4" />}
              上传图标
            </button>
            {config.siteIcon && (
              <button type="button" onClick={handleIconDelete} className="inline-flex min-h-10 items-center gap-2 rounded-lg px-3 text-sm text-muted hover:bg-card-hover hover:text-foreground">
                <Trash2 className="h-4 w-4" />
                恢复默认
              </button>
            )}
          </div>
          {iconMessage && (
            <p className={`mt-3 flex items-center gap-2 text-xs ${iconMessage.type === "ok" ? "text-emerald-500" : "text-red-500"}`}>
              {iconMessage.type === "ok" ? <CheckCircle className="h-3.5 w-3.5" /> : <AlertCircle className="h-3.5 w-3.5" />}
              {iconMessage.text}
            </p>
          )}
        </div>
      </section>

      <section id="content-detection" className="rounded-lg border border-border bg-card p-5">
        <div className="mb-2 flex items-center gap-2">
          <BookOpen className="h-4 w-4 text-accent" />
          <h3 className="text-sm font-semibold text-foreground">内容识别</h3>
        </div>
        <p className="mb-4 text-xs leading-5 text-muted">决定 EPUB、MOBI 和 AZW3 文件如何区分漫画与小说。扫描目录本身统一在书库管理中维护。</p>
        <div className="space-y-2">
          {([
            ["comics", "仅漫画书库进行内容识别", "推荐。小说书库中的电子书始终按小说处理。"],
            ["off", "完全按书库类型区分", "不分析文件内容，速度最快且结果最可控。"],
            ["all", "所有电子书都进行内容识别", "兼容旧行为，但图文教材可能被判断为漫画。"],
          ] as const).map(([value, label, description]) => (
            <label key={value} className={`flex cursor-pointer gap-3 rounded-lg border p-3 ${config.ebookTypeAutoDetect === value ? "border-accent/50 bg-accent/5" : "border-border"}`}>
              <input type="radio" name="ebook-detection" checked={config.ebookTypeAutoDetect === value} onChange={() => update("ebookTypeAutoDetect", value)} className="mt-0.5 accent-accent" />
              <span>
                <span className="block text-sm font-medium text-foreground">{label}</span>
                <span className="mt-0.5 block text-xs leading-5 text-muted">{description}</span>
              </span>
            </label>
          ))}
        </div>
      </section>

      <section id="media-processing" className="rounded-lg border border-border bg-card p-5">
        <div className="mb-4 flex items-center gap-2">
          <Image className="h-4 w-4 text-accent" />
          <h3 className="text-sm font-semibold text-foreground">媒体处理默认值</h3>
        </div>
        <div className="grid gap-4 sm:grid-cols-2">
          <label className="text-sm text-foreground">缩略图宽度<input type="number" min={100} max={1200} value={config.thumbnailWidth} onChange={(event) => update("thumbnailWidth", Number(event.target.value) || 400)} className="mt-2 h-10 w-full rounded-lg border border-border bg-background px-3 text-sm outline-none focus:border-accent" /></label>
          <label className="text-sm text-foreground">缩略图高度<input type="number" min={100} max={1600} value={config.thumbnailHeight} onChange={(event) => update("thumbnailHeight", Number(event.target.value) || 560)} className="mt-2 h-10 w-full rounded-lg border border-border bg-background px-3 text-sm outline-none focus:border-accent" /></label>
        </div>
        <p className="mt-3 text-xs text-muted">修改尺寸后，可前往“数据管理”重新生成缩略图。</p>
      </section>

      <section id="metadata-defaults" className="rounded-lg border border-border bg-card p-5">
        <div className="mb-4 flex items-center gap-2"><Database className="h-4 w-4 text-accent" /><h3 className="text-sm font-semibold text-foreground">元数据默认值</h3></div>
        <div ref={scraperRef} className="flex items-center justify-between gap-4">
          <div><div className="text-sm font-medium text-foreground">启用内容刮削</div><p className="mt-1 text-xs leading-5 text-muted">允许系统从在线来源获取封面、简介和标签。</p></div>
          <button type="button" role="switch" aria-label="启用内容刮削" aria-checked={config.scraperEnabled} onClick={() => update("scraperEnabled", !config.scraperEnabled)} className={`relative h-6 w-11 shrink-0 rounded-full transition-colors ${config.scraperEnabled ? "bg-accent" : "bg-muted/40"}`}><span className={`absolute left-0.5 top-0.5 h-5 w-5 rounded-full bg-white transition-transform ${config.scraperEnabled ? "translate-x-5" : "translate-x-0"}`} /></button>
        </div>
        <div className="mt-4 flex items-center justify-between gap-4 border-t border-border/50 pt-4">
          <div>
            <div className="text-sm font-medium text-foreground">自动读取本地元数据</div>
            <p className="mt-1 text-xs leading-5 text-muted">新入库时读取包内 ComicInfo.xml / epub OPF，启动时也会对缺少元数据的作品回填一次（只补空字段、不改标题）。关闭后元数据只由手动刮削或手动编辑提供。</p>
          </div>
          <button type="button" role="switch" aria-label="自动读取本地元数据" aria-checked={config.localMetadataEnabled} onClick={() => update("localMetadataEnabled", !config.localMetadataEnabled)} className={`relative h-6 w-11 shrink-0 rounded-full transition-colors ${config.localMetadataEnabled ? "bg-accent" : "bg-muted/40"}`}><span className={`absolute left-0.5 top-0.5 h-5 w-5 rounded-full bg-white transition-transform ${config.localMetadataEnabled ? "translate-x-5" : "translate-x-0"}`} /></button>
        </div>
        <div className="mt-4 flex items-center justify-between gap-4 border-t border-border/50 pt-4">
          <div><div className="text-sm font-medium text-foreground">启用成人向刮削源</div><p className="mt-1 text-xs leading-5 text-muted">默认关闭。开启后才会使用 Bika / 禁漫等成人向元数据来源，结果会标记为成人内容。</p></div>
          <button type="button" role="switch" aria-label="启用成人向刮削源" aria-checked={config.adultSourcesEnabled} onClick={() => update("adultSourcesEnabled", !config.adultSourcesEnabled)} className={`relative h-6 w-11 shrink-0 rounded-full transition-colors ${config.adultSourcesEnabled ? "bg-accent" : "bg-muted/40"}`}><span className={`absolute left-0.5 top-0.5 h-5 w-5 rounded-full bg-white transition-transform ${config.adultSourcesEnabled ? "translate-x-5" : "translate-x-0"}`} /></button>
        </div>
        {config.adultSourcesEnabled && (
          <div className="mt-4 space-y-3 border-t border-border/50 pt-4">
            <div className="text-sm font-medium text-foreground">哔咔（Bika）账号</div>
            <p className="text-xs leading-5 text-muted">哔咔接口必须登录才能搜索与取封面。账号密码只保存在本机配置里，接口不会回显密码。默认走 go2778 中转，中转不可用时自动回退官方直连。</p>
            <label className="block text-xs text-muted" htmlFor="bika-email">
              邮箱
              <input id="bika-email" type="email" autoComplete="off" value={config.bikaEmail} onChange={(event) => update("bikaEmail", event.target.value)} className="mt-1 h-10 w-full rounded-lg border border-border bg-background px-3 text-sm text-foreground outline-none focus:border-accent" />
            </label>
            <label className="block text-xs text-muted" htmlFor="bika-password">
              密码
              <input id="bika-password" type="password" autoComplete="new-password" value={bikaPassword} onChange={(event) => setBikaPassword(event.target.value)} placeholder={config.bikaPasswordSet ? "已配置，留空则不修改" : "未配置"} className="mt-1 h-10 w-full rounded-lg border border-border bg-background px-3 text-sm text-foreground outline-none focus:border-accent" />
            </label>
            <label className="block text-xs text-muted" htmlFor="bika-api">
              自定义 API 地址（可选，留空用默认中转线路）
              <input id="bika-api" type="url" value={config.bikaApi} onChange={(event) => update("bikaApi", event.target.value)} placeholder="https://picaapi.go2778.com" className="mt-1 h-10 w-full rounded-lg border border-border bg-background px-3 text-sm text-foreground outline-none focus:border-accent" />
            </label>
            <div className="border-t border-border/50 pt-3">
              <div className="text-sm font-medium text-foreground">禁漫（JM）线路</div>
              <p className="mt-1 text-xs leading-5 text-muted">禁漫游客即可搜索与取封面，无需账号。内置多个域名自动轮询，全部失效时会自动拉取最新域名。下面两项一般不用填，只在域名被封时手工指定。</p>
            </div>
            <label className="block text-xs text-muted" htmlFor="jm-api">
              自定义 API 地址（可选）
              <input id="jm-api" type="url" value={config.jmApi} onChange={(event) => update("jmApi", event.target.value)} placeholder="https://www.cdnutc.club" className="mt-1 h-10 w-full rounded-lg border border-border bg-background px-3 text-sm text-foreground outline-none focus:border-accent" />
            </label>
            <label className="block text-xs text-muted" htmlFor="jm-image">
              自定义图床地址（可选）
              <input id="jm-image" type="url" value={config.jmImage} onChange={(event) => update("jmImage", event.target.value)} placeholder="https://cdn-msp.jmdanjonproxy.vip" className="mt-1 h-10 w-full rounded-lg border border-border bg-background px-3 text-sm text-foreground outline-none focus:border-accent" />
            </label>
          </div>
        )}
        <label className="mt-5 block text-sm text-foreground" htmlFor="metadata-language">
          <span className="flex items-center gap-2"><Languages className="h-4 w-4 text-muted" />元数据默认语言</span>
          <select id="metadata-language" value={config.language} onChange={(event) => update("language", event.target.value)} className="mt-2 h-10 w-full rounded-lg border border-border bg-background px-3 text-sm outline-none focus:border-accent"><option value="auto">自动检测</option><option value="zh-CN">中文</option><option value="en">English</option></select>
        </label>
        <label className="mt-5 block text-sm text-foreground" htmlFor="metadata-tag-script">
          <span className="flex items-center gap-2"><Languages className="h-4 w-4 text-muted" />标签繁简</span>
          <select id="metadata-tag-script" value={config.tagScript} onChange={(event) => { update("tagScript", event.target.value as SiteConfig["tagScript"]); setConvertMessage(null); }} className="mt-2 h-10 w-full rounded-lg border border-border bg-background px-3 text-sm outline-none focus:border-accent">
            <option value="off">不转换（保留原字形）</option>
            <option value="t2s">繁体转简体（入库即转换）</option>
            <option value="s2t">简体转繁体（入库即转换）</option>
          </select>
          <p className="mt-2 text-xs leading-5 text-muted">作用于入库写入的标签名：开启后繁体书源刮削出的「歷史」，会直接入库为「历史」，与简体标签合并成同一个。</p>
        </label>
        <div className="mt-3 flex flex-col gap-2 sm:flex-row sm:items-center">
          <button
            type="button"
            disabled={config.tagScript === "off" || converting}
            onClick={handleConvertExistingTags}
            className="inline-flex min-h-9 items-center gap-2 rounded-lg border border-border px-3 text-xs text-muted transition-colors hover:border-accent/50 hover:text-foreground disabled:opacity-40"
          >
            {converting ? <RefreshCw className="h-3.5 w-3.5 animate-spin" /> : <CheckCircle className="h-3.5 w-3.5" />}
            转换已有标签
          </button>
          {convertMessage && (
            <span className={`text-xs ${convertMessage.type === "ok" ? "text-accent" : "text-red-400"}`}>{convertMessage.text}</span>
          )}
        </div>
      </section>

      <section id="page-compress" className="rounded-lg border border-border bg-card p-5">
        <div className="mb-4 flex items-center gap-2"><ImageDown className="h-4 w-4 text-accent" /><h3 className="text-sm font-semibold text-foreground">阅读页画质压缩</h3></div>
        <div className="flex items-center justify-between gap-4">
          <div>
            <div className="text-sm font-medium text-foreground">允许压缩超大页面</div>
            <p className="mt-1 text-xs leading-5 text-muted">总开关。关闭后所有用户的阅读器都不再压缩，即使个人开关是开的。开启时用户仍可在阅读器设置里自行关闭。</p>
          </div>
          <button type="button" role="switch" aria-label="允许压缩超大页面" aria-checked={config.pageCompressEnabled} onClick={() => update("pageCompressEnabled", !config.pageCompressEnabled)} className={`relative h-6 w-11 shrink-0 rounded-full transition-colors ${config.pageCompressEnabled ? "bg-accent" : "bg-muted/40"}`}><span className={`absolute left-0.5 top-0.5 h-5 w-5 rounded-full bg-white transition-transform ${config.pageCompressEnabled ? "translate-x-5" : "translate-x-0"}`} /></button>
        </div>
        {config.pageCompressEnabled && (
          <div className="mt-4 grid gap-4 border-t border-border/50 pt-4 sm:grid-cols-2 lg:grid-cols-4">
            <label className="block text-xs text-muted" htmlFor="page-compress-threshold">
              默认触发阈值（KB）
              <input id="page-compress-threshold" type="number" min={64} max={51200} value={config.pageCompressThresholdKB} onChange={(event) => update("pageCompressThresholdKB", Number(event.target.value) || 1024)} className="mt-1 h-10 w-full rounded-lg border border-border bg-background px-3 text-sm text-foreground outline-none focus:border-accent" />
              <span className="mt-1 block text-[11px] text-muted/70">单页原始体积超过它才压缩，范围 64~51200</span>
            </label>
            <label className="block text-xs text-muted" htmlFor="page-compress-width">
              默认最大宽度（像素）
              <input id="page-compress-width" type="number" min={320} max={4096} value={config.pageCompressMaxWidth} onChange={(event) => update("pageCompressMaxWidth", Number(event.target.value) || 1600)} className="mt-1 h-10 w-full rounded-lg border border-border bg-background px-3 text-sm text-foreground outline-none focus:border-accent" />
              <span className="mt-1 block text-[11px] text-muted/70">等比缩小不裁切，范围 320~4096</span>
            </label>
            <label className="block text-xs text-muted" htmlFor="page-compress-quality">
              默认质量档
              <input id="page-compress-quality" type="number" min={30} max={95} value={config.pageCompressQuality} onChange={(event) => update("pageCompressQuality", Number(event.target.value) || 75)} className="mt-1 h-10 w-full rounded-lg border border-border bg-background px-3 text-sm text-foreground outline-none focus:border-accent" />
              <span className="mt-1 block text-[11px] text-muted/70">越高越清晰体积越大，范围 30~95</span>
            </label>
            <label className="block text-xs text-muted" htmlFor="page-compress-target">
              默认目标体积（KB）
              <input id="page-compress-target" type="number" min={0} max={10240} value={config.pageCompressTargetKB} onChange={(event) => update("pageCompressTargetKB", Math.min(10240, Math.max(0, Math.round(Number(event.target.value) || 0))))} className="mt-1 h-10 w-full rounded-lg border border-border bg-background px-3 text-sm text-foreground outline-none focus:border-accent" />
              <span className="mt-1 block text-[11px] text-muted/70">0 = 不启用；大于 0 时每页会被压到这个体积以内，范围 32~10240</span>
            </label>
          </div>
        )}
        <p className="mt-3 text-xs leading-5 text-muted">压缩发生在查看时，结果会缓存到磁盘；原图不会被修改。压缩后体积没有变小时会自动回退到原图。启用「目标体积」后，系统会先降画质再逐步降分辨率，直到单页体积达标；达不到时会尽量压到最小。</p>
      </section>

      <TranslationSettingsCard />

      <div className="sticky bottom-4 flex flex-wrap items-center justify-between gap-3 rounded-lg border border-border bg-card/95 p-3 shadow-lg backdrop-blur">
        <p className="text-xs text-muted">{dirty ? "有尚未保存的修改" : "所有站点配置均已保存"}</p>
        <div className="flex items-center gap-2">
          <button type="button" disabled={!dirty || saving} onClick={() => savedConfig && setConfig(savedConfig)} className="inline-flex min-h-10 items-center gap-2 rounded-lg px-3 text-sm text-muted hover:bg-card-hover hover:text-foreground disabled:opacity-40"><Undo2 className="h-4 w-4" />取消修改</button>
          <button type="button" disabled={!dirty || saving} onClick={handleSave} className="inline-flex min-h-10 items-center gap-2 rounded-lg bg-accent px-4 text-sm font-medium text-white hover:bg-accent/90 disabled:opacity-40">{saving ? <RefreshCw className="h-4 w-4 animate-spin" /> : saved ? <CheckCircle className="h-4 w-4" /> : <Save className="h-4 w-4" />}{saved ? "已保存" : "保存配置"}</button>
        </div>
      </div>
    </div>
  );
}
