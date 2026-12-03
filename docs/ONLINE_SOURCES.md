# 在线书源（阅读）

在线书源让 Nowen Reader 直接阅读外部目录中的作品，而不需要先把文件下载到书库。后端实现位于 `internal/source/`，统一数据模型是 `Book → Manifest → Content`，因此在线内容可以交给既有的漫画/小说阅读器渲染，不必为每个站点另写一套阅读界面。

管理员在「设置 → 在线书源」导入开源阅读 3.0（Legado）书源，用户在侧栏「在线书源」页搜索、在「发现」页按榜单分类浏览，点击书籍即可直接进入阅读器。

## 书源格式（开源阅读 3.0 / Legado）

唯一支持的书源类型是 `legado`，直接兼容 Legado 书源 JSON。实例配置保存在 `data/sources.json`，完整书源 JSON 存在实例的 `options.legadoJson` 中。核心字段：

| 字段 | 说明 |
| --- | --- |
| `bookSourceName` / `bookSourceUrl` | 书源名称与根地址 |
| `bookSourceType` | `0` 小说、`1` 漫画 |
| `enabled` / `enabledExplore` | 是否启用搜索 / 发现 |
| `searchUrl` | 搜索地址，支持 `{{key}}`、`{{page}}` 占位符 |
| `exploreUrl` | 发现分类，JSON 数组 `[{"title":..,"url":..}]` 或每行 `标题,地址` |
| `ruleSearch` | 搜索结果规则：`bookList` / `name` / `author` / `bookUrl` / `coverUrl` 等 |
| `ruleBookInfo` | 详情页规则：`name` / `author` / `intro` / `coverUrl` / `tocUrl` 等 |
| `ruleToc` | 目录规则：`chapterList` / `chapterName` / `chapterUrl` / `nextTocUrl` |
| `ruleContent` | 正文规则：`content`（图片地址列表会被识别为漫画页） |
| `header` / `bookSourceGroup` | 请求头、分组（含成人标记的分组会自动标为成人向） |

前端提供三种导入方式：订阅 URL（拉取书源列表）、粘贴 JSON（单个/数组/JSONL）、上传 `.json` 文件；按 `bookSourceUrl` 去重。也可在设置页手动粘贴单个书源 JSON 新增/编辑。

## 规则语法支持

规则引擎（`internal/source/rule.go`）支持：

- **JSOUP default**：`class.odd.0@tag.a@text`、`id.content@html`、`tag.div`、`children`
- **列表索引**：`class.item.1` / `tag.li[-1]`（最后一个）/ `tag.li[!0]`（排除第 0 个）/ `tag.li[1:3]`（区间）/ `tag.li!0`
- **CSS**：`@css:.name>a@text`（基于 cascadia）
- **XPath**：`@XPath://div/text()` 或直接 `//div/a/@href`
- **JSONPath**：`@json:$.data.books[*].title` 或 `$.title`（`[*]` 会归一化为 gjson 的 `.#`）
- **正则**：列表用 `:pattern`（捕获组 $1/$2），净化用 `##pattern##replacement`
- **连接符**：`&&` 合并、`||` 取首个非空、`%%` 交错
- **模板**：`{{key}}`、`{{page}}`、`{{page-1}}`、`{{baseUrl}}`、`{{java.encodeURI(key)}}`

### JavaScript 规则

`@js:`、`rule@js:`、`<js>…</js>` 都通过内置 goja 沙箱真正执行，脚本可读写 `result`、`key`、`page`、`baseUrl`、`book`、`cookie`、`source`、`java`、`org`，单条规则超时 8 秒。已实现的 API：

- `java.ajax/connect/get/post/ajaxAll`、`java.getString/getElement/getElements`、`java.setContent`
- `java.base64*`、`java.md5*`、`java.encodeURI*`、`java.timeFormat`、`java.put/get`
- `source.getKey/getUrl/getVariable/put`、`book.*`、`cookie.*`、`java.log/toast`（空实现）
- `org.jsoup.Jsoup.parse(...).select(...)`（`select/first/last/get/eq/size/text/html/outerHtml/attr`）
- 书源自带的 `jsLib` 会在规则引用到库内函数时按需加载

受限项：`java.createSymmetricCrypto`（不提供加解密）、`java.connect(...).raw()` 这类底层连接对象尚未模拟；`webJs`、`loginUrl`、`loginCheckJs` 等需要真实浏览器的字段不执行。未知字段在书源 JSON 中会被保留，便于往返编辑。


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
| POST | `/api/sources/import` | 管理员：导入书源（`json` 或 `subscription` 二选一） |
| POST | `/api/sources/import/file` | 管理员：上传书源 JSON 文件 |
| GET | `/api/sources/instances/:id/search?q=&page=` | 搜索 |
| GET | `/api/sources/instances/:id/explore` | 发现分类列表 |
| GET | `/api/sources/instances/:id/explore/:index?page=` | 按分类索引取书 |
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
