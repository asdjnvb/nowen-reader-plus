"use client";

import { apiPath } from "@/lib/base-path";
import { useState, useEffect, useCallback } from "react";
import type { ApiCategory } from "./useComicTypes";

/**
 * Hook: 获取和管理分类
 */
export function useCategories() {
  const [categories, setCategories] = useState<ApiCategory[]>([]);
  const [groupCategories, setGroupCategories] = useState<ApiCategory[]>([]);
  const [loaded, setLoaded] = useState(false);

  const fetchCategories = useCallback(async () => {
    try {
      const res = await fetch(apiPath("/api/categories"));
      if (res.ok) {
        const data = await res.json();
        setCategories(data.categories || []);
      }
    } catch {
      // ignore
    } finally {
      setLoaded(true);
    }
  }, []);

  // 获取系列级分类统计（用于系列视图的分类筛选）
  const fetchGroupCategories = useCallback(async (contentType?: string) => {
    try {
      const params = new URLSearchParams({ scope: "groups" });
      if (contentType) params.set("contentType", contentType);
      const res = await fetch(apiPath(`/api/categories?${params}`));
      if (res.ok) {
        const data = await res.json();
        setGroupCategories(data.categories || []);
      }
    } catch {
      // ignore
    }
  }, []);

  // 初始化分类（后端默认只播种一次；force=true 才会把默认分类补回来）
  const initCategories = useCallback(async (lang: string = "zh", force: boolean = false) => {
    try {
      const res = await fetch(apiPath("/api/categories"), {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ lang, force }),
      });
      if (res.ok) {
        const data = await res.json();
        setCategories(data.categories || []);
      }
    } catch {
      // ignore
    }
  }, []);

  useEffect(() => {
    fetchCategories();
  }, [fetchCategories]);

  return {
    categories,
    groupCategories,
    loaded,
    refetch: fetchCategories,
    refetchGroupCategories: fetchGroupCategories,
    initCategories,
  };
}
