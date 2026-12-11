# NowenReader 改动总览

> 生成时间：2026-12-06 16:04（18:26 追加「客户端压缩 / 缓存全本 / 单本导出 / 页数字段」；19:05 追加「媒体库显示顺序」）
> 最近同步：2026-12-08 01:40 — 把 12-07 ~ 12-08 的 Calibre 书库、标签筛选计数、在线书导入一期/二期、书源面板性能与 NAS 部署同步进总览（详见「六~八」「二.11」「三」）
> 2026-12-09 增补：系列折叠视图（`seriesView=true`）新增系列级阅读进度 `progressRatio`，供客户端书架系列卡进度条使用（详见「十」）
> 2026-12-09 增补二：无真实封面时渲染「书名 + 作者 + 格式角标」默认封面（内嵌 Noto Sans SC 子集，详见「十一」）
> 2026-12-11 增补：新增哔咔（Bika）在线阅读源，漫画也能走在线搜索/阅读（详见「十二」）
> 基线：上游 `origin/main`（v1.2.6） → 本地 `main`
> 状态：领先上游 **56 个提交**，尚未推送；当前工作区 **49 个改动文件（+2,780 / −546）+ 23 个新增文件**未提交

---

## 一、总览数据

| 指标 | 数值 |
| --- | --- |
| 提交数 | 56（2026-12-03 ~ 12-06） |
| 变更文件 | 325 |
| 新增 / 删除行 | +47,623 / −19,071 |
| 新增 Go 包 | 3（`internal/source`、`internal/netproxy`、`internal/textconv`） |
| 新增前端页面 | 4（`/sources`、`/discover`、`/sources/discover/[id]`、`/online/[id]`） |
| 新增前端组件 | 12（含 `MetadataScrapePanel`、`FilterMoreRow`、`SourceManagementPanel`、`LibraryOrderCard`、`OnlineImportDialog` 等） |
| 新增前端 lib 模块 | 10（书源缓存、分组、在线书架、压缩参数等） |
| 新增数据库迁移 | 12-07 ~ 12-08 追加 6 个（57~60 Calibre 布局/锁定/系列、61 facets 覆盖索引、62 在线导入任务） |
| 新增接口（本次增量） | `GET /api/comics/:id/export`、`PUT /api/admin/library-order`、`POST/GET/DELETE /api/sources/import/:id` |
| 未提交追加改动 | 49 文件修改 **+2,780 / −546**，另有 23 个新增文件（20 代码/测试 + 1 部署配置 + 1 文档 + 1 调试 dump） |
| 工作区未提交 | 详见「四、未提交与注意事项」与「五~八、追加改动」 |

代码量分布（前 10）：

| 目录 | 文件 | 新增 | 删除 |
| --- | --- | --- | --- |
| `frontend/src` | 98 | +12,349 | −9,004 |
| `internal/source` | 47 | +10,869 | 0 |
| `internal/textconv` | 5 | +9,808 | 0 |
| `internal/service` | 55 | +5,082 | −5,099 |
| `internal/handler` | 57 | +3,978 | −4,297 |
| `internal/store` | 40 | +3,293 | −600 |
| `internal/archive` | 4 | +770 | 0 |
| `internal/config` | 3 | +638 | −37 |
| `internal/netproxy` | 3 | +518 | 0 |
| `frontend/scripts` | 3 | +67 | −9 |

> `internal/textconv` 与 `internal/source` 的绝大部分是字典表和新引擎代码，属于"一次性新增、后续少动"的部分。

---

## 二、按模块

### 1. 在线书源（Legado 3.0 引擎）— 本次最大改造

从"能导入书源"升级为可真正跑 Legado 规则的阅读引擎：

**引擎层（`internal/source`，47 个新文件）**
- 规则解析：`legado.go`、`jsrule.go`、`legado_import.go`、`legado_explore.go`
- JS 执行：`jsengine.go` 用 goja 沙箱执行 `@js:` 规则，`jsjsoup.go` 提供 Jsoup 桥，支持 `java` / `source` / `book` / `cookie` API
- 请求层：`fetch.go` 统一出站（支持字符串时间戳、自定义请求头、POST 搜索），`charset.go` 处理 GBK 等编码与 BOM 页面
- 正文：`chapter_body.go` 持久缓存正文，`chapter_prefetch.go` 后台预取与全本缓存
- 目录/正文分页、模板函数、`text` 步骤、默认规则按下标解析、排除索引
- 健康度 `health.go`、分组 `group_store.go`、按分组/书清理缓存 `cache.go`、实例管理 `instances.go`
- 聚合搜索、换源、相关度 + 命中源数排序、结果去重 `fetch_dedup`

**接口层**
- `handler/source_handler.go`、`routes_source.go`、`online_handler.go`
- 搜索走 SSE 流式返回；换源复用聚合缓存；打开书籍不再全源搜索
- 书源校验、导入时保留分组、每行可删除书源

**前端**
- `/sources`：三块可点击区块（书源管理 / 分组 / 搜索健康），书源按分组折叠、可手工增删分组
- `/discover` 与 `/sources/discover/[id]`：发现页按书源浏览
- `/online/[id]`：在线阅读器，章节正文缓存、预取
- 修复：书名被站点名覆盖、简介残留 HTML 标签/实体、BOM 页面整页规则失效、每章开头重复章节标题

### 2. 元数据刮削

- **Provider 接口化**：`service/metadata_provider.go` + `RegisterMetadataProvider`，新源只需实现接口并注册
- **成人源**：哔咔（`metadata_bika.go`）、禁漫（`metadata_jm.go`），带独立开关与线路
- **批量统一入口**：`/api/metadata/batch`、`/batch-selected`、`/batch-folder` 三个入口共用 `service.ScrapeOne`，结论统一转 SSE 事件
- **匹配度**：`MatchScore` / `PickBestMatch` 打分，只有 high 才自动写库，其余进"待确认"清单（status=review）
- **写回源文件**：`service/metadata_writeback.go` + `archive/write_metadata.go`，默认 `writeBack=true`；用入库后的合并结果写回，不是刮削原始值
- **读内嵌元数据**：`embedded_metadata.go` 解析 ComicInfo.xml / epub OPF；新入库自动读，历史作品可一次性回填
- **单本手动刮削**：`POST /api/metadata/apply` 支持字段级 `fields` 勾选；搜索接口每条结果带 `score`
- **UI**：详情页内嵌面板 `MetadataScrapePanel`（双栏、各自滚动、可收起）；设置页数据源独立开关；系列元数据取第一部作品

### 3. 出站代理（刮削 + 书源）

- 新增 `internal/netproxy`：`Transport(scope)` 按「场景 + 地址 + 名单 + 开关」指纹缓存，变更时关闭空闲连接
- 两个独立开关：`MetadataProxyEnabled`（刮削，nil=true）、`SourceProxyEnabled`（书源，nil=true）
- 支持 HTTP / SOCKS5 / SOCKS5H（标准库原生，无额外依赖）、绕过名单（等于或 `.后缀`）
- **本次搜索临时代理**：面板上的 Globe 开关走 `WithSessionProxy(ctx, addr)`，`sessionGuard` 读写锁独占，避免串到并发请求；无地址返回 400 `metadata_proxy_not_configured`
- SSRF 校验在"会走代理"时允许本地 DNS 失败放行，解析到私网仍拒绝
- 密码安全：GET 回显 `***` + `metadataProxyPasswordSet`，PUT 前还原真实密码
- 连通性测试 `POST /api/metadata/proxy-test`（只要求 Admin），拿到响应即算通，407 与传输层失败算不通
- 配置优先级：环境变量 `NOWEN_METADATA_PROXY` > 站点设置；配错时回退直连，不会把刮削打死

### 4. 阅读页画质压缩

- `archive.CompressPageImage`：等比缩放**不裁剪**，cwebp → ffmpeg → Go 原生 JPEG 三级兜底
- `CompressPageImageToTarget` 目标体积模式：按阶梯重编码（先降质到 45，再按 0.85/0.72/0.60/0.50/0.40 缩宽），首个达标即返回；目标是**上限**不是精确值
- 变体缓存目录 `readerCacheDir + "-c"`，压缩后不比原图小就回退原图
- 页面接口 `GET /api/comics/:id/page/:pageIndex?cz=1&cth=&cw=&cq=&ct=&orig=1`，响应头 `X-Page-Compressed` / `X-Page-Original-Size`
- 前端三态：`-1` 跟随站点 / `0` 关闭 / `>0` 指定，始终显式下发 `ct`
- **客户端独立开关**（未提交）：`pageCompressClientEnabled` 缺省关闭，与网页总开关互不影响；请求带 `?client=1` 或 `X-Nowen-Client: 1` 时只看这个开关，不带标识的网页阅读器仍看原总开关

### 5. 翻译系统

- 跳过同语言文本、翻译缓存批量落盘、引擎熔断、批量请求
- 标签翻译与正文翻译共用引擎；新增 `TranslationSettingsCard` 配置界面
- 批量翻译弹窗改用 portal 挂到 body，修复短视口顶部被裁切

### 6. 书库与详情页

- **筛选行统一**：分类 / 原作 / 标签统一用 `FilterMoreRow`——只有第一行放不下时才出现虚线「更多」按钮，点击在下方平铺展开
- **卡片标签**：标签两行折叠，`+N` 可点击弹出浮层（portal + fixed + `z-[80]`，实色 `--theme-popover`），悬停/聚焦/点击都能开，Esc 与点外关闭；删除旧的黑色渐隐遮挡
- **系列卡**：作者从系列名剥离、封面失效回退到第一部作品、分季标签数量按草稿统计、结构调整上下移修复
- **详情页**：元数据区块上移到阅读状态下方；分类改紧凑单行；类型标签可点击跳标签筛选；作者/出版社显示为胶囊标签；编辑态展示更多信息
- **阅读记录**：阅读历史与阅读统计合并为 `/history`（`?tab=stats`），`/stats` 保留重定向
- **媒体库顺序**（未提交）：设置页媒体库管理新增「显示顺序」卡，拖动或上下箭头调整，写入 `Library.sortOrder` 后全站统一生效
- **单本导出**（未提交）：`GET /api/comics/:id/export`，漫画现场打包 CBZ、cbz/zip 直传、epub 直传、txt 按章节生成 EPUB，详情页「开始阅读」下方新增导出下拉
- **页数与章节分家**（未提交）：漫画统计卡与编辑态显示「页数」，小说显示「章节」，中英文语言包同步
- **在线书缓存全本**（未提交）：书库里的在线书详情页新增「离线缓存」卡，可一键缓存全本并显示进度

### 7. 设置页重构

- 按「谁负责谁保存」拆成三个面板：站点（`SiteSettingsPanel`）、元数据与翻译（`MetadataSettingsPanel`）、阅读器（阅读偏好 + 管理员可见的 `PageCompressCard`）
- `PUT /api/site-settings` 字段全为指针、缺省不改，每个面板只提交自己负责的字段，避免互相覆盖
- 元数据面板内部再分四区：刮削 / 网络代理 / 语言标签 / 翻译引擎，默认收起数据源与成人源账号
- 保存条 `sticky bottom-3`，长页面不用滚到底
- 深链保持有效：`/settings?tab=metadata&highlight=scraperEnabled`
- 在线书源、扫描自动化两页统一到设置页样式：页头 + 说明段 + 分区切换（归类整理 / 入库排除 / 过滤条件 / 运行记录）

### 8. 繁简转换

- 新增 `internal/textconv`：TSCharacters 5,062 字 + TSPhrases 505 词（繁→简），STCharacters 4,029 字（简→繁，无词组表）
- 配置 `TagScript`：off / t2s / s2t，**只对入库写入生效**
- 标签走 `AddTagsToComic` → `normalizeTagNames`；流派走 `NormalizeGenreScript`
- 流派存在 `Comic.genre` / `ComicGroup.genre` 字符串列，不进标签表；`POST /api/tags/convert-script` 会顺带刷新这两列
- 标题视为原文，不转换

### 9. 移除 AI

- 提交 `22285a2`：119 个文件、−15,631 行
- 删除本地 AI、AI 推荐 / 搜索 / 流式 / 封面识别 / 标题推断 / 用量统计、AI 候选表、API Key 相关逻辑
- 保留翻译引擎（去掉 AI 依赖后独立工作）

### 10. 工程与部署

- 合并上游 v1.2.6 性能重构，同时保留"移除 AI"的定制
- 修掉 3 个在 Windows 上必失败的测试（缓存签名本身无问题）
- `.dockerignore` 瘦身：排除 `*.exe`、`.testrun/`、`backup/`、`*.log`、`docs/`、`*.md`，构建上下文 478MB → 约 22MB
- `Makefile` 新增 pro 目标：`docker-pro` / `docker-pro-push` / `docker-pro-multiarch` / `docker-up-pro` / `docker-down-pro` / `docker-logs-pro`，镜像名 `cropflre/nowen-reader-pro`
- `docker-compose.pro.yml`：服务 / 容器 / 镜像名统一带 `-pro`，宿主机端口 6680
- NAS 侧用「基于官方镜像 + 覆盖二进制」的轻量 Dockerfile，避免在 NAS 上重新 npm build

### 11. 近期增量（12-07 ~ 12-08，详情见「六~八」）

- **Calibre 漫画库**（详见六）：新增 `layout=standard|calibre` 与 `locked` 锁；按「作者 / 作品 / 文件」两层扫描并读 `metadata.opf`；缺 opf 或字段不全时用包内 ComicInfo.xml / epub OPF 兜底；原作（publisher）改成标签行首的 chip 可点击筛选；标签筛选显示数量并按数量倒序。
- **大库切换卡顿**（详见六）：迁移 61 覆盖索引把 facets 从 0.70s 降到 0.25s（11,628 本库）；前端筛选行加渲染上限，chip 从 6,558 个降到约 44 个——这是「切库鼠标卡」的真正主因。
- **在线书 → 本地书库导入**（详见七、八）：章节缓存合并成 TXT / EPUB 后写入目标书库并增量扫描入库，在线版本保留；迁移 62 记录进度；Calibre 布局库、漫画书库、锁定库均拒绝。
- **EPUB 元数据**（详见八）：`writeEPUB` 补 publisher / description / date / subject / language / 封面 / nav.xhtml，封面页排 spine 首位；在线导入与 `/export?format=epub` 两条路径都传全量元数据。
- **书源面板性能**（详见八）：编辑表单状态下沉子组件；移动分组 / 启停改为就地更新，不再为一条改动重拉近 1MB 的书源列表，这是「移动分组最卡」的根因。

---

## 三、部署状态

| 实例 | 镜像 | 端口 | 状态 |
| --- | --- | --- | --- |
| 官方版 | `cropflre/nowen-reader` | 6680 → 3000 | 运行中（未改动） |
| 定制 pro | `cropflre/nowen-reader-pro` | 6681 → 3000 | 运行中；当前跑本地交叉编译的 `dev` 二进制（Go 1.23.4, linux/amd64） |

- **同版本**：本地 5080 与 NAS 6681 均为前端 bundle `index-DpL1ijI6.js`，后端含迁移 57~62（NAS 启动日志显示 migration 62 已应用），`/api/health` 均 200
- NAS 于 2026-12-08 01:39 完成升级：交叉编译 `GOOS=linux GOARCH=amd64 CGO_ENABLED=0` → `unc file upload --on-conflict replace --yes --verify` 覆盖 `/volume1/docker/nowen-reader-pro/nowen-reader` → `unc docker compose restart --yes nowen-reader-pro`；旧二进制备份在 `/volume1/docker/nowen-reader-pro/backup/nowen-reader`
- 升级沿用 compose 只读挂载 `./nowen-reader:/app/nowen-reader:ro`：替换宿主机二进制 + 重启容器即可，不必重建镜像
- `unc` 在 Git Bash 里访问 `/volume1/...` 必须加 `MSYS_NO_PATHCONV=1`，否则路径被转成 `PortableGit\volume1\...` 报权限错；`unc file cat` 返回 base64（`items[0].data.data`）
- NAS 上「允许客户端按需请求压缩」默认关闭，需要时在设置页打开

---

## 四、未提交与注意事项

**工作区（2026-12-08 01:40，`git status --short`）**
- **49 个已改未提交**（`git diff --stat`：+2,780 / −546）＋ **23 个未跟踪**；提交数仍为 56，未 push
- 后端已改（27）：`internal/{config,model,archive,handler,service,store}` 下文件（扫描器元数据优先级、facets 排序、封面缩略图、书库/所有权/删除守卫、元数据写回、系列与统计等）
- 后端新增（18）：`service/{calibre,export,online_import}{,_test}.go`、`handler/{comic_export,source_import_handler,publishers}.go`、`store/{library_lock,library_lock_test,library_order_test,online_import,migrate_calibre_layout,migrate_calibre_no_series,migrate_facet_index,migrate_online_import,publisher_store}.go`
- 前端已改（19）：`app/{books,comic/[id],online/[id],series/[id],tag-manager}/page.tsx`、`components/{ComicCard,FilterMoreRow,PublisherFilter,TagFilter,SourceManagementPanel,LibraryManagementPanel,PageCompressCard,DuplicateDetector}` 与 `library-book-card.css`、`api/{libraries,sources}.ts`、`hooks/useSiteSettings.ts`、`lib/i18n/locales/{zh-CN,en}.ts`
- 前端新增（2）：`components/{LibraryOrderCard,OnlineImportDialog}.tsx`
- 工程/文档：`.dockerignore`、`Makefile`、`docker-compose.pro.yml`、`docs/{API,LOCAL_CHANGES}.md`；`all.json`（12-05 curl 调试 dump）故意不入库

**已知问题**
- `internal/archive` 的 `TestThumbnailConcurrentLazyMigrationNoENOENT` 在 Windows 上稳定失败（文件锁竞争），属既有问题，与业务改动无关
- 后台启动 `exit 127` 是部署时旧服务进程被主动结束的正常退出码，`mv` 已成功；以 `/api/health` 与实际 bundle 为准，`exit 1` 才多半是端口占用
- NAS 容器重启第 1 秒偶发 `scanner-bulk-create-with-source failed: no such table: Comic`，扫描器抢在 schema 就绪前运行所致，紧随的 quick-sync 会恢复，与本次改动无关
- 在线书导入的「真实抓章节 → 合并 → 入库」整条链路未能在本机 E2E：本机启用的小说源均不可达；合成器之后的路径已用单测 + 临时库验证
- Calibre 布局只认「作者 / 作品 / 文件」两层目录，库根散装文件会被忽略（撤销原作补齐时确认的既有行为）
- `main` 领先 `origin/main` 56 个提交，尚未 push

---

## 五、2026-12-06 追加改动（未提交）

### 1. 客户端可独立请求画质压缩

- 新增站点开关 `pageCompressClientEnabled`（缺省关闭），与网页端 `pageCompressEnabled` 相互独立。
- 客户端带 `?client=1` 或请求头 `X-Nowen-Client: 1` 时，是否压缩由该开关决定，不再受网页总开关约束；`cz/cth/cw/cq/ct/orig` 仍按范围钳制。
- 设置页「阅读页画质压缩」卡新增第二个开关，参数区在两个开关任一开启时显示。
- 接口文档补全压缩参数表与客户端用法（`docs/API.md`）。

### 2. 书库里的在线书也能缓存全本

- `/comic/[id]` 的在线书分支新增「离线缓存」卡：已缓存章节数、任务进度、缓存全本、取消任务。
- 进度只在任务运行时每 2 秒轮询，任务结束自动停止；复用 `/api/sources/chapters/cache/:id`，与在线详情页共用同一份缓存。

### 3. 单本导出

- 新接口 `GET /api/comics/:id/export?format=auto|cbz|epub|txt|original`，按书库 `canDownload` 权限校验。
- 漫画：图片目录现场打包 CBZ（图片按原顺序、Store 不二次压缩），zip/cbz 直传。
- 书籍：epub 直传；txt 按章节现场生成 EPUB（mimetype + container + OPF + NCX + 章节 XHTML）；其它格式给原文件。
- 文件名按标题生成，中文走 RFC 5987；支持 Range，前端用 1 字节探测请求先校验权限/格式，再由浏览器直下，避免大文件进内存。
- 前端在详情页「开始阅读」下方新增「导出」下拉，按类型显示 CBZ / EPUB / TXT / 原文件。

### 4. 漫画显示页数、小说显示章节

- 详情页统计卡与编辑态「文件信息」按 `isNovelComic` 切换：漫画「页数」、小说「章节」。
- 语言包 `zh-CN.ts` / `en.ts` 同步（`comicDetail.pages`：页数 / Pages）。

### 5. 媒体库可调整显示顺序

- 新接口 `PUT /api/admin/library-order`（body `{"ids":[...]}`）：按传入顺序写 `sortOrder`，未列出的书库按原顺序追加到末尾，返回重排后的完整列表。路径故意独立于 `/admin/libraries/:id`——Gin 路由树不允许静态段与 `:id` 并列。
- 设置页「媒体库管理」新增「显示顺序」折叠卡：行内拖动（HTML5 draggable）或上下箭头调整，每次变动立即保存，失败回滚并提示；桌面拖动、触屏/键盘用箭头。
- 因后端所有书库查询统一按 `sortOrder, name` 排序，一处调整即同步到书库页顶部标签、上传选择器、权限列表与合集书架。
- 此前所有书库 `sortOrder` 都是 0，实际按名称排；保存一次后按显式序号固定。

### 6. 改动文件

| 文件 | 性质 | 内容 |
| --- | --- | --- |
| `internal/config/config.go` | 改 | 新增 `PageCompressClientEnabled` 与 `GetPageCompressClientEnabled()` |
| `internal/handler/images.go` | 改 | `parsePageCompressOptions` 区分客户端标识，走独立开关 |
| `internal/handler/settings.go` | 改 | `pageCompressClientEnabled` 读 / 写（指针字段，缺省不改） |
| `internal/handler/routes_comics.go` | 改 | 注册 `GET /api/comics/:id/export` |
| `internal/handler/comic_export.go` | 新 | 导出接口：权限校验、格式选择、Range 探测、RFC 5987 文件名 |
| `internal/service/export.go` | 新 | `PlanExport` / `BuildCBZFromDir` / `BuildEPUBFromTxt` / `SanitizeExportName` |
| `internal/service/export_test.go` | 新 | CBZ 打包、TXT→EPUB 结构、文件名清洗 |
| `frontend/src/components/PageCompressCard.tsx` | 改 | 第二个开关，参数区随任一开关开启 |
| `frontend/src/hooks/useSiteSettings.ts` | 改 | 类型与默认值补 `pageCompressClientEnabled` |
| `frontend/src/app/comic/[id]/page.tsx` | 改 | 导出下拉、离线缓存卡、页数/章节切换 |
| `frontend/src/lib/i18n/locales/{zh-CN,en}.ts` | 改 | `pages` 文案与类型 |
| `internal/store/library_store.go` | 改 | 新增 `ReorderLibraries`，事务内写序号，未列出者追加末尾 |
| `internal/handler/library_handler.go` | 改 | `ReorderLibraries` 处理器，空 `ids` 返回 400 |
| `internal/handler/routes_library.go` | 改 | 注册 `PUT /api/admin/library-order`（Admin） |
| `internal/store/library_order_test.go` | 新 | 全量顺序、部分 ID 补尾、非法/重复 ID 三个用例 |
| `frontend/src/components/LibraryOrderCard.tsx` | 新 | 顺序卡：拖动 + 上下箭头 + 立即保存/回滚 |
| `frontend/src/components/LibraryManagementPanel.tsx` | 改 | 挂载顺序卡，重排后直接替换列表 |
| `frontend/src/api/libraries.ts` | 改 | `reorderLibraries()`，成功后广播书库变更 |
| `docs/API.md` | 改 | 压缩参数表 + 客户端用法 + 导出接口 + 书库排序接口 |

**验证**：`go build ./...`、`tsc -b`、前端 `build:all` 通过；`go test ./internal/config ./internal/handler ./internal/service` 全绿；导出单测覆盖 CBZ 打包、TXT→EPUB、文件名清洗；实测网页总开关关闭时普通请求返回原图（`X-Page-Compressed: 0`）、`client=1` 仍压缩（`1`）；CBZ 与 EPUB 导出均返回 206 + 正确 Content-Type 与中文文件名；书库反序保存后 `sortOrder` 与 `/api/libraries/accessible` 顺序同步变化，空 `ids` 返回 400，未知 ID 被忽略，`go test ./internal/store -run TestReorderLibraries` 三个用例通过。

---

## 六、Calibre 漫画库支持（未提交）

- 媒体库表单新增「目录布局」：`standard`（默认）与 `calibre`；**没有自动识别**，旧库里的 `auto` 在迁移 59 中统一改写为 `standard`，扫描时也不再按目录特征自动切换。
- Calibre 布局按 `作者 / 作品名 / 漫画文件` 两层目录扫描，读取同目录 `metadata.opf`（`internal/archive/epub_reader.go` 导出 `ParseOPFMetadata`）写入标题、作者、出版社（前端显示「原作」）、简介、语言、年份与分类；封面优先使用 `cover.jpg` / `.jpeg` / `.png`，独立生成缩略图缓存，失效时回退包内首页。
- 书库新增 `locked` 开关：开启后拦截元数据写回原文件、目录整理移动原文件、删除原文件（含批量与系列删除）。标准书库默认不锁定；**切换到 Calibre 时默认锁定**，切回标准时默认解除，界面可手动覆盖。
- 数据库迁移 57/58/59/60：`layout` 列（默认 `standard`）、`locked` 列（默认 0）、删除 auto 触发器并把历史 `auto` 归一为 `standard`；触发器只允许 `standard` / `calibre`；布局变更纳入系列源修订，并强制重建一次。
- **Calibre 书库不再按文件夹生成系列**：每次重建系列时清空该库所有系列关系（含历史人工锁定系列），每本漫画都是独立作品；标准漫画库、小说库的系列深度逻辑保持不变。Calibre 书库的作品深度固定为 1，前端不再显示该选项。
- 书库卡片显示「原作」：元数据行保持 `作者 · 页数`（整行单行省略），原作改成标签行最前面的描边 chip（`library-book-publisher`，accent 描边 + accent 文字，与实色标签区分）。chip 可点击按原作原地筛选，`max-width:100%`、`text-overflow:clip`（截断不出省略号），`title` 只挂原作本身，hover 只显示完整原作名。该行渲染条件已加上「有原作也渲染」，没有标签的书同样能看到原作。`apiToComic` 透传 `publisher`，`books/page.tsx` 新增 `handleCardPublisherClick`。
- **大库切换性能（后端）**：迁移 61 新增覆盖索引 `Comic_lib_content_publisher_idx`（`libraryId, contentType, id, publisher`）。书库列表计数与筛选行 `facets` 的 base CTE 只需要这四列，此前每行都要回表。实测 11,628 本的 Calibre 书库：`GET /api/library/facets` 0.70s → 0.25s，`GET /api/comics?seriesView=true` 0.32s → 0.14s；1300 本时两者均在 10ms 级。
- **大库切换性能（前端，卡顿主因）**：筛选行原本把 facets 里的**全部**选项都渲染成 chip —— 该库 3,964 个标签 + 2,594 个原作，一次切换书库要排 6,500 多个 flex item，主线程被占满，表现为鼠标都卡。现在：
  - `FilterMoreRow` 新增 `rowLimit`（默认 24）与 `panelLimit`（默认 200），单行只渲染前 N 个，面板最多 200 个并显示「选项较多，仅显示部分结果」提示；
  - `TagFilter` 单行最多 24 个、面板/搜索结果最多 150 个；
  - `PublisherFilter` 单行最多 20 个，面板加搜索框（`publisherFilter` 文案：原作/搜索原作），面板最多 120 个；
  - **标签筛选显示数量并按数量倒序**：`facetTags` 的 `ORDER BY` 由名称改为 `count DESC, name COLLATE NOCASE`（`count` = 命中作品数，`COUNT(DISTINCT comicId)`）；`TagFilter` 入参从 `allTags: string[]` 改为 `tags: FacetItem[]`，chip 末尾用与原作一致的小号数字显示数量，`title` 带「名称（数量）」；不在当前范围内但已选中的标签仍置顶显示（数量按 0 处理，不显示数字）。
  - 「更多」按钮改为**始终占位**、不需要时 `invisible`：按需挂载/卸载会让行宽变化导致溢出测量翻转，存在渲染死循环风险。
  - 结果：切库时筛选行渲染的 chip 从 6,558 个降到约 44 个。
- **入库元数据优先级（Calibre 缺 opf 的兜底）**：新增 `service.ResolveImportMetadata`（`internal/service/calibre.go`），`enrichNewImportsWithEmbeddedMetadata` 统一走它：
  - 作品目录有 `metadata.opf` → opf 优先；
  - **没有 opf（或 opf 解析失败）→ 整份改用漫画内部元数据**（epub 的 OPF / 包内 `ComicInfo.xml`），标题也随之改为内部元数据标题；
  - opf 存在但个别字段为空（常见：只有 `dc:title`，缺 `dc:creator` / `dc:publisher`）→ 用内部元数据**只补空字段**，opf 已有值不动；
  - 标题不参与字段补齐：Calibre 同一作品目录多文件时标题已拼过卷名，避免被内部标题打平。
  - 站点设置关闭「自动读取本地元数据」时整条链路仍然跳过。
- 主要文件：`internal/service/{calibre,scanner,series}.go`、`internal/store/{series_store,library_facets,publisher_store,migrate_calibre_layout,migrate_calibre_no_series,migrate_facet_index,library_lock}.go`、`internal/archive/{epub_reader,thumbnail}.go`、`internal/handler/{library_handler,ownership_reconcile_middleware,publishers}.go`、`frontend/src/components/{LibraryManagementPanel,FilterMoreRow,TagFilter,PublisherFilter,ComicCard}.tsx`、`frontend/src/app/books/page.tsx`、`frontend/src/components/library-book-card.css` 及对应测试。

---

## 七、在线书 → 本地书库导入（一期，未提交）

把在线书源的整本书合并成一个本地文件写进指定书库，再走常规扫描入库。在线版本保留（用户确认）。

- **格式**：一期支持文字章节合并成 `TXT`（纯文本）或 `EPUB`（复用 `export.go` 里的 `writeEPUB`，最小 EPUB3 + NCX）。图片章节（漫画源）明确拒绝并返回提示，CBZ 合并留到后续。
- **内容来源**：优先读本地章节缓存（`OnlineChapterCache`），缺的才调 `source.Manager.Content` 抓；抓到的顺手写回缓存，重试或再次导入都不用重复请求源站。缓存无外键，未加入在线书库的书也能用。
- **落盘规则**：写目标书库根目录 `书名.txt|.epub`（`sanitizeExportName` 清洗，同名自动加 ` (2)`），先写临时文件再 `rename`，避免半成品被扫描看到。**Calibre 布局库直接拒绝**（只扫两层目录，根目录文件会被忽略）；锁定库（`IsLibraryLocked`）拒绝；用户需对目标书库有 manage 权限。
- **入库与元数据**：写完后 `SyncLibraryByID` 增量扫描，新作品 id 用 `store.PathToID(libraryID, relPath)` 反推，再把在线元数据（标题/作者/简介/标签）用 `applyEmbeddedMetadataToComic` 补上——TXT 没有内嵌元数据，扫描器读不到，这一步不能省。缺章时在简介末尾注明「N 章抓取失败」。
- **任务与进度**：新增迁移 62 `OnlineImportJob`（key 是 virtualId），记录 status/stage/total/done/failed/format/libraryId/targetPath/newComicId/message；内存里另有实时快照，每章不都写库（>30 章时每 10 章落一次）。同书重复发起会返回正在跑的任务，不重复抓取。
- **接口**：`POST /api/sources/import/:id`（body `{libraryId, format}`）、`GET /api/sources/import/:id`、`DELETE /api/sources/import/:id`（取消，已写盘的缓存保留）。写文件要求 `UserCanManageLibrary`。
- **前端**：`components/OnlineImportDialog.tsx`（选书库/格式、进度条、完成跳转新作品），入口在 `app/online/[id]`（小说详情）和 `app/comic/[id]`（在线小说作品详情）的「缓存全本」旁边；i18n 新增 `onlineImport` 命名空间（zh-CN 两处 + en.ts）。
- 主要文件：`internal/service/online_import.go`、`internal/store/online_import.go`、`internal/store/migrate_online_import.go`、`internal/handler/source_import_handler.go`、`internal/handler/routes_source.go`、`frontend/src/components/OnlineImportDialog.tsx`、`frontend/src/api/sources.ts`、`frontend/src/app/online/[id]/page.tsx`、`frontend/src/app/comic/[id]/page.tsx`。
- **已修正（二期）**：EPUB 现在带全量 OPF 元数据与封面，见第八节；目标书库列表已排除漫画书库（后端同样拒绝）。
- **已知限制**：不做阅读进度/书签迁移（在线与本地是两条记录）；不做批量导入；重复导入靠同名文件序号，不是标题查重。

---

## 八、EPUB 元数据补全与设置页书源面板性能（二期，未提交）

### 1. EPUB 元数据（Calibre 布局的 `metadata.opf` 写回不做）

`writeEPUB` 从「最小 EPUB3」升级为「带全量 OPF 元数据 + 封面 + nav」：

- 签名改为 `writeEPUB(out, chapters, epubMeta)`；`epubMeta` 含 title/author/publisher/description/language/year/subjects/cover，空字段整条省略，所以最小用法（只有标题作者）行为不变。
- OPF 写入 `dc:creator`（附 `marc:relators: aut`）、`dc:publisher`、`dc:description`、`dc:date`、多个 `dc:subject`（去空去重，上限 20 个）、`dcterms:modified`、`<meta name="cover">`。
- 封面：只接受 jpeg/png/gif（`epubCoverExtension`，按文件头判断；webp/avif 会让部分阅读器整本打不开，直接不带封面）。封面图以 `properties="cover-image"` 进 manifest，另生成 `cover.xhtml` 放在 spine **最前**。
- 新增 `nav.xhtml`（EPUB3 必需，之前只有 NCX，EPUBCheck 会报错）与 `properties="nav"` 条目。
- 两条路径都传全量元数据：在线导入取 `LoadOnlineCover` 的封面 + 在线简介/标签；`/export?format=epub`（TXT→EPUB）走 `epubMetaFromComic`，字段取自作品记录，封面用 `GetComicThumbnail`。

### 2. 导入目标书库排除漫画书库

- 前端 `OnlineImportDialog`：`writableLibraries` 增加 `lib.type !== "comic"`，默认选中优先 `type === "novel"`；`noLibrary` 文案补上「漫画书库」。
- 后端 `StartOnlineImport`：`lib.Type == "comic"` 直接返回「漫画书库不支持导入文字书籍，请选择小说书库或综合书库」，与上传接口的扩展名白名单口径一致。

### 3. 设置页「在线书源」书源列表操作卡顿

- **编辑表单**：`SourceManagementPanel` 里的内联表单抽成 `SourceEditorSection`，`form` 状态下沉到子组件。原来书源 JSON（单个几百 KB）每敲一个字符都会触发父组件重渲染，连带 108 个书源的分组列表一起重算；现在按键只重渲染表单本身。表单同时挪到列表**上方**并 `scrollIntoView`，编辑时隐藏列表（108 个源一整屏没必要留在下面）。
- **移动分组 / 启停**：以前每次都 `await load()`，重新拉 `fetchSourceCatalog + fetchSourceInstances + fetchSourceCacheStats`（实例里带每个源完整的 legado JSON，合计近 1MB）再整页重算——这是「移动分组最卡」的根因。改为成功后 `patchInstance` / `patchInstancesByGroup` 就地改本地状态；整组启停、恢复校验失败组同理；重置健康记录只重拉 `fetchSourceHealth`。
- 结构变动（新建/重命名/删除分组）仍走 `load()`，因为分组清单来自服务端。

- 主要文件：`internal/service/export.go`、`internal/service/online_import.go`、`internal/service/export_test.go`、`frontend/src/components/OnlineImportDialog.tsx`、`frontend/src/components/SourceManagementPanel.tsx`、`frontend/src/lib/i18n/locales/{zh-CN,en}.ts`。

---

## 九、提交清单（56）

> 由新到旧。

```
f559abf fix(ui): 折叠标签浮层可点，分类/原作/标签筛选行统一「更多」
744a4fe feat(settings): 设置页按职责拆分，各面板独立保存、分区切换
f732c7d feat(metadata): 刮削与书源出站代理、本次搜索临时代理、流派繁简归一
dadcaa4 feat: 书库筛选重构、刮削系统重做与阅读页画质压缩
3542ebf fix(frontend): 合并后收尾——SSE 搜索补 apiPath、测试适配本地定制
e49fbc7 merge: 上游 v1.2.6 性能重构（保留移除 AI 的改动）
7377928 feat(library): 系列卡作者剥离、标签两行折叠、翻译校验与防护
f97afc9 fix(ui): 批量翻译弹窗改用 portal 挂到 body
0a19ff7 fix(ui): 批量翻译弹窗在短视口中顶部被裁切
22285a2 refactor: 移除全部 AI 相关代码
90e4bfc feat(translate): 翻译系统优化——跳过同语言、缓存批量落盘、引擎熔断、批量请求与配置界面
796ba5e feat(filter): 原作（出版社）标签可点击筛选
ccbc397 style(comic): 出版社显示为「原作」胶囊标签
145c798 style(comic): 元数据作者改为与类型一致的胶囊标签
8380c4f fix(series): 系列封面指向失效作品时回退到第一本
4c25c24 feat(settings): 自动读取本地元数据开关
0e76424 feat(comic): 元数据编辑态展示更多信息
58860bd feat(import): 历史作品内嵌元数据一次性回填
076640c feat(metadata): 元数据可反向写入原文件
64911e3 feat(import): 新入库自动读取 ComicInfo.xml / epub OPF 元数据
15e2a36 fix(series): 分季标签数量按草稿统计，移动后立即同步
8df849f fix(categories): 分类不再被自动重置为默认
0dbe790 fix(series): 结构调整上下移无效
f62d741 feat(detail): 作品详情页分类改为紧凑单行并移到元数据之前
0ddfa27 feat(series): 删除系列标签区块、精简分类样式并上移到元数据之前
55b3dd0 feat(series): 阅读/删除按钮移到封面下，系列元数据改用第一部作品
b831517 feat(metadata): 类型值写入标签系统，类型标签跳标签筛选
507ee4f fix(api): 逻辑书架接口补上作者与类型过滤
35c381b feat(detail): 类型标签可点击筛选、删除详情页标签区、编辑元数据支持回车输入
104b643 fix(ui): 元数据操作按钮紧跟数据来源靠左排列
b56ee32 详情页元数据：操作按钮从卡片顶部移到「数据来源」同一行靠右
6b59910 作品详情页：元数据详情区块上移到阅读状态下方
a23c274 网页端移除格式版本与文件目录区块及多格式合并功能
776c360 搜索健康页每行新增删除书源
468aa94 设置页在线书源改为三块可点击区块，并新增搜索健康页
2d1598f feat(source): 在线书源页加横向区块菜单、书源按分组折叠、分组可手工增删
795ca5d fix(source): 搜索页与发现页的分组下拉常显，并补回导入时丢掉的分组
97d35cc feat(source): 相关度排序、书源健康度、分组选择与缓存按书清理
ef84091 fix(source): 搜索结果简介剥掉 HTML 标签与实体
c38e520 fix(source): 换源复用聚合搜索缓存，搜索结果在刷新/返回后保留
cf1b77c test: 修掉三个 Windows 上必失败的测试，缓存签名本身没问题
ce6632d fix(source): 默认规则索引按列表下标解析，补齐 Jsoup 桥与排除索引
2bb3416 feat(source): 真正执行 @js: 规则（goja 沙箱 + java/source/book/cookie API）
5b2e080 feat(source): 补齐 Legado 目录/正文分页、POST 搜索、模板函数与 text 步骤
cc3f7e2 fix(reader): 去掉每章正文开头重复的章节标题与脚本垃圾
5a73439 fix(source): 书名再也不会变成网站名，修好 BOM 页面整页规则失效
72a6682 fix(online): 书名不再被站点名覆盖，搜索结果按命中源数排序
41aa311 feat(search): 流式实时搜索、搜索记录、书源分组与标题修复
7420d5f feat(online): 在线书库过滤漫画，仅保留小说
0987eb3 feat(online): 章节正文持久缓存、后台预取与全本缓存
cccc974 perf(online): 打开书籍不再全源搜索，换源改为点击触发
fc5135d feat(source): 全源聚合搜索、换源、书源校验与在线书缓存
6c2b874 feat(library): 在线书源书籍可加入独立的「在线书源」书库
0b5b597 fix(source): 兼容书源字符串时间戳并透传自定义请求头
5545088 refactor(source): 切换到开源阅读3.0(Legado)书源并新增发现页
ca36706 feat: 在线书源、元数据点击跳转、刮削增强与系列信息编辑
```

---

## 十、系列级阅读进度 `progressRatio`（2026-12-09，未提交）

**背景**：客户端书架走 `seriesView=true`，同系列折叠成一条 `series-<id>`。卡片底部进度条此前只能拿到 `completedItemCount / itemCount`（已**读完**的卷数 / 总卷数），读到一半的卷不计入，结果是「打开翻过几页」的系列进度恒为 0、进度条不出现。要求改成按「已读话数的进度」显示。

### 1. 后端改动（`internal/store`，2 个文件）

- **`series_store.go`**
  - `SeriesSummary` 新增字段 `ProgressRatio float64`，JSON 名 `progressRatio`；口径 = `Σ(各卷 lastReadPositionRatio) / itemCount`，钳在 0–1。与 `completedItemCount` 并存，互不替换。
  - `seriesSummariesByIDs` 的 `GROUP BY` 聚合查询新增一列 `COALESCE(SUM(<ratio>), 0)`：
    - 带 `userID`：`COALESCE(ucs."lastReadPositionRatio", 0)`（`UserComicState`）
    - 无 `userID`：`c."lastReadPositionRatio"`
    - 与原查询的 `statePage` / `stateStatus` 共用同一套 `fmt.Sprintf` 参数位，Scan 到局部变量 `ratioSum` 后除以 `ItemCount`。
  - `GetSeriesDetail` 用同一口径在内存中汇总（`accumulate` 同时算 `completed` 与 `ratioSum`），保证系列详情页与书架一致。
  - 新增 `clamp01` 辅助函数。
- **`shelf_page.go`**
  - `seriesShelfItem` 把 `summary.ProgressRatio` 透传到 `ComicListItem.LastReadPositionRatio`——该列对系列条目此前恒为 0，客户端的 `ComicBrief.progress` 本来就优先读它，因此不需要改接口契约。

### 2. 口径示例

某 3 卷系列：卷 1 读到 1/128、卷 2 读到 2/78、卷 3 未读
→ `(0.0078 + 0.0257 + 0) / 3 ≈ 1.1%`，书架显示一小段；
三卷读完 → 100%；三卷都没打开过 → 0，客户端不画进度条。

### 3. 兼容与性能

- 不改表结构、不加迁移、不新增接口；只是原有聚合查询多一个 `SUM`，书架列表耗时无可感知变化（9 本库 20ms 内）。
- `GET /api/comics?seriesView=true` 仅新增一个 `progressRatio` 字段，老客户端忽略即可；未升级 app 时仍用 `completedItemCount` 口径。
- 需要重编二进制并重启服务（替换 `nowen-server.exe`，`PORT=5080`）；纯 SQL/序列化改动，无数据回填。

### 4. 验证

- `go build ./...` 通过，`gofmt` 无差异；重启后 `/api/auth/login` 200。
- `GET /api/comics?seriesView=true&page=1&pageSize=40`：`series-ser_e08c1ecab099c767295a`（杜鹃之女，3 卷，读完第 1 卷、第 2 卷读到 2/78）返回 `lastReadPositionRatio = 0.3419`（= `(1 + 0.0256 + 0) / 3`），`completedItemCount = 1`；同页单本条目仍为 0（单本用各自阅读进度，不走这套口径）。
- 客户端（`C:/nowen-reader-app`，不在本仓库）：`lib/core/models.dart` 的 `SeriesSummary` 增加 `progressRatio` 解析，`progress` getter 改为「有 `progressRatio` 用它，否则回退 `completedItemCount / itemCount`」，兼容老后端；产物 `NowenReader-PRO-m48.apk`，模拟器实测系列卡与系列详情页头图均为 34%。

> **2026-12-09 更正**：该提交最初在「无登录用户」分支引用了 `Comic."lastReadPositionRatio"`，但该列只存在于 `UserComicState`，导致 `GET /api/comics?seriesView=true` 在匿名/无 userID 场景报 `no such column`，`internal/handler` 3 个系列测试失败。已改为 `MIN(1.0, lastReadPage/pageCount)` 估算，并在 `GetSeriesDetail` 的 `accumulate` 里加同样的页码兜底；`internal/...` 全量测试恢复通过（仅剩 Windows 既有的 `TestThumbnailConcurrentLazyMigrationNoENOENT`）。

---

## 十一、无封面默认文本封面（2026-12-09）

**背景**：TXT/无内嵌封面的 EPUB、提取封面失败的 PDF、以及源站没有封面的在线书，此前只能显示「深色底 + 格式标签」的占位图（`generateSimpleTextCover`，点阵字、不支持中文），列表里全是同款色块，认不出是哪本书。

### 1. 渲染器（`internal/archive/text_cover.go`，新增 591 行）

- `RenderTextCoverPNG(title, author, format, w, h)`：绘制深色渐变底 + 书名（自动折行、逐级缩字号）+ 装饰短线 + 作者 + 左下角格式角标。
- 字体通过 `go:embed` 内嵌 `assets/fonts/NotoSansSC-Cover.ttf`（Noto Sans SC 子集：ASCII + GB2312 + Big5 常用字 + 日文假名，wght=500，约 3.1MB），运行期不依赖系统字体，Windows/Linux/NAS 表现一致；`LICENSE.txt` 随附（OFL）。
- 8 套深色配色按「书名|作者」哈希稳定选取，避免整屏同色；`fitTitle` 从大到小试字号直到塞进 4~5 行，超长标题末尾省略号；`wrapCoverText` 拉丁词优先在空格断行、CJK 逐字断行；`normalizeCoverText` 去掉控制字符与 emoji 变体选择符（字体无字形会变豆腐块）。
- 纯标准库 + `golang.org/x/image`，无 cgo、无外部进程。

### 2. 接入点（3 处）

- `internal/archive/thumbnail.go`：新增 `GenerateThumbnailWithMeta`，`generateTextCover` 改为 variadic `meta ...TextCoverMeta`，优先走新渲染器，失败才回退旧的 `generateSimpleTextCover`（保留为兜底）。
- `internal/service/comic_parser.go` `GetComicThumbnail`：查作品取 `Title`/`Author` 传给缩略图生成。
- `internal/handler/images.go` `generateAndSaveFirstPageCover`：同上，重建封面时带上书目信息。
- `internal/handler/online_handler.go`：`serveOnlineThumbnail` 在源站也没有封面时调 `renderOnlineDefaultCover` 临时渲染，**不落盘**（避免以后源站有封面被占位图挡住）。

### 3. 旧缓存自动重建

- 新封面 PNG 在 IHDR 后插入 `tEXt` 块写入标记 `nowen-text-cover-v2|标题|作者`（`tagTextCoverPNG`）。
- 缓存命中时：若是 PNG 文字封面且（PDF 类型 或 没有 v2 标记），删除旧文件重新生成 —— 升级后旧版纯色占位图会自动换成带书名的样式，用户无需手动清缓存。

### 4. 验证

- `go build ./...`、`go test ./internal/archive ./internal/handler ./internal/service` 通过。
- 样例图（400×560）实测：中文短/长标题自动折行、英文按单词断行、无作者时排版协调、1080×640 宽幅正常；TXT 书「大奉打更人」接口返回 400×560 PNG（19KB，带 `nowen-text-cover-v2` 与书名/作者），有真实封面的 CBZ/EPUB 仍返回 JPEG 不受影响。
- 二进制从 51MB 增至 54.6MB（内嵌字体约 3.1MB）；已替换本机 `nowen-server.exe` 并重启（`PORT=5080`）。


## 十二、哔咔（Bika）在线阅读源（2026-12-11，未提交）

**背景**：此前 `/api/sources` 只支持 Legado 文字书源，且 `SearchAll` 明确把 `type=comic` 的结果过滤掉，漫画只能本地导入。这一版把「漫画源」变成一等公民。

### 1. 新增 `internal/source/bika.go`（约 930 行）

- 实现 `source.Provider`：`Descriptor/Search/Detail/Manifest/Content/Image`，能力 `search,detail,manifest,content,image`，`Adult: true`，注册为 provider 名 `bika`。
- **签名**：`lower(path + timestamp + nonce + method + apiKey)` 做 HMAC-SHA256，固定 `api-key/app-*` 头；`auth/sign-in` 拿 JWT，进程级缓存 6 小时（`bikaTokenTTL`），401 自动重登。
- **线路**：`https://picaapi.go2778.com`（中转，国内可用）+ `https://picaapi.picacomic.com`（官方，多数网络已不可达）。`orderedHosts()` 把最近成功过的线路提前；官方域名单独给 6s 超时（`bikaOriginTimeout`），避免每次都白等一个完整超时。
- **重试**：`bikaRequest` 对超时/连接重置/5xx 重试一次（中转站抖动是常态，同一 URL 可能这次 20s 超时、下次 1s 返回）；4xx 不重试。
- **目录**：中转站的 `/eps` 常返回空 body，因此 `Manifest` 改为「详情取 `epsCount` → 合成 `第 N 话` → 并发（信号量 4）拉每话 `order/{n}/pages`」，页图地址用 `bika:` + base64url 编码进 `ManifestItem.Ref`，`Content` 只解码不发请求。

### 2. 图片链路（本次最费劲的部分）

实测网络现状：`storage1.picacomic.com` 解析到黑洞 IP，直连/代理都不可达；`storage1.go2778.com` 可用，但**冷缓存首个请求要 30~60s 回源**，命中 CDN 缓存后 1~2s。封面还多一层：`/static/tobeimg/<token>/rs:fill:300:400:0/g:sm/<base64>` 是缩略图外壳，会 301 跳到被封的 `img.safedataplj.com`，必须把 base64 解出来取原图。

- `bikaImageCandidates()`：`解包后的镜像 → 直接镜像 → 原始地址`，去重。
- `bikaUnwrapThumb()`：从 `tobeimg` 路径末段解 base64（四种编码依次尝试）还原原图地址。
- `bikaMirrorURL()`：`picacomic.com` → `go2778.com`（保留子域）。
- 超时策略：图床 30s（`bikaImageTimeout`），死域名 6s；首轮跳过死域名，最后一轮才兜底；整体重试一轮 —— 首轮超时通常已把回源打热，第二轮 1~2s 返回。
- `manager.Image` 自带内存缓存，重复阅读同一页实测 **17~40ms**。

### 3. 配套改动

| 文件 | 改动 |
|:---|:---|
| `internal/source/types.go` | 新增可选接口 `ImageHostValidator`（provider 自查图床白名单） |
| `internal/source/manager.go` | 镜像白名单放行：`imageHostAllowed(instance) \|\| imageHostAllowedByProvider(provider)` |
| `internal/source/instances.go` | `SaveInstance` 在 baseUrl 为空时用 `DefaultBaseURL(provider)` 兜底（哔咔不需要用户填地址） |
| `internal/source/search_all.go` | 去掉 `type=comic` 过滤，漫画结果正常参与跨源搜索 |
| `internal/handler/source_handler.go` | `enrichBooks` 对漫画结果强制 `inLibrary=false`，不再丢弃 |
| `internal/source/fetch.go` | `RequestOptions` 新增 `Timeout`，允许单个请求覆盖默认 15s |
| `internal/netproxy/netproxy.go` | **修 bug**：`ProxyFunc` 在未配置站点代理时直接走 `ProxyFromEnvironment`，跳过了 bypass 列表 → 先判 bypass 再回退环境变量 |
| `internal/middleware/timeout.go` | 全局 30s 请求超时对 `online:` 虚拟 id 放行（图床回源会超过 30s，由 provider 自身超时兜底） |
| `frontend/src/components/SourceManagementPanel.tsx` | 新增/编辑书源时可选「类型：Legado / 哔咔」，哔咔隐藏 baseUrl 与 JSON 输入框，保存时 `adult: true` |

### 4. 验证（本机 5080）

- 搜索「女」返回真实漫画（3.5s，6 条），前端已能渲染「漫画」角标并跳 `/reader/<virtualId>`。
- `GET /api/sources/books/<virtualId>` → 200（13.3s），标题「槍械少女」、`type=comic`。
- `GET /api/comics/<virtualId>/pages` → 357 页，`isNovel:false`。
- `GET /api/comics/<virtualId>/thumbnail` → 200，JPEG 39,939 字节（3.6s）。
- `GET /api/comics/<virtualId>/page/0..4` → 200，每页 187KB~273KB（7~23s，首访）；同一页第二次请求 17~40ms（内存缓存）。
- `go build ./...`、`go test ./internal/source ./internal/handler ./internal/middleware ./internal/netproxy` 通过；`TestSearchAllExcludesComicSources` 按新契约改写为 `TestSearchAllKeepsComicSources`。

### 5. 已知限制

- 图床冷缓存首访就是慢（20~70s），取决于 Cloudflare 回源速度；已缓存/已预热后毫秒级。个别页两次重试仍失败时，刷新一次即可（回源已完成）。
- 哔咔接口偶发返回空 body（中转站），已用「重试 + 详情取章数」规避，但仍可能出现单本目录拉取失败，重试即可。

## 十三、禁漫（JM）在线阅读源（2026-12-11，未提交）

**背景**：哔咔之后补齐第二个内置漫画源。禁漫的难点不在接口而在**页图混淆**：章节页图被纵向切成若干横条并整体倒序拼接，不还原就是错位画面。

### 1. 新增 `internal/source/jm.go`（约 1,100 行）

- 实现 `source.Provider`，provider 名 `jm`，能力 `search,detail,manifest,content,image`，`Adult: true`。
- **协议**：`token = md5(ts + APP_TOKEN_SECRET)`、`tokenparam = "ts,APP版本"`；响应 `{"code":200,"data":"<base64>"}` 需 base64 → AES-256-ECB 解密（密钥为 `md5(ts + APP_DATA_SECRET)` 的 32 位十六进制字符串）；cookie 从 `/setting` 取，同一个响应还带回当前**图床域名**（`img_host`）与 APP 版本号。
- **域名**：内置 11 个 API 域名 + 12 个图床域名滚动使用。`service` 包已经 import 了 `source`，不能反向依赖，因此这里是「只保留搜索/详情/目录/取图所需子集」的独立实现，改动时两边都要看。
- **线路策略**：`jmCall` 先走快路径（最近成功过的域名单独试一次，25s 上限、抖动重试一次），失败才进入全量并发探测（每批 4 个、18~30s 上限）。只有「DNS 不存在 / 连接被拒 / 403 / 返回 HTML」这类必然不可用的错误才把域名判死 5 分钟——单纯超时只是抖动，判死会让一次目录展开把全部域名屏蔽掉。
- **目录**：`/album?id=` 拿 `series`（分话列表）；没有分话时本子自身即一话。随后并发（8）拉每话 `/chapter?id=` 的页图清单，展开成**逐页** manifest item（阅读器 pageIndex 直接等于下标，前端无需特判）。
- **兼容性**：`/chapter` 的 `images` 在新旧节点上分别是「字符串文件名数组」和 `{id,name,sort}` 对象数组，用自定义 `UnmarshalJSON` 两种都收。

### 2. 页图还原（`jmDescramble`）

复刻官方算法：

```text
num = 0                                     aid <  scramble_id
    = 10                                    aid <  268850
    = md5(f"{aid}{filename}")[-1] % x * 2 + 2   x = 10 (aid < 421926) / 8
```

`aid` 用**章节 id**（不是本子 id），`filename` 是**去掉后缀**的文件名，`scramble_id` 从 `/chapter_view_template?id=&mode=vertical&page=0&app_img_shunt=1&express=off` 里正则取，按章节缓存 12 小时。

还原循环：`over = h % num`，第 i 段源行 `h - floor(h/num)*(i+1) - over`，第 0 段多带 `over` 行。解码支持 jpeg/png/gif/webp（禁漫页图大量是 webp，用 `golang.org/x/image/webp`），还原后重新编码为 JPEG(q=92)；封面 `/media/albums/{id}.jpg` 不混淆，原样返回。

### 3. 前端与验证

- 书源面板「类型」新增「禁漫（内置源）」，和哔咔一样隐藏 baseUrl / JSON 输入框（`isBuiltin` 分支）。
- 本机 5080 实测（实例 provider=jm）：
  - `GET /api/sources/instances/:id/search?q=巨乳` → 80 条，`type=comic`。
  - `GET /api/sources/books/<virtualId>` → 「神圣骑士狄安娜的赎罪」，`type=comic`。
  - `GET /api/comics/<virtualId>/pages` → `totalPages=133`、`isNovel=false`（5 话 × 25~27 页）。
  - `GET /api/comics/<virtualId>/thumbnail` → 200，123,292 字节。
  - `GET /api/comics/<virtualId>/page/0` → 200，497,646 字节（webp 还原后转 JPEG）；`/page/1` → 131,025 字节，画面与文字连续，确认拼接正确。
- `go build ./...`、`go test ./internal/source ./internal/handler` 通过。

### 4. 已知限制

- 禁漫单次接口响应常在 6~12s（跨境），多话本子的目录首次展开需要几十秒；manifest 有缓存，之后秒开。
- 页图还原需要解码 + 重编码，单页约 100~200ms CPU（一次性，`manager.Image` 有内存缓存）。

## 十四、漫画源独立页面（2026-12-11，未提交）

**背景**：哔咔、禁漫上线后直接混进了「设置 → 在线书源 → 书源列表」，和上百个 Legado 文字源挤在一起。它们没有书源 JSON、没有站点地址、不需要分组，也跑不了「校验全部」，放在那页既占位置又容易误操作。

### 1. 新增 `frontend/src/components/ComicSourcePanel.tsx`（约 380 行）

「在线书源」新增第四个分区「漫画源」，只认内置适配器（provider ≠ `legado`）：

- 每个源一张卡：名称、版本、成人向标记、可用状态、线路地址（只读）。
- 启用/停用开关（`PUT /api/sources/instances/:id`），未建实例时给「添加」按钮，`baseUrl` 留空由后端 `DefaultBaseURL` 兜底。
- **页内试读**：搜索框直接打 `/api/sources/instances/:id/search`，结果按封面网格铺开（封面走 `/image` 图床代理，避免防盗链），点封面进 `/online/<virtualId>` 详情页。
- 站点未开「启用成人向刮削源」时顶部给琥珀色提示并给出跳转链接——`source.Manager.Resolve` 会直接拒绝 adult 实例，不提示会让人以为是源坏了。

### 2. `SourceManagementPanel.tsx` 的口径调整

| 位置 | 调整 |
|:---|:---|
| `TABS` | 增加 `comic`（漫画源），插在「书源列表」与「搜索健康」之间 |
| `comicProviderIds` / `novelInstances` / `comicInstances` | 按 provider 归属拆分，非 `legado` 的一律归漫画源（以后加新内置源不用再改） |
| 书源列表、分组下拉、分组计数、空状态 | 全部改用 `novelInstances` |
| `comicGroups` | 只被漫画源占用的分组（如「内置源」「漫画」）不再出现在文字源的分组菜单里 |
| 「校验全部」、搜索健康页 | 只对 `novelInstances` 生效 |
| `handleSave` | 保存内置源后自动切到「漫画源」分区，避免「保存了但列表里没出现」 |

### 3. 顺带修的超时问题

- `apiClient` 默认 30s：禁漫单次搜索常 6~37s，前端会自己掐断 → `searchSource()` 增加 `timeoutMs` 参数，漫画源搜索传 120s。
- 服务端全局 30s：`isLongRunningPath` 对含 `/search` 的路径放行（与既有的 `online:` 放行同一思路），由 provider 自身的超时与重试兜底。

### 4. 验证

- `npx tsc --noEmit`、`npm run build:all`、`go build ./...` 通过。
- 本机 5080：`/settings?tab=sources` 200；实例 40 个，其中 38 个 Legado 走「书源列表」、2 个（哔咔/禁漫）只在「漫画源」；`/groups` 里的「内置源」「漫画」不再出现在文字源分组里。
- 哔咔搜索 200 / 5.9s，禁漫搜索 200 / 14.6s（均超过旧 30s 前端上限的边缘场景不再被截断），禁漫封面经 `/image` 代理 200 / 34KB / 5.2s。
