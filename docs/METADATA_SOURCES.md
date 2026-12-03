# 元数据来源（刮削）

刮削源统一实现 `service.MetadataProvider` 接口，注册在 `internal/service/metadata_provider.go`。搜索时并发调用已注册且启用的 provider，结果经过现有相关性排序与字段锁逻辑后再应用，不改变原有的元数据写入语义。

## 内置来源

| ID | 名称 | 类型 | 默认 |
| --- | --- | --- | --- |
| `anilist` / `anilist_novel` | AniList | 漫画 / 小说 | 启用 |
| `bangumi` / `bangumi_novel` | Bangumi | 漫画 / 小说 | 启用 |
| `mangadex` | MangaDex | 漫画 | 启用 |
| `mangaupdates` | MangaUpdates | 漫画 | 启用 |
| `kitsu` | Kitsu | 漫画 | 启用 |
| `googlebooks` | Google Books | 小说 | 启用 |
| `bika` | Bika（哔咔） | 漫画 | **关闭** |
| `jm` | 禁漫（JM） | 漫画 | **关闭** |

## 成人向来源

Bika 与禁漫是成人向元数据来源，**默认关闭**。开启方式二选一：

- 站点设置 → 元数据默认值 → 「启用成人向刮削源」（写入 `site-config.json` 的 `adultSourcesEnabled`）
- 环境变量 `NOWEN_ENABLE_ADULT_SOURCES=1`（部署层面强制开启）

开启后它们才会出现在刮削页、单本搜索和系列搜索的数据源列表中，并且**不会默认勾选**。结果带 `nsfw` 标记，仅用于合法的个人书目整理；不存储站点账号凭据，不绕过登录、风控或访问控制。

端点被站点变更影响时可用环境变量覆盖：

| 变量 | 说明 | 默认值 |
| --- | --- | --- |
| `NOWEN_BIKA_API` | Bika API 根地址 | `https://api.bikacomic.com` |
| `NOWEN_BIKA_API_KEY` | 可选的 `api-key` 请求头 | 空 |
| `NOWEN_JM_BASE` | 禁漫站点根地址 | `https://www.jmcomic.com` |

## 限制

- Bika 只读取公开搜索元数据（标题、作者、简介、分类、封面），未实现签名鉴权与下载。
- 禁漫通过公开搜索页与专辑页的 HTML 解析获取元数据；站点改版或启用 JS/Cloudflare 时需要调整选择器或端点。
- 两个来源都只做元数据刮削，不下载正本内容；请自行确认目标站点条款与当地法规。
- 单元测试使用本地 HTTP fixture（`metadata_adult_sources_test.go`），CI 不访问真实站点。
