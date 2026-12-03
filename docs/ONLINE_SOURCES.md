# 在线书源（阅读）

在线书源让 Nowen Reader 直接阅读外部目录中的作品，而不需要先把文件下载到书库。后端实现位于 `internal/source/`，统一数据模型是 `Book → Manifest → Content`，因此在线内容可以交给既有的漫画/小说阅读器渲染，不必为每个站点另写一套阅读界面。

管理员在「设置 → 在线书源」添加实例，用户在侧栏「在线书源」页搜索并点击书籍，即可直接进入阅读器。

## 适配器类型

管理员通过「设置 → 在线书源」或 `POST /api/sources/instances` 添加实例（配置保存在 `data/sources.json`）。每个实例选择一个 Provider 类型：

| ID | 名称 | 说明 |
| --- | --- | --- |
| `opds` | OPDS 目录 | 读取 Atom/OPDS 1.x/2.x feed。搜索通过 feed 中的 OpenSearch 描述或 `?q=` 完成；每个 Atom entry 是一章或一页。 |
| `generic` | 通用 HTML 规则 | 用 CSS 选择器子集解析静态 HTML 页面；**不执行 JavaScript**，动态渲染站点不可用。 |

### OPDS 实例

填写名称与 OPDS 根地址即可。可选 options：

| 键 | 说明 |
| --- | --- |
| `allowedHosts` | 允许图片代理访问的额外域名，逗号分隔，支持 `*.example.com` 通配符。默认只允许实例自身域名。 |

### 通用 HTML 实例 options

选择器支持 `tag`、`.class`、`#id`、`[attr=value]` 及空格分隔的后代组合，例如 `.book-item a.title`。

| 键 | 用途 |
| --- | --- |
| `type` | `novel`（默认）或 `comic` |
| `searchUrl` | 搜索地址模板，可用 `{query}` / `{page}` 占位符 |
| `searchItem` / `searchTitle` / `searchLink` / `searchCover` | 搜索结果条目、标题、链接、封面选择器 |
| `detailTitle` / `detailAuthor` / `detailCover` / `detailDescription` | 详情页字段选择器 |
| `manifestItem` / `manifestTitle` / `manifestLink` | 章节/页面列表选择器 |
| `contentText` / `contentImage` | 正文或图片选择器 |
| `imageAttr` | 图片地址属性，默认 `src`，常见值还有 `data-src` |
| `allowedHosts` | 同 OPDS |

## API

所有接口都需要登录；实例增删改查仅管理员可用。

| 方法 | 路径 | 说明 |
| --- | --- | --- |
| GET | `/api/sources` | 可用 Provider 与当前启用的实例 |
| GET | `/api/sources/providers` | Provider 能力声明 |
| GET | `/api/sources/instances` | 管理员：全部实例 |
| POST | `/api/sources/instances` | 管理员：新增实例 |
| PUT | `/api/sources/instances/:id` | 管理员：更新实例 |
| DELETE | `/api/sources/instances/:id` | 管理员：删除实例 |
| GET | `/api/sources/instances/:id/search?q=&page=` | 搜索 |
| GET | `/api/sources/instances/:id/books/:ref` | 书籍详情 |
| GET | `/api/sources/instances/:id/books/:ref/manifest` | 章节/页面清单 |
| GET | `/api/sources/instances/:id/books/:ref/content/:item` | 章节正文或图片地址 |
| GET | `/api/sources/instances/:id/image?url=&referer=` | 图片代理 |
| GET | `/api/sources/cache/stats` | 管理员：缓存统计 |
| DELETE | `/api/sources/cache` | 管理员：清空缓存 |

路径中的 `:ref` / `:item` 是原引用（常为 URL）的 base64url 编码，避免 `/` 与查询串破坏路由。

## 缓存与安全

- 清单缓存 30 分钟、正文 1 小时、图片 12 小时，文件落在 `data/source-cache/`；可通过上面的 API 清空。
- 所有远程请求都有 15 秒超时、大小上限，并阻止私网/回环地址（SSRF）。本机调试可设置 `NOWEN_ALLOW_PRIVATE_SOURCES=1`。
- 图片只允许来自实例域名或 `allowedHosts` 白名单，且统一走服务端代理。
- 实例可标记为成人向；在站点设置开启「成人向刮削源」之前，这些实例对所有用户不可访问。

## 接入原生阅读器

在线书籍不需要单独的阅读界面。前端把 `实例 ID + 书籍引用` 编码为虚拟漫画 ID：

```
online:<实例ID>:<base64url(书籍引用)>
```

小说跳 `/novel/<虚拟ID>`，漫画跳 `/reader/<虚拟ID>`。后端把现有 `/api/comics/:id` 系列端点对虚拟 ID 做分流：

| 端点 | 在线行为 |
| --- | --- |
| `GET /api/comics/:id` | 拉取书籍详情与清单，写入/刷新影子 Comic 行后返回标准详情 |
| `GET /api/comics/:id/pages` | 清单归一为章节/页面列表，URL 指向原生 `/chapter/:i` 或 `/page/:i` |
| `GET /api/comics/:id/chapter/:i` | 返回 `{content, title, mimeType}`，图片章节输出 HTML `<img>` |
| `GET /api/comics/:id/page/:i` | 从清单取图片地址并经书源图片代理返回 |
| `GET /api/comics/:id/thumbnail` | 代理书源封面 |
| `PUT /api/comics/:id/progress`、`POST /api/reading/:id/activity` | 原样走现有进度通道 |

影子 Comic 行带 `contentType='online'`，仅用于让 `UserComicState` / `UserBookmark` 的外键有落点；它不会出现在书库列表中。阅读进度、书签、阅读偏好、阅读状态因此与本地书完全一致，不走 localStorage 旁路。

在线书访问由书源实例策略控制（启用状态、成人源开关），不走书库权限。
