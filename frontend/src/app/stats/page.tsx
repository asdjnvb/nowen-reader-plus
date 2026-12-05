"use client";

import { Navigate } from "react-router-dom";

/**
 * /stats 已并入「阅读记录」页面（阅读历史 + 阅读统计）。
 * 保留该路由只为兼容旧书签与侧栏历史链接，统一重定向到统计标签。
 */
export default function StatsPage() {
  return <Navigate to="/history?tab=stats" replace />;
}
