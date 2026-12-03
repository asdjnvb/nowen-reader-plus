export interface MetadataSourceOption {
  id: string;
  name: string;
  icon: string;
  adult?: boolean;
}

export const COMIC_SOURCES: MetadataSourceOption[] = [
  { id: "anilist", name: "AniList", icon: "🅰" },
  { id: "bangumi", name: "Bangumi", icon: "🅱" },
  { id: "mangadex", name: "MangaDex", icon: "📖" },
  { id: "mangaupdates", name: "MangaUpdates", icon: "📋" },
  { id: "kitsu", name: "Kitsu", icon: "🦊" },
];

export const ADULT_COMIC_SOURCES: MetadataSourceOption[] = [
  { id: "bika", name: "Bika（哔咔，18+）", icon: "18+", adult: true },
  { id: "jm", name: "禁漫（JM，18+）", icon: "18+", adult: true },
];

/** Adult sources are never shown unless the administrator enabled them. */
export function comicSources(adultEnabled: boolean): MetadataSourceOption[] {
  return adultEnabled ? [...COMIC_SOURCES, ...ADULT_COMIC_SOURCES] : COMIC_SOURCES;
}
