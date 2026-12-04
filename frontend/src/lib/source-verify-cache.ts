import type { VerifyResult } from "@/api/sources";

/**
 * 「本次校验」的结果留在本地：一次校验要跑上百个书源，刷新页面就丢干净太浪费。
 * 只存结果快照（每个源的评分、失败步骤），不存业务数据，随时可被下一次校验覆盖。
 */
export interface SourceVerifySnapshot {
  /** 校验完成时间（ISO 字符串）。 */
  at: string;
  results: VerifyResult[];
}

const STORAGE_KEY = "nw:sources:verify:v1";

let memory: SourceVerifySnapshot | null = null;
let loadedFromStorage = false;

function readStorage(): SourceVerifySnapshot | null {
  if (typeof window === "undefined") return null;
  try {
    const raw = window.localStorage.getItem(STORAGE_KEY);
    if (!raw) return null;
    const parsed = JSON.parse(raw) as Partial<SourceVerifySnapshot>;
    if (!Array.isArray(parsed.results)) return null;
    return {
      at: typeof parsed.at === "string" ? parsed.at : "",
      results: parsed.results,
    };
  } catch {
    return null;
  }
}

/** 上一次校验的结果；没有就返回 null。 */
export function loadVerifySnapshot(): SourceVerifySnapshot | null {
  if (memory) return memory;
  if (loadedFromStorage) return null;
  loadedFromStorage = true;
  memory = readStorage();
  return memory;
}

export function saveVerifySnapshot(snapshot: SourceVerifySnapshot): void {
  memory = snapshot;
  loadedFromStorage = true;
  if (typeof window === "undefined") return;
  try {
    window.localStorage.setItem(STORAGE_KEY, JSON.stringify(snapshot));
  } catch {
    // 结果较大，超配额时只保留内存副本：本次会话仍可查看。
  }
}

export function clearVerifySnapshot(): void {
  memory = null;
  loadedFromStorage = true;
  if (typeof window === "undefined") return;
  try {
    window.localStorage.removeItem(STORAGE_KEY);
  } catch {
    // ignore
  }
}
