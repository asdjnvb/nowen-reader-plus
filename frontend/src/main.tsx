import React from "react";
import ReactDOM from "react-dom/client";
import { BrowserRouter, Routes, Route, Outlet, useLocation, useParams } from "react-router-dom";
import "@/app/globals.css";

import { ThemeProvider } from "@/lib/theme-context";
import { I18nProvider, useTranslation, useLocale } from "@/lib/i18n";
import { AuthProvider } from "@/lib/auth-context";
import { AuthGuard } from "@/components/AuthGuard";
import { PWARegister } from "@/app/pwa-register";
import { useAuth } from "@/lib/auth-context";
import { Navigate } from "react-router-dom";
import { useSiteSettings } from "@/hooks/useSiteSettings";

import { ErrorBoundary } from "@/components/ErrorBoundary";
import { ToastProvider } from "@/components/Toast";
import AppShell from "@/components/AppShell";
import MobileBottomNav from "@/components/MobileBottomNav";
import PageProgressBar from "@/components/PageProgressBar";
import { LibraryTypeCompatibilityGuard } from "@/components/LibraryTypeCompatibilityGuard";
import { seriesIdFromShelfId } from "@/lib/series-id";
import { getBasePath } from "@/lib/base-path";

// Pages — imported directly from original Next.js pages
// The "use client" directive is harmless in Vite
import Home from "@/app/page";
const BooksPage = React.lazy(() => import("@/app/books/page"));
const ComicDetail = React.lazy(() => import("@/app/comic/[id]/page"));
const Reader = React.lazy(() => import("@/app/reader/[id]/page"));
const NovelReader = React.lazy(() => import("@/app/novel/[id]/page"));
const SeriesDetail = React.lazy(() => import("@/app/series/[id]/page"));
const Recommendations = React.lazy(() => import("@/app/recommendations/page"));
const Stats = React.lazy(() => import("@/app/stats/page"));
const Logs = React.lazy(() => import("@/app/logs/page"));
const Settings = React.lazy(() => import("@/app/settings/page"));
const GroupDetail = React.lazy(() => import("@/app/group/[id]/page"));
const Scraper = React.lazy(() => import("@/app/scraper/page"));
const Collections = React.lazy(() => import("@/app/collections/page"));
const OnlineSources = React.lazy(() => import("@/app/sources/page"));
const ComicDownload = React.lazy(() => import("@/app/comic-download/page"));
const SourceDiscover = React.lazy(() => import("@/app/sources/discover/[id]/page"));
const OnlineBookDetail = React.lazy(() => import("@/app/online/[id]/page"));
const Discover = React.lazy(() => import("@/app/discover/page"));
const TagManager = React.lazy(() => import("@/app/tag-manager/page"));
const DataAdmin = React.lazy(() => import("@/app/data-admin/page"));
const DataQA = React.lazy(() => import("@/app/data-qa/page"));
const FileStats = React.lazy(() => import("@/app/file-stats/page"));
const History = React.lazy(() => import("@/app/history/page"));
const BookFlipDevPage = React.lazy(() => import("@/app/dev/book-flip/page"));
const ShareViewer = React.lazy(() => import("@/app/share/[token]/page"));

/** 动态设置浏览器标签页标题（随路由与语言变化） */
function SiteTitle() {
  const { siteName } = useSiteSettings();
  const { pathname } = useLocation();
  const t = useTranslation();
  const { locale } = useLocale();

  React.useEffect(() => {
    const isEn = locale === "en";
    const routeTitles: Record<string, string> = {
      "/": t.dashboard.title,
      "/books": isEn ? "Library" : "书库",
      "/favorites": t.home.favorites,
      "/recommendations": t.recommend.title,
      "/stats": isEn ? "Reading Record" : "阅读记录",
      "/settings": t.settings.title,
      "/history": isEn ? "Reading Record" : "阅读记录",
      "/collections": t.collections?.title || (isEn ? "Collections" : "合集管理"),
      "/scraper": t.scraper?.title || (isEn ? "Scraper" : "元数据刮削"),
      "/tag-manager": t.tagManager?.title || (isEn ? "Tag Manager" : "标签与分类管理"),
      "/logs": t.errorLogs.title,
      "/sources": isEn ? "Sources" : "书源",
      "/comic-download": isEn ? "Sources" : "书源",
    };
    const section = routeTitles[pathname];
    document.title = section ? `${section} · ${siteName}` : siteName;
  }, [siteName, pathname, t, locale]);

  return null;
}

/** 管理员路由守卫 —— 非管理员用户重定向到首页 */
function AdminRoute({ children }: { children: React.ReactNode }) {
  const { user } = useAuth();
  if (user && user.role !== "admin") {
    return <Navigate to="/" replace />;
  }
  return <>{children}</>;
}

function ComicDetailRoute() {
  const { id = "" } = useParams();
  const seriesId = seriesIdFromShelfId(id);
  if (seriesId) {
    return <Navigate to={`/series/${seriesId}`} replace />;
  }
  return <ComicDetail />;
}

/**
 * 作品卡片继续复用现有 ComicCard。后端为作品生成 series-{id} 的虚拟卡片 ID，
 * 这里在进入阅读器前将其安全转发到作品详情页；普通漫画仍进入原阅读器。
 */
function ReaderRoute() {
  const { id = "" } = useParams();
  const seriesId = seriesIdFromShelfId(id);
  if (seriesId) {
    return <Navigate to={`/series/${seriesId}`} replace />;
  }
  return <Reader />;
}

/** 只替换和过渡当前路由的内容，外层应用框架保持挂载。 */
function AnimatedOutlet() {
  const location = useLocation();
  return (
    <React.Suspense
      fallback={
        <div className="flex min-h-[50vh] items-center justify-center">
          <div className="h-8 w-8 animate-spin rounded-full border-2 border-border border-b-accent" />
        </div>
      }
    >
      <div key={location.pathname} className="animate-page-enter overflow-x-hidden">
        <Outlet />
      </div>
    </React.Suspense>
  );
}

function ShellRouteLayout() {
  return (
    <AppShell className="overflow-x-hidden">
      <AnimatedOutlet />
    </AppShell>
  );
}

/** 已登录应用的统一外壳：鉴权、标题、全局进度条、底部导航。 */
function AuthShellLayout() {
  return (
    <AuthGuard>
      <SiteTitle />
      <LibraryTypeCompatibilityGuard />
      <PageProgressBar />
      <Outlet />
      <MobileBottomNav />
    </AuthGuard>
  );
}

function ShareRouteFallback() {
  return (
    <div className="flex min-h-dvh items-center justify-center bg-background">
      <div className="h-8 w-8 animate-spin rounded-full border-2 border-border border-t-accent" />
    </div>
  );
}

/** 旧目录分类独立页链接兜底：重定向到书架页并带上书库与目录筛选参数 */
function DirectoryRouteRedirect() {
  const params = useParams() as { libraryId?: string; "*"?: string };
  const libraryId = params.libraryId || "";
  const dir = String(params["*"] || "")
    .split("/")
    .filter((segment) => segment.length > 0)
    .join("/");
  const query = new URLSearchParams();
  if (libraryId) query.set("lib", libraryId);
  if (dir) query.set("dir", dir);
  const qs = query.toString();
  return <Navigate to={`/books${qs ? `?${qs}` : ""}`} replace />;
}

function AppRoutes() {
  return (
    <Routes>
      {/* 公开只读分享页：不经过 AuthGuard，未登录也可打开 */}
      <Route
        path="share/:token"
        element={
          <React.Suspense fallback={<ShareRouteFallback />}>
            <ShareViewer />
          </React.Suspense>
        }
      />
      <Route element={<AuthShellLayout />}>
        <Route element={<ShellRouteLayout />}>
          <Route index element={<Home />} />
          <Route path="books" element={<BooksPage />} />
          <Route path="directory/:libraryId/*" element={<DirectoryRouteRedirect />} />
          <Route path="favorites" element={<BooksPage favoritesView />} />
          <Route path="recommendations" element={<Recommendations />} />
          <Route path="stats" element={<Stats />} />
          <Route path="logs" element={<AdminRoute><Logs /></AdminRoute>} />
          <Route path="settings" element={<Settings />} />
          <Route path="history" element={<History />} />
          <Route path="scraper" element={<AdminRoute><Scraper /></AdminRoute>} />
          <Route path="collections" element={<AdminRoute><Collections /></AdminRoute>} />
          <Route path="sources" element={<OnlineSources />} />
          <Route path="comic-download" element={<ComicDownload />} />
          <Route path="sources/discover/:id" element={<SourceDiscover />} />
          <Route path="online/:id" element={<OnlineBookDetail />} />
          <Route path="discover" element={<Discover />} />
          <Route path="tag-manager" element={<AdminRoute><TagManager /></AdminRoute>} />
          <Route path="data-admin" element={<AdminRoute><DataAdmin /></AdminRoute>} />
          <Route path="data-qa" element={<AdminRoute><DataQA /></AdminRoute>} />
          <Route path="file-stats" element={<AdminRoute><FileStats /></AdminRoute>} />
        </Route>

        <Route element={<AnimatedOutlet />}>
          <Route path="comic/:id" element={<ComicDetailRoute />} />
          <Route path="reader/:id" element={<ReaderRoute />} />
          <Route path="novel/:id" element={<NovelReader />} />
          <Route path="series/:id" element={<SeriesDetail />} />
          <Route path="group/:id" element={<GroupDetail />} />
          <Route path="dev/book-flip" element={<BookFlipDevPage />} />
        </Route>
      </Route>
    </Routes>
  );
}

function App() {
  return (
    <BrowserRouter basename={getBasePath()}>
      <ErrorBoundary>
        <ThemeProvider>
          <I18nProvider>
            <AuthProvider>
              <ToastProvider>
                <AppRoutes />
              </ToastProvider>
            </AuthProvider>
          </I18nProvider>
        </ThemeProvider>
      </ErrorBoundary>
      <PWARegister />
    </BrowserRouter>
  );
}

ReactDOM.createRoot(document.getElementById("root")!).render(
  <React.StrictMode>
    <App />
  </React.StrictMode>
);
