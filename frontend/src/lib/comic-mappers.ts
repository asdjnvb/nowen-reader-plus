import type { ApiComic } from "@/hooks/useComicTypes";
import type { Comic } from "@/types/comic";
import { calculateStoredReadingProgress } from "@/lib/progress";
import { seriesIdFromShelfId } from "@/lib/series-id";

/** 把服务端书架条目（含系列虚拟条目）映射为 UI 使用的 Comic */
export function apiToComic(api: ApiComic): Comic {
  const isSeriesItem = seriesIdFromShelfId(api.id) !== null;
  const progress = isSeriesItem
    ? api.readingStatus === "finished" || (api.pageCount > 0 && api.lastReadPage >= api.pageCount)
      ? 100
      : api.pageCount > 0
        ? Math.min(100, Math.max(0, Math.round((api.lastReadPage / api.pageCount) * 100)))
        : 0
    : api.pageCount > 0
      ? calculateStoredReadingProgress(api.lastReadPage, api.pageCount, api.lastReadAt, api.readingStatus)
      : 0;
  return {
    id: api.id,
    title: api.title,
    titleSortKey: api.titleSortKey,
    coverUrl: api.coverUrl,
    coverAspectRatio: api.coverAspectRatio || 0,
    tags: (api.tags || []).map((t) => t.name),
    tagData: api.tags || [],
    pageCount: api.pageCount,
    fileSize: api.fileSize,
    addedAt: api.addedAt || undefined,
    progress,
    lastRead: api.lastReadAt || undefined,
    lastReadAt: api.lastReadAt,
    isFavorite: api.isFavorite,
    rating: api.rating ?? undefined,
    lastReadPage: api.lastReadPage,
    sortOrder: api.sortOrder,
    totalReadTime: api.totalReadTime,
    readingStatus: api.readingStatus,
    categories: api.categories || [],
    filename: api.filename,
    author: api.author || undefined,
    publisher: api.publisher || undefined,
    type: api.type,
    externalRating: api.externalRating,
    externalRatingMax: api.externalRatingMax,
    externalRatingSource: api.externalRatingSource,
    libraryId: api.libraryId,
    comicCount: api.comicCount,
    canManage: api.canManage,
    canDownload: api.canDownload,
    relativePath: api.relativePath,
    format: api.format,
    editionLabel: api.editionLabel,
    editionGroupId: api.editionGroupId,
    formats: api.formats,
    editionCount: api.editionCount,
    preferredComicId: api.preferredComicId,
    fileLocation: api.fileLocation,
    editions: api.editions,
  };
}
