"use client";

import { useState } from "react";
import { FolderPlus, Loader2 } from "lucide-react";
import { apiClient } from "@/lib/apiClient";
import { useToast } from "@/components/Toast";
import { useAuth } from "@/lib/auth-context";
import { emitCategoriesUpdated } from "@/lib/sync-event";

export interface CreatedCategory {
  id: number;
  name: string;
  slug: string;
  icon: string;
}

/**
 * 「添加分类」面板里的新建分类输入。
 *
 * 创建分类属于管理员权限（POST /api/categories/create），所以非管理员不渲染。
 * 创建成功后回调 onCreated，由调用方把新分类挂到当前作品 / 合集 / 系列上，
 * 并自行刷新自己那份分类目录。
 */
export default function CategoryCreateInput({
  onCreated,
  className = "",
}: {
  onCreated: (category: CreatedCategory) => void | Promise<void>;
  className?: string;
}) {
  const { user } = useAuth();
  const toast = useToast();
  const [name, setName] = useState("");
  const [busy, setBusy] = useState(false);

  if (user?.role !== "admin") return null;

  const submit = async () => {
    const trimmed = name.trim();
    if (!trimmed || busy) return;
    setBusy(true);
    try {
      const data = await apiClient.post<{ category?: CreatedCategory }>(
        "/api/categories/create",
        { name: trimmed },
      );
      const category = data.category;
      if (!category?.slug) throw new Error("返回数据不完整");
      emitCategoriesUpdated("*", "api", { action: "create", slug: category.slug });
      setName("");
      toast.success(`已创建分类「${category.name}」`);
      await onCreated(category);
    } catch (error) {
      const message = (error as { message?: string })?.message;
      toast.error(message ? `创建分类失败：${message}` : "创建分类失败，请重试");
    } finally {
      setBusy(false);
    }
  };

  return (
    <div className={`flex w-full items-center gap-2 border-t border-border/40 pt-2 ${className}`}>
      <input
        type="text"
        value={name}
        maxLength={40}
        onChange={(event) => setName(event.target.value)}
        onKeyDown={(event) => {
          if (event.key === "Enter") {
            event.preventDefault();
            void submit();
          }
        }}
        placeholder="新分类名称"
        aria-label="新分类名称"
        disabled={busy}
        className="h-8 min-w-0 flex-1 rounded-lg border border-border/60 bg-background px-2.5 text-xs text-foreground outline-none focus:border-accent/60 disabled:opacity-50"
      />
      <button
        type="button"
        onClick={() => void submit()}
        disabled={!name.trim() || busy}
        title="新建分类并添加到当前作品"
        className="inline-flex h-8 shrink-0 items-center gap-1 rounded-lg bg-accent/15 px-2.5 text-xs font-medium text-accent transition-colors hover:bg-accent/25 disabled:cursor-not-allowed disabled:opacity-40"
      >
        {busy ? <Loader2 className="h-3.5 w-3.5 animate-spin" /> : <FolderPlus className="h-3.5 w-3.5" />}
        新建并添加
      </button>
    </div>
  );
}
