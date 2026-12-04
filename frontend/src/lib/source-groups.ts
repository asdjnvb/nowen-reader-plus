import type { SourceGroupInfo, SourceInstance } from "@/api/sources";

export interface GroupBucket {
  /** 分组的真实值；未分组用空串，避免和真的叫「未分组」的组撞车。 */
  key: string;
  label: string;
  items: SourceInstance[];
}

/**
 * 按分组把书源分桶：命名分组按名字排序，未分组永远排最后。
 * 设置页的分组折叠区和搜索/发现页的下拉都从这一份结果来，口径不会漂。
 */
export function groupBuckets(instances: SourceInstance[]): GroupBucket[] {
  const map = new Map<string, SourceInstance[]>();
  for (const instance of instances) {
    const key = (instance.group || "").trim();
    const list = map.get(key);
    if (list) list.push(instance);
    else map.set(key, [instance]);
  }
  const named: GroupBucket[] = [];
  map.forEach((items, key) => {
    if (key) named.push({ key, label: key, items });
  });
  named.sort((a, b) => a.label.localeCompare(b.label, "zh-Hans-CN"));
  const ungrouped = map.get("");
  if (ungrouped?.length) named.push({ key: "", label: "未分组", items: ungrouped });
  return named;
}

/** 从实例直接算出分组下拉需要的数据，省一次请求，也让首屏有东西可画。 */
export function deriveGroupInfo(instances: SourceInstance[]): {
  groups: SourceGroupInfo[];
  ungrouped: number;
  total: number;
} {
  const groups = groupBuckets(instances)
    .filter((bucket) => bucket.key !== "")
    .map((bucket) => {
      const disabled = bucket.items.filter((item) => !item.enabled).length;
      return {
        name: bucket.key,
        count: bucket.items.length - disabled,
        total: bucket.items.length,
        disabled,
      };
    });
  const ungrouped = instances.filter((item) => !(item.group || "").trim()).length;
  return { groups, ungrouped, total: instances.length };
}
