<h1 align="center">Plus Branch (based on NowenReader)</h1>

<p align="center">
  <strong>An independently maintained derivative · not affiliated with the upstream author</strong><br>
  Self-hosted comic &amp; novel library, single Go binary
</p>

---

> ### ⚠️ About this repository
>
> **This is an independent fork of [cropflre/nowen-reader](https://github.com/cropflre/nowen-reader). Not affiliated with or endorsed by the original author.**
>
> - This repository is **not** the upstream official project and does **not** represent the original author's views.
> - Upstream community channels (Issues, Discussions, QQ group, WeChat account) are **not related** to this branch. Please do not report this branch's problems there.
> - Stars, downloads and credits of the upstream project belong to the upstream project.
> - Licensed under **GPL-3.0**, same as upstream. Original copyright notice and full license text are in [LICENSE](./LICENSE).
> - The product name "Nowen Reader" is retained inside the UI for data and client compatibility only; it does not imply any brand association with upstream.

<p align="center">
  <a href="./README.md">简体中文</a> ·
  <a href="./README.en.md">English</a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/license-GPL--3.0-blue?style=flat-square" alt="License" />
  <img src="https://img.shields.io/badge/Go-1.23-00ADD8?style=flat-square&logo=go" alt="Go" />
  <img src="https://img.shields.io/badge/React-19-61DAFB?style=flat-square&logo=react" alt="React" />
  <img src="https://img.shields.io/badge/base-upstream%20v1.2.6-lightgrey?style=flat-square" alt="Upstream base" />
</p>

---

## What this branch is

Upstream NowenReader is already a solid self-hosted platform for comics and novels on NAS / personal servers. This branch does not rewrite it; it fills in the gaps around **Chinese online book sources** and **local library management**, and strips out what we do not use.

| Area | Upstream | This branch |
|:---|:---|:---|
| Online sources | Basic OPDS / generic HTML | **Full Legado 3.0 rule engine** (JS rules, discovery, source switching, body cache) |
| Online → local | None | **Fetch an online book, merge into TXT / EPUB, import into the local library** |
| Metadata scraping | 5 providers | Multi-provider aggregation + relevance scoring + batch / single / write-back |
| Image compression | None | **Server-side quality tiers and target size, shared by web and app** |
| Library structure | Frontend groups | **Calibre layout + automatic series detection by directory depth** |
| AI features | 18 AI capabilities | **Removed entirely** |
| UI | Full featured | Settings split into site / metadata / reader panels |

Base: upstream `v1.2.6` (`origin/main`). File-level details: [docs/LOCAL_CHANGES.md](./docs/LOCAL_CHANGES.md) (Chinese).

## Main changes

1. **Online sources — Legado 3.0 engine**
   Legado 3.0 JSON sources with `@js:` rules, goja sandbox (`java` / `source` / `book` / `cookie` bridges), Xsoup selectors, template functions, chapter pagination, GBK/BOM handling, aggregated SSE search with relevance ranking and dedup, discovery pages, an online reader with persistent chapter cache and background prefetch, and source switching.

2. **Online → local import**
   Fetch all chapters of an online book and merge them into a TXT or EPUB file, write it into a chosen library and run the normal scan. EPUB output fills title, author, original work, description, language, year, subjects and cover, with `nav.xhtml` and a cover page. Runs as a background job (progress + cancel).

3. **Metadata scraping**
   Aggregated multi-provider results with a relevance score; only high-confidence matches are written automatically, the rest go to review. Batch by selection / folder / whole library, per-field confirmation, optional write-back into the source file, per-provider toggles.

4. **Unified outbound proxy**
   Scraping, source fetching and translation share one proxy layer with per-scope isolation, one-off proxy per request, connectivity test and masked credentials.

5. **Reading-page image compression**
   Quality tier, max width and **target byte size** (quality first, then downscale, fall back to the original if it does not get smaller). Site-wide setting shared by the web UI and the Android client.

6. **Calibre layout**
   Reads `Author/Title/File` + `metadata.opf`; **falls back to embedded metadata** (ComicInfo.xml, EPUB OPF) when the OPF is missing, and fills missing fields one by one when it exists.

7. **Series detection**
   Series are split by **directory depth** (configurable 1–8). Seasons / parts / specials are detected and sorted, item titles use natural sort, and a series-level `progressRatio` is exposed for shelf progress bars.

8. **Large-library performance**
   Tag facets show counts and sort by count; covering indexes for facets (migration 61); source list editing updates local state instead of refetching the whole source JSON.

9. **Others**
   Simplified/Traditional conversion for tags and genres on import; generated text covers (embedded Noto Sans SC subset) when no real cover exists; per-book export to CBZ / EPUB / TXT / original; reorderable libraries; AI removed; settings page restructured.

## Quick start

```bash
curl -O https://raw.githubusercontent.com/asdjnvb/nowen-reader-plus/nowen-reader-plus/docker-compose.pro.yml
docker compose -f docker-compose.pro.yml up -d --build   # --build is required, no prebuilt image
# open http://localhost:6680
```

Build from source (Go 1.23+, Node 20+):

```bash
cd frontend && npm install && npm run build:all && cd ..
go build -o nowen-server ./cmd/server
PORT=6680 ./nowen-server
```

## Android client

A companion **native Android client** lives in [`app/`](./app/) (Flutter / Dart, ~29k lines). It covers the library, aggregate search over online book sources, offline downloads with resume and an on-device unpacked library, a comic reader with quality tiers, a novel reader with a custom pagination engine and 12 themes, per-field metadata editing with write-back, plus multi-server failover.

See [`app/README.md`](./app/README.md) for build steps:

```bash
cd app
export PUB_CACHE="C:/pub-cache"   # must be an ASCII-only path, or jni/CMake fails
./build.sh                        # arm64 release
```

The client is written by this branch's maintainer and only uses the server's public HTTP API. **Upstream ships no client** — please do not report client issues upstream. Prebuilt APKs are published under [`app-*` tags in Releases](https://github.com/asdjnvb/nowen-reader-plus/releases); use the plain APK on devices and the `-x64` APK on emulators.

## Feedback

- Bugs and requests for **this branch**: [Issues](https://github.com/asdjnvb/nowen-reader-plus/issues)
- Upstream problems belong to the [upstream repo](https://github.com/cropflre/nowen-reader/issues)

## License & attribution

- **License**: [GNU General Public License v3.0](./LICENSE)
- **Upstream**: [cropflre/nowen-reader](https://github.com/cropflre/nowen-reader) — copyright belongs to the original author and contributors
- All modifications in this branch are released under GPL-3.0 as well; redistributions must keep the license text and the original copyright notice
- See [NOTICE.md](./NOTICE.md) for full attribution

> This project only provides self-hosted tooling. It does not host or distribute any book or comic content.

---

<p align="center">
  <sub>Independent derivative of <a href="https://github.com/cropflre/nowen-reader">cropflre/nowen-reader</a> · not affiliated with the original author</sub>
</p>
