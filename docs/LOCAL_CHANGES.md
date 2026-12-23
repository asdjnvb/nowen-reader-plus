# NowenReader 改动总览

> 生成时间：2026-12-06 16:04（18:26 追加「客户端压缩 / 缓存全本 / 单本导出 / 页数字段」；19:05 追加「媒体库显示顺序」）
> 最近同步：2026-12-08 01:40 — 把 12-07 ~ 12-08 的 Calibre 书库、标签筛选计数、在线书导入一期/二期、书源面板性能与 NAS 部署同步进总览（详见「六~八」「二.11」「三」）
> 2026-12-09 增补：系列折叠视图（`seriesView=true`）新增系列级阅读进度 `progressRatio`，供客户端书架系列卡进度条使用（详见「十」）
> 2026-12-09 增补二：无真实封面时渲染「书名 + 作者 + 格式角标」默认封面（内嵌 Noto Sans SC 子集，详见「十一」）
> 2026-12-13 增补：入库扫描增强（标题繁简、本子名字命名规则、在线翻译）；本子规则的具体配置统一放在「自动化扫描规则 → 本子名字命名规则」（详见「十二」）
> 2026-12-13 增补二：标签繁简/书名繁简开关复制到「自动化扫描规则 → 语言与字形」，与「元数据与翻译 → 语言与标签」共用同一份站点配置，两处都能控制并互相同步（详见「十二.5」）
> 2026-12-13 增补三：批量翻译入口从「元数据读取」移到「设置 → 元数据与翻译 → 批量翻译」，并扩充书库过滤、翻译记录/失败记录回看（详见「十二.6」）
> 2026-12-13 增补四：书库管理改版——创建/编辑改为分区块弹窗，去掉「Calibre 漫画库」选项（保留同目录 metadata.opf/cover.jpg 读取），并新增书库级「跳过元数据刮削」（详见「十二.7」）
> 2026-12-13 增补五：书库弹窗精简——移除「无需选择 Calibre 书库」蓝色说明框与四个区块的数字角标（详见「十二.8」）
> 2026-12-13 增补六：漫画详情页标题旁「改名」铅笔改为常显（原先桌面端 hover 才出现，容易被当成没有），交互与系列详情页一致（详见「十二.9」）
> 2026-12-16 深夜 ~ 12-17 增补：系列页收藏/分享按钮最终布局、部署约定收紧（NAS 与 GitHub 都不再自动更新，详见「十六」）
> 2026-12-17 增补：取消客户端独立压缩开关，网页与客户端统一受 `pageCompressEnabled` 控制（详见「十七」）
> 2026-12-17 增补二：同步安卓客户端源码（离线书架、进度同步、站点设置/分享管理/缓存管理/自动扫描等新页面）并发布新版 APK 到 GitHub Release（详见「十八」）
> 2026-12-17 增补三（分支 feat/comic-download）：新增内置漫画源下载（哔咔/禁漫）——独立搜索 API 与页面、多话按文件夹拆分为系列 CBZ、`[作者] 书名.cbz` 命名、同名跳过、代理复用刮削开关、禁漫 PID 搜索（详见 docs/API.md 末节）
> 2026-12-17 增补四（分支 feat/comic-download）：下载任务支持删除（取消进行中并清理暂存）、失败/取消任务保留暂存并断点续传（跳过已完成页/话，复用目录清单）、禁漫图床健康排序与失败后置（迁移 70 增加 stagingPath）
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

---

## 十二、入库扫描增强：标题繁简 + 本子名字命名规则（2026-12-13）

### 1. 能力范围

- **标题繁简**：站点设置新增独立 `titleScript`（off/t2s/s2t），新入库时统一转换 `Comic.title`；与标签繁简完全独立。
- **本子名字命名规则（①②③）**：从文件名取主干，删除作者/社团前缀与翻译/修正后缀，取中间作品名。
- **翻译规则（④）**：复用在线翻译引擎，把清洗后的书名翻译成中文；已是中文或翻译失败时保留原名。
- **作用范围**：仍是书库级——创建/编辑书库时勾选「启用本子名字命名规则」；具体规则集中配置，不再放在书库表单里。

### 2. 配置位置（2026-12-13 调整）

- 具体设置统一在「设置 → 自动化扫描规则 → 本子名字命名规则」：
  - 总开关；
  - 删除前缀正则（默认 `^\[[^\]]*\]\s*`）；
  - 删除后缀正则（默认 `\s*\[[^\]]+\].*$`）；
  - 「书名翻译成中文」开关；
  - 「套用本子命名模板」按钮。
- 书库创建/编辑页只保留一个启用开关，并提示去扫描规则页配置细节。
- 后端 `ScanRulesConfig.Naming` 扩展为完整配置；`LibraryNamingRule` 仍保留兼容字段，仅作为旧配置的正则回退来源。

### 3. 执行链路

- `RunScanRules` → 命名阶段（仅当扫描规则总开关与命名总开关都打开）→ `runNamingRuleAction`。
- `runNamingRuleAction`：按 Comic 查所属书库 → 只处理已启用命名规则的书库 → 合成「全局 regex/translate + 书库启用开关」→ 清洗 → 繁简 → 可选翻译 → 写回 `title`。
- 每步写 `ScanRuleOpLog`，可在扫描规则页「运行记录」查看 dryRun/success/skipped/failed。
- 全局 regex 若留空，回退到该历史书库里保存的 regex，避免旧配置失效。

### 4. 文件与验证

- 配置：`internal/config/config.go`（`NamingRuleConfig` 扩展、默认模板）。
- 规则合成：`internal/service/scan_rules_naming.go`（`effectiveNamingRule` + `runNamingRuleAction`）。
- 引擎接入：`internal/service/scan_rules.go`。
- 前端：`ScanRulesPanel.tsx`（完整命名规则编辑器）；`LibraryManagementPanel.tsx`（简化为启用开关）。
- 测试：`internal/service/title_naming_test.go`（模板清洗、翻译跳过、全局/书库优先级、落库验证）。
- 验证：`go test ./internal/config ./internal/service` 与前端构建通过；重启后 `/api/scan-rules` 返回 `naming.stripPrefixRegex` / `naming.stripSuffixRegex` / `naming.translateTitle`。

### 5. 标签繁简 / 书名繁简双入口（2026-12-13 增补二）

- 「自动化扫描规则 → 归类整理」新增「语言与字形（与元数据页同步）」分区，含标签繁简、书名繁简两个下拉与独立的「保存繁简设置」按钮。
- 两处（元数据与翻译页、扫描规则页）读写同一份 `/api/site-settings` 的 `tagScript` / `titleScript`，任一处保存后另一处下次进入即为最新值；保存后调用 `invalidateSiteSettings()` 刷新站点配置缓存。
- 扫描规则页保存繁简时只提交这两个字段（后端为部分更新），不会覆盖代理、刮削源等其它站点配置。
- 前端：`ScanRulesPanel.tsx`（`ScriptConfig` / `fetchScripts` / `saveScripts`）；验证：前端构建通过，重启后 `/api/site-settings` 正常返回繁简字段，health 200。

### 6. 批量翻译迁移到设置页 + 书库过滤 + 翻译记录（2026-12-13 增补三）

- **入口迁移**：把批量翻译从「元数据读取（scraper）」页头部按钮移到「设置 → 元数据与翻译 → 批量翻译」分区，不再是弹窗而是页内卡片；`scraper/page.tsx` 移除入口。
- **书库过滤**：`POST /api/metadata/translate-batch` 新增可选 `libraryIds[]`；漫画按 `Comic.libraryId` 过滤，系列按 `ComicSeries.libraryId` 过滤（新增 `SeriesTranslationRow.LibraryID`）；合集表无库字段，限定书库时不参与翻译。空数组/不传=全库（保持旧行为）。
- **翻译记录表**：迁移 64 新建 `MetadataTranslateLog`，逐条记录 batchId/kind/targetId/title/status/reason/fromValue/toValue/engine/libraryId/createdAt。SSE 每条 progress 事件同步落一条，成功事件附带原文/译文；done 事件带 batchId。同时在 `db.go createTables()` 补建表（测试临时库用）。
- **记录接口**：`GET /api/metadata/translate-logs`（batchId/status/kind/failedOnly/limit/offset 筛选，返回 logs/total/stats）、`DELETE /api/metadata/translate-logs`（带 batchId 只清该批）。挂 AdminRequired，不依赖刮削开关。
- **前端面板**：`MetadataTranslationTool.tsx` 重写为页内卡片，含字段勾选、书库多选、目标语言、引擎、实时进度、结果统计、记录表格（成功/失败/跳过筛选 + 批次 ID 搜索 + 刷新 + 清空），失败行显示原因、成功行显示原文→译文；`MetadataSettingsPanel.tsx` 新增「批量翻译」分区。
- 验证：`go test ./internal/store ./internal/handler ./internal/service` 与前端构建通过；重启后 health 200、登录 200、`/api/metadata/translate-logs` 与 `/api/admin/libraries` 正常；实测跑一次 44 条全部落记录，清空后 total 归零。

### 7. 书库管理改版 + 书库级「跳过元数据刮削」（2026-12-13 增补四）

- **创建书库去掉「Calibre 漫画库」选项**：创建/编辑表单不再出现目录布局选择，新建书库统一按标准目录扫描。同目录 `metadata.opf` / `cover.jpg` 的读取能力完整保留：标准扫描入库仍按 `metadata.opf > 包内 ComicInfo.xml / epub OPF` 的优先级合并字段，opf 缺字段时用内嵌元数据补齐；`cover.jpg` 仍以「同目录存在 .opf」为前提使用。
- **历史 Calibre 书库兼容**：`layout = calibre` 的旧库继续按「作者 / 作品 / 文件」遍历（后端 `walkCalibreLibrary` 未改动），编辑页以只读提示说明；保存时前端不再提交 `layout` 字段，避免历史库被静默改成标准布局。
- **创建/编辑页重做**：由「内联展开的长表单」改为居中弹窗（原生 `<dialog>`，自带焦点管理），表单拆成 4 个编号区块：
  1. 基本信息：名称 + 内容类型卡片（漫画/小说/混合）；
  2. 目录：多根目录编辑、浏览/手动添加，并说明 metadata.opf/cover.jpg 自动读取；
  3. 扫描与整理：作品目录深度、自动扫描、锁定只读、启用书库、本子命名规则、跳过元数据刮削；
  4. 访问权限：私密/公开卡片。
  作品深度变更预览、人工结构锁冲突提示、409 冲突自动刷新预览等逻辑全部迁入弹窗；底部固定操作栏显示当前状态（保存中/扫描中）。
- **书库级「跳过元数据刮削」**：迁移 65 为 `Library` 增加 `skipScrape`；创建/更新接口支持该字段；`POST /api/metadata/batch`、`POST /api/metadata/batch-folder` 取候选时排除这些书库的内容；`GET /api/metadata/stats` 不再计入其待刮削数量并返回 `skippedByLibrary`。手动单本/系列刮削不受限制。前端表单提供开关，书库卡片显示「跳过刮削」标签，刮削页统计显示「已排除 N 项」。
- 主要文件：`frontend/src/components/library-form/LibraryFormDialog.tsx`、`library-form/SeriesLayoutPreview.tsx`（自面板抽出）、`LibraryManagementPanel.tsx`（改为列表 + 弹窗）、`FolderBrowser.tsx`（新增 `container` 挂载点，避免被 top-layer 遮挡）、`internal/store/migrate_library_skip_scrape.go`、`store/library_scrape_flag.go`、`store/library_store.go`、`handler/library_handler.go`、`handler/metadata_batch_handler.go`、`handler/metadata_folder_handler.go`、`model/models.go`、`api/libraries.ts`、`app/scraper/page.tsx`、`lib/stores/scraper-types.ts`。
- 验证：`go test ./internal/store ./internal/handler ./internal/service` 通过（新增 `library_scrape_flag_test.go`），前端构建通过；本地实测把「漫画」库设为跳过刮削后统计由 44 降为 33、`skippedByLibrary=11`，关闭后恢复。

### 8. 书库创建/编辑弹窗精简（2026-12-13 增补五）

- **删除蓝色说明框**：移除「目录」区块下方那段「无需选择「Calibre 书库」：只要作品目录里存在 metadata.opf……」的提示。该能力仍在（标准扫描按 `metadata.opf > 包内 ComicInfo.xml / epub OPF` 合并字段），区块自身的描述行「同一目录下的 metadata.opf / cover.jpg 会自动作为元数据与封面」已覆盖要点。
- **删除区块编号**：`Section` 组件去掉 `index` 参数与图标右上角圆形数字角标，四个区块（基本信息 / 目录 / 扫描与整理 / 访问权限）改为纯图标 + 标题，视觉更干净。
- 文件：`frontend/src/components/library-form/LibraryFormDialog.tsx`。验证：前端构建通过，清空 `web/dist` 后重新打包并重启 5080，浏览器实测四个区块无角标、目录区无蓝色说明框。

### 9. 漫画详情页标题改名入口常显（2026-12-13 增补六）

- **问题**：漫画详情页标题右侧本来就有改名铅笔与行内编辑（`startEditTitle` / `handleSaveTitle` → `updateComicMetadata`），但按钮类名带 `sm:opacity-0 sm:group-hover/title:opacity-100`，桌面端默认不可见、必须悬停标题才显形，实际使用中会被当成「没有编辑键」。
- **改动**：去掉 hover 显隐，按钮常显；尺寸由 `h-7 w-7 / h-3.5` 提升为 `h-8 w-8 / h-4`，hover 时加 `bg-card` 背景，与系列详情页 `Pencil` 按钮视觉一致；补 `aria-label`，title 兜底文案改为「编辑标题」。
- 编辑交互不变：点击后行内输入框 + ✓ 保存 / ✗ 取消，Enter 保存（带输入法组合键保护）、Esc 取消，保存走 `updateComicMetadata` 写库并 `refetch`。
- 文件：`frontend/src/app/comic/[id]/page.tsx`。验证：前端构建通过，重启后浏览器实测铅笔常显、点击进入编辑态、Esc 正常退出且未改动标题。
- **换行对齐修正**：标题容器原为 `flex items-center`，书名折成两行时铅笔会掉到两行中线（贴在两行之间），观感错位。改为 `flex items-start`，按钮加 `mt-0.5` 与首行视觉居中对齐；单行标题（2xl/3xl 行高 32/36px 对 32px 按钮）与两行标题均正确对齐。实测长标题「你拿C级魅魔当自慰时的施法素材这件事我会替你保密的」两行时铅笔在首行右侧。

### 10. 自审修复：非法正则会毁书名 / 清空正则无效 / 翻译记录交互（2026-12-14 增补七）

- **P0 非法正则不再改名**：`CleanTitleByNamingRule` 里正则编译失败原先 `return s`（返回未清洗的原串），执行链会把它当清洗结果写库，整库书名会变成「`[作者] 作品 [漢化]`」这种文件名形态。改为编译失败返回空串让调用方跳过该书，并把 OpLog 文案改为 `clean title empty (no name left, or naming regex invalid)`。
- **P0 保存时校验正则**：`PUT /api/scan-rules` 新增 `validateNamingRegex`，前缀/后缀任一条编译失败直接 400（`前缀正则无效，请检查括号与转义：...`）；前端保存前先用 `new RegExp` 粗筛一遍并把后端 `error` 文案显示出来，避免「存了但其实没存」。
- **P1 清空正则真的能清空**：`NamingRuleConfig` 新增 `Configured`（只有界面保存过才为 true）。`ResolvedScanRules` 只在 `!Configured` 且两条都空时回填默认模板；`effectiveNamingRule` 的书库历史正则回退同样只在 `!Configured` 下生效。语义变为：**保存过的配置即权威，清空=不清洗**；老配置（`naming` 段缺失或只有 `enabled`）仍自动补默认模板，不失效。
- **翻译记录统计跟随筛选**：`GetMetadataTranslateLogStatsFiltered` 复用列表的 where 条件（忽略 status），批次/类型筛选时统计条随之变化，点「只看失败」不会再让成功数显示 0；`/api/metadata/translate-logs` 改用该函数。
- **清空加二次确认**：设置页批量翻译的记录列表「清空全部 / 清空该批次」弹 `window.confirm`，文案带目标范围与「不可恢复」。
- **取消任务真的会停**：`TranslateBatch` 的三段循环（作品/系列/合集）每轮检查 `c.Request.Context().Err()`，浏览器断开即停止翻译、不再继续写库，`done` 事件新增 `cancelled`；前端取消后显示「已取消本次任务，后台停止继续翻译」。
- 主要文件：`internal/service/title_naming.go`、`service/scan_rules_naming.go`、`handler/scan_rules_handler.go`、`config/config.go`、`store/translate_log.go`、`handler/translate_log_handler.go`、`handler/metadata_batch_handler.go`、`frontend/src/components/ScanRulesPanel.tsx`、`components/MetadataTranslationTool.tsx`；新增测试 `handler/scan_rules_naming_validate_test.go`，并更新 `config_test.go`、`title_naming_test.go`、`translate_log_test.go`。
- 验证：`go build ./...` 通过；`go test ./internal/config ./internal/service ./internal/store ./internal/handler` 全部通过；前端 `tsc --noEmit` 无错、`npm run build:all` 通过；重启 5080 后 health 200、前端产物哈希与构建一致（`assets/index-CG1Ft29p.js`）。

### 11. 只读分享功能 + 是否允许下载（2026-12-16 增补八）

- **数据层**：迁移 66 新建 `ComicShare`（`id` 即 `sh_` 前缀 32 字符随机 token、`comicId`/`createdBy`/`enabled`/`expiresAt`/`viewCount`/`lastViewedAt`/`createdAt`）；迁移 67 `ALTER TABLE` 增加 `allowDownload BOOLEAN NOT NULL DEFAULT 0`。`db.go createTables()` 同步补建表（含 `allowDownload`）与索引，测试临时库可自动建表。`store/share_store.go`：`CreateComicShare(comicID, createdBy, allowDownload, expiresAt)`、`GetComicShare`、`ListComicSharesByComic`、`ListAllComicShares`、`UpdateComicShare(id, enabled, allowDownload, expiresAt)`、`DeleteComicShare`、`DeleteComicSharesByComic`、`RecordComicShareView`。
- **公开只读分享页 `/share/:token`**：前端 `main.tsx` 把该路由提到 `AuthGuard` 之外，无需登录；页面 `app/share/[token]/page.tsx` 只按 token 读取信息、封面、页面图片、章节与 EPUB 资源，不能访问站内其他任何内容，也无写操作。小说章节 HTML 内嵌的 `/api/comics/<id>/epub-resource/` 在 `PublicChapter` 中改写为 `/api/share/<token>/resource/`；章节自带标题时不再重复渲染外层 `<h3>`。
- **公开接口**（`handler/share_handler.go` + `routes_share.go`，无鉴权）：`GET /api/share/:token`（信息+页列表，含 `allowDownload`/`downloadUrl`）、`/cover`、`/page/:pageIndex`（复用 `serveComicPageImage`，支持站点压缩参数）、`/chapter/:chapterIndex`、`/resource/*resourcePath`、`/download?format=auto|cbz|epub|txt|original`（未开启允许下载返回 403 `download_disabled`；开启后复用 `service.BuildComicExport` 与 `writeExportPlan`，与登录导出同一套 Content-Type/附件名）。失效状态：不存在/已删除 404 `not_found`，停用 410 `disabled`，过期 410 `expired`。
- **登录态管理接口**：`POST/GET/DELETE /api/comics/:id/share`、`DELETE /api/comics/:id/share/:shareId`（需作品访问权限；在线书源虚拟 ID 拒绝分享）；`GET /api/shares`、`PUT/DELETE /api/shares/:shareId`（管理员；PUT 支持 `enabled`/`allowDownload`/`expiresInDays` 部分更新，0=永久）。
- **前端入口**：漫画/小说详情页下载按钮右侧新增分享图标（`Share2`），打开 `ComicShareDialog.tsx`——可选新链接有效期与「允许下载」开关，创建后显示链接、复制、新窗口打开、撤销，并可对已有链接单独切换下载权限；说明文案随开关动态提示。设置页（管理员）新增「书库与权限 → 分享管理」（`ShareManagementPanel.tsx`），统计有效/失效、搜索、启用开关、逐条切换「允许下载/禁止下载」、调整有效期、删除。分享阅读页开启允许下载时头部显示「下载」按钮，信息卡文案显示「可下载原文件」；未开启时隐藏下载入口并提示不支持下载。
- **主要文件**：`internal/store/migrate_comic_share.go`、`migrate_comic_share_download.go`、`share_store.go`、`share_store_test.go`、`internal/handler/share_handler.go`、`routes_share.go`、`share_handler_test.go`、`images.go`（抽出 `serveComicPageImage`）、`comic_export.go`（抽出 `writeExportPlan`）、`router.go`；`frontend/src/api/shares.ts`、`components/ComicShareDialog.tsx`、`components/ShareManagementPanel.tsx`、`app/share/[token]/page.tsx`、`app/comic/[id]/page.tsx`、`app/settings/page.tsx`、`main.tsx`。
- 验证：`go build ./...`、`go test ./internal/store -run TestComicShare`、`go test ./internal/handler -run TestShare` 通过；前端 `tsc --noEmit`、`npm run build:all` 通过；重启 5080 后实测默认不允许下载匿名下载 403、PUT `allowDownload:true` 后信息返回 `allowDownload:true` 且公开下载 200（`application/vnd.comicbook+zip`，附件名带作品名），关闭后恢复 403；无头浏览器实测分享页下载按钮按开关显隐、弹窗与分享管理页开关状态持久化、`PAGE_ERRORS: 0`。

### 12. 分享页画质配置（2026-12-16 增补九）

- **站点配置**：`SiteConfig` 新增 `sharePageCompressMode`（`original` / `clarity` / `balanced` / `saver`，缺省 `balanced`），`GET /api/site-settings` 回显，`PUT /api/site-settings` 可部分更新并归一化非法值；`config.GetSharePageCompressPreset()` 给出各档参数：原图不压缩；高清 2000px/质量 85/目标 300KB；均衡 1600px/质量 75/目标 150KB；省流 1100px/质量 60/目标 80KB（触发阈值均 64KB）。
- **后端应用**：`parsePageCompressOptions` 识别分享页 token 路由——不带 `cz`/`orig` 时按分享画质档位自动压缩；`orig=1` 临时取原图；显式 `cz=1&cth/cw/cq/ct` 完全按参数覆盖（仍受阅读器站点总开关约束）；客户端 `?client=1` / `X-Nowen-Client: 1` 仍走独立的 `pageCompressClientEnabled` 逻辑。分享压缩与登录阅读器的站点开关相互独立，下载接口 `/api/share/:token/download` 不走压缩，始终打包原文件。
- **前端**：`components/ShareQualityCard.tsx` 放在「设置 → 分享管理」顶部，四档单选卡片 + 保存按钮，只提交 `sharePageCompressMode`，保存后 `invalidateSiteSettings()`；文案说明只影响未登录分享页在线阅读，下载始终为原文件。
- 主要文件：`internal/config/config.go`、`config_test.go`、`internal/handler/settings.go`、`images.go`、`share_handler_test.go`、`frontend/src/components/ShareQualityCard.tsx`、`components/ShareManagementPanel.tsx`。
- 验证：`go build ./...`、`go test ./internal/store ./internal/handler ./internal/config` 全部通过；前端 `tsc --noEmit`、`npm run build:all` 通过；重启 5080 后实测同一分享页 533KB 原图：均衡档返回 141KB（`X-Page-Compressed: 1`）、`orig=1` 返回 533KB、原图档 `X-Page-Compressed: 0`、省流档返回 62KB，下载仍为原文件打包（约 34MB 附件）；无头浏览器实测四档单选与保存生效、分享页图片正常加载、`PAGE_ERRORS: 0`。

### 13. 修复分享开关滑块越界（2026-12-16 增补十）

- 分享管理页的「启用/停用」开关与分享弹窗的「允许下载」开关，滑块 `<span>` 是绝对定位但漏写 `left`，浏览器按按钮的居中对齐算出初始位置，再叠加 `translate-x-[18px]` / `translate-x-[14px]` 后滑块整个跑到轨道右侧外面（视觉上白点贴在轨道外、甚至挨着删除按钮）。
- 修复：两个滑块均补 `left-0.5`，并改用站内其他开关一致的整档位移——管理页 `translate-x-4`（36px 轨道 / 16px 滑块），弹窗内 `translate-x-3`（28px 轨道 / 12px 滑块），关闭态 `translate-x-0`；开/关两侧均留 2px 内边距。
- 验证：`tsc --noEmit`、`npm run build:all`、重编译嵌入前端的服务端二进制并重启 5080；无头浏览器实测管理页开关开态滑块 `x=轨道+18px`、弹窗开关关态 `x=轨道+2px` / 开态 `x=轨道+14px`，截图确认白点完整落在轨道内，`PAGE_ERRORS: 0`。
- **开关/保存后不再重新拉列表**：`Toast.tsx` 的 `contextValue` 原来每次渲染都新建对象，任一 toast 弹出都会让所有 `useToast()` 消费者拿到新引用；分享管理面板与画质卡片的 `load` 依赖它，`toast.success()` 后又触发 `useEffect` 重新 `GET /api/shares`，视觉上像整页刷新。改为 `useMemo` 稳定上下文（内部四个回调本就是 `useCallback`）。实测开启/关闭各只发 1 次 `PUT /api/shares/:id`，`GET /api/shares` 额外请求数为 0。
- **分享页画质改为点选即保存**：去掉「保存画质」按钮，点击档位即乐观切换并用 250ms 防抖合并连续点击（只发最后一次），成功后提示并 `invalidateSiteSettings()`，失败回滚。实测连续「省流 → 均衡」只发 1 次 `PUT {"sharePageCompressMode":"balanced"}`，可见卡片与服务端配置均为 `balanced`。

### 14. 阅读页画质压缩改为四档预设（2026-12-16 增补十一）

- **统一档位**：阅读页与公开分享页现在共用同一套四档——原图（不压缩）、高清（最大宽 2000px / 质量 85 / 目标 300KB）、均衡（1600px / 75 / 150KB，默认）、省流（1100px / 60 / 80KB），触发阈值 64KB。前端 `lib/page-compress.ts` 集中定义 `COMPRESS_QUALITY_PRESETS` 与 `buildPageCompressQuery`，不再暴露阈值、宽度、质量、目标体积等具体参数输入框。
- **站点设置**：`PageCompressCard` 去掉四个数值输入框与「保存/取消修改」，改为四档单选卡片；点击档位或切换总开关即保存，`invalidateSiteSettings()` 同步阅读页。后端 `SiteConfig` 新增 `pageCompressMode`（非法值归一为 `balanced`），`GET /api/site-settings` 回显、`PUT` 支持部分更新；保存档位时会同步写入该档的数值参数，兼容只认数值的旧客户端。
- **阅读器选项**：`ReaderOptions` 的三个数值字段改为 `pageCompressMode`（`follow` = 跟随站点，或四档之一，默认 `follow`）；旧 localStorage 里残留的数值字段自然忽略。`ReaderOptionsPanel` 的画质分组改为五个按钮（跟随站点（档位名）/原图/高清/均衡/省流），文案走中英双语；「查看原图」临时开关保留。页面 URL 按所选档位下发 `cz=1&cth/cw/cq/ct`（原图档则完全不带压缩参数）。
- **主要文件**：`internal/config/config.go`、`config_test.go`、`internal/handler/settings.go`；`frontend/src/lib/page-compress.ts`、`types/reader.ts`、`hooks/useSiteSettings.ts`、`app/reader/[id]/page.tsx`、`components/PageCompressCard.tsx`、`components/reader/ReaderOptionsPanel.tsx`、`lib/i18n/locales/{zh-CN,en}.ts`。
- 验证：`go build ./...`、`go test ./internal/config ./internal/handler ./internal/store`、`tsc --noEmit`、`npm run build:all` 均通过；重启 5080 后实测 `PUT {"pageCompressMode":"saver"}` → GET 回显 `saver/80KB/1100px`，`clarity` → `300KB/2000px`，恢复 `balanced` → `150KB/1600px`；无头浏览器实测站点卡片四档单选自动保存、阅读器五个档位切换并重载后页面图片请求分别为 `cw=1100&ct=80`、`cw=2000&ct=300`、原图档无 `cz`、跟随站点按站点档位，`PAGE_ERRORS: 0`。分享页画质与下载原文件行为未改动，配置已恢复为均衡。

### 15. 系列只读分享（2026-12-16 增补十二）

- **数据层**：迁移 68 给 `ComicShare` 增加 `seriesId TEXT NOT NULL DEFAULT ''` 与 `ComicShare_seriesId_idx` 索引；`db.go createTables()` 同步。`ComicShare` 新增 `SeriesID`、`TargetType`（`seriesId != ""` → `series`，否则 `comic`，不落库），系列分享时 `comicId` 为空、`ComicTitle`/`ComicAuthor`/`ComicAvailable` 由左联 `ComicSeries` 填充。新增 `CreateSeriesShare`、`ListComicSharesBySeries`、`DeleteComicSharesBySeries`，创建/查询/列表共用同一套 `ComicShare` 记录。
- **登录态管理接口**：`POST/GET/DELETE /api/series/:id/share`、`DELETE /api/series/:id/share/:shareId`（需 `GetSeriesDetail` + `UserCanViewLibrary`，在线源虚拟 ID 不涉及；单条删除校验 `seriesId` 归属）。`PUT /api/shares/:id` 管理员维护保持通用。
- **公开只读接口**（免登录，仅凭 token）：`GET /api/share/:token` 对系列分享返回系列根信息（`targetType:"series"`、`seriesId`、标题/作者/简介/封面、`totalItems`、`items[]` 含 `index/title/displayLabel/coverUrl/isNovel/isPdf/pageCount/downloadUrl?`），卷顺序为系列页「全部」顺序（分季 + 未分季按 `sortIndex` 展开）。系列单卷：`GET /item/:itemIndex` 返回与单本分享同形的只读阅读信息（复用 `buildShareComicPayload`，`chapterBase` 为该卷只读前缀，附 `itemIndex/displayLabel`）、`/item/:itemIndex/cover`、`/page/:pageIndex`、`/chapter/:chapterIndex`、`/resource/*resourcePath`、`/download`（仅 `allowDownload` 为真时可下载该卷原文件，否则 403 `download_disabled`）。系列 token 访问单本路由返回 404 `not_found`；单本 token 访问 `item/*` 同样 404；越界卷号 404 `item_missing`。
- **前端**：系列页「收藏整部」精简为红心图标按钮，移到标题行铅笔（改名）图标右侧（保留收藏状态/交互）；「分享系列」移回操作栏「下载整部」右侧，恢复带文字按钮样式（收藏按钮移走后腾出空间，不会换行），打开双模式的 `ComicShareDialog`（`seriesId` 走系列 API、`comicId` 走单本 API）。标题保持原样不截断、不用 `ml-auto` 推到最右。公开分享页 `app/share/[token]/page.tsx` 新增系列首页（系列封面/信息/「共 N 卷」、卷网格卡片含封面、显示名、页/章数、阅读与逐卷下载按钮）；点击某卷调 `fetchPublicShareItem(token, itemIndex)` 后复用 `ShareComicView`/`ShareNovelView` 阅读，顶部返回按钮回到卷列表，小说章节改用后端返回的 `chapterBase` 拼接（跨单本/系列卷共用）。`ShareHeader` 增加 `onBack`/`backLabel` 与卷 `displayLabel` 展示；分享管理页对系列分享显示「系列」标记与动态文案。
- **主要文件**：`internal/store/migrate_comic_share_series.go`、`db.go`、`share_store.go`；`internal/handler/share_handler.go`、`routes_share.go`、`share_handler_test.go`（新增 `TestSeriesShareLifecycle`）；`frontend/src/api/shares.ts`、`components/ComicShareDialog.tsx`、`components/ShareManagementPanel.tsx`、`app/share/[token]/page.tsx`、`app/series/[id]/page.tsx`。
- 验证：`go build ./...`、`go test ./internal/handler -run 'TestShare|TestSeriesShare'`、`go test ./internal/store -run TestComicShare` 通过；前端 `tsc -b`、`npm run build:all` 通过；`TestSeriesShareLifecycle` 覆盖创建/列表/公开根信息卷顺序/真实 TXT 卷阅读与章节/缺失文件卷 404/越界卷 404/令牌越权重定向/默认下载 403/允许下载 200/普通用户 403/停用 410/删除单条与整系列；本机 5080 已重启并复核 `/api/health`。

### 16. 系列页收藏/分享按钮最终布局 + 部署约定收紧（2026-12-16 深夜 ~ 12-17）

- **系列页按钮布局定稿**（`frontend/src/app/series/[id]/page.tsx`）：
  - 「收藏整部」由带文字的大按钮精简为**红心图标按钮**，移到标题行改名铅笔图标右侧（固定间距 `gap-2`），已收藏时红心填充变红；保留 `handleToggleSeriesFavorite`、`favoriteBusy`、`aria-pressed`、title 提示等全部状态与交互。
  - 「分享系列」从标题行移回操作栏「下载整部」右侧，**恢复带文字按钮**（`Share2` + "分享系列"）。曾尝试纯图标、标题行 `ml-auto`、标题固定宽度等方案，均因换行/随名字长短移动/太靠右被否；收藏按钮移走后操作栏腾出空间，带文字按钮不会换行。
  - 标题保持原样（不截断、不用 `ml-auto` 推到最右）；分享仍打开双模式 `ComicShareDialog`。
- **本机部署**：5080 重建重启多次以复核每个位置微调，最终版 health 200、前端资源 `index-Cb-iBDT2.js` 生效。
- **NAS 同步**（用户明确要求，23:57~23:59）：`CGO_ENABLED=0 GOOS=linux GOARCH=amd64` 交叉编译（注意 `unc` 是 Windows 程序不认 Git Bash 的 `/tmp`，须把二进制放项目目录用相对路径上传）→ `MSYS_NO_PATHCONV=1 unc file upload ./nowen-server-linux-tmp /volume1/docker/nowen-reader-pro/nowen-reader --on-conflict replace --verify --yes`（size 52,928,780 一致）→ 重启 pro 容器 `1b44ae9ca7a1…`。日志确认迁移 68 应用成功、前端内嵌、服务监听 3000（宿主 6681）；二进制核验含 `series/:id/share`、`item/:itemIndex`、`PublicSeriesItem`、`download_disabled` 等串。临时产物已删。
- **部署约定收紧**（用户 00:00 要求）：默认只部署本机 5080，**不再自动 commit/push GitHub**，也不自动更新 NAS；只有用户明确说「同步 NAS / 同步 GitHub / 推送 / 上线」时才操作对应目标。此前每轮改完自动提交推送的做法已停止。
- 相关提交（本次位置调整均在 2026-12-16 内完成并推送）：`048b496`、`d8085e5`、`11b971a`；本轮文档增补按新约定不再自动提交。

### 17. 取消客户端独立压缩开关，前后端统一（2026-12-17）

- **背景**：后端原有一套「客户端独立压缩开关」——`pageCompressClientEnabled` 配置字段 + `GetPageCompressClientEnabled()` + `isClientCompressRequest()`（识别 `?client=1` / `X-Nowen-Client: 1`），第三方客户端带标识时可绕开网页总开关 `pageCompressEnabled` 单独请求压缩。本次改动取消该旁路，网页与客户端一视同仁。
- **后端**（其他页面先改，`internal/config/config.go`、`internal/handler/images.go`、`internal/handler/settings.go`）：删除 `PageCompressClientEnabled` 字段与两个函数；`parsePageCompressOptions` 不再区分客户端请求，站内阅读统一由 `pageCompressEnabled` 控制，关闭时所有压缩参数返回原图；分享页 token 路由仍走独立的分享画质档位配置（不受该开关影响）；`SiteConfigResponse`/`UpdateSettings` 同步移除该字段的回显与写入。
- **前端**（本次清理，`frontend/src/components/PageCompressCard.tsx`、`frontend/src/hooks/useSiteSettings.ts`）：删除设置页「允许客户端按需请求压缩」开关 UI 与类型/默认值/读写逻辑（原开关已失效、回显恒为默认 false）；`SiteSettings` 接口与 `defaultSettings`/`fetchSiteSettings` 同步移除该字段。全仓库已无 `pageCompressClientEnabled`/`X-Nowen-Client`/`client=1` 引用。
- **验证与部署**：`go build ./...`、`go test ./internal/config ./internal/handler ./internal/store`（含分享/设置用例）、`tsc -b`、`npm run build:all` 均通过；本机 5080 重建重启 health 200、前端资源 `index-BDB2hCB2.js`，`GET /api/site-settings` 已无 `pageCompressClientEnabled` 字段。NAS pro 容器（6681）已同步：交叉编译覆盖二进制（52,964,022 字节）、重启、日志确认 `Server started`，二进制核验无旧开关串、保留 `pageCompressEnabled`/系列分享路由。

### 18. 安卓客户端源码同步 + 新版 APK 发布（2026-12-17，用户明确授权）

- **背景**：唯一源工程 `C:/nowen-reader-app` 自 12-11 以来持续迭代，仓库 `app/` 停留在旧快照。本次用户要求「更新 app 源码以及安装包到 GitHub」，全量同步源码到 `app/` 并发布新 APK。
- **源码同步**：源工程是仓库的超集（74 个 dart 文件 vs 60 个；无仓库独有文件），逐文件复制 `lib/`（含 14 个新文件）、`android/app/src`、Gradle 配置、`pubspec.yaml`/`pubspec.lock`（新增 `sqflite_common_ffi` 依赖）。新增页面：离线书架 `offline_bookshelf_page.dart`、站点设置 `site_settings_page.dart`、分享管理 `share_manage_page.dart`、缓存管理 `cache_manager_page.dart`、自动扫描 `scan_automation_page.dart`，以及 `progress_sync.dart`/`site_branding.dart`/`export_service.dart`/`novel_cache.dart` 等核心类；其余 28 个既有页面同步最新改动。
- **保留仓库定制文件**：`app/README.md`（含上游关系声明、离线下载说明）、`app/.gitignore`（排除 apk/aab/png/构建产物）、`build.sh`、`android/gradlew`（LF 换行）未用源工程版本覆盖，避免丢失独立派生声明与产物排除规则。构建产物（`.apk`/`.png`/`build/`/`.gradle/`/`.dart_tool/`/`.shots/`）一律不入库。
- **验证**：`flutter pub get` 成功；`flutter analyze lib` 仅 29 条 info 级 lint 建议（无 error/warning）；APK `m175` 已于 12-17 01:27 构建成功，含 arm64-v8a / armeabi-v7a / x86_64 三种 ABI。
- **服务端同步**：本次分享页卷卡片布局修复（`app/share/[token]/page.tsx` 角标单行截断、标题定高、按钮贴底）已随本轮部署；NAS pro 容器（6681）已交叉编译覆盖二进制并重启，日志确认 `Server started`、前端资源 `index-ByZBdGPc.js` 生效。
- **GitHub Release**：新建 tag `app-0.1.0-m175`，上传 `NowenReader-PRO-m175.apk`（最新）、`NowenReader-PRO-m173-x64.apk`（x86 备选，均含三 ABI）+ `SHA256SUMS.txt`，沿用独立派生声明文案；源码提交指向本次同步 commit。

### 19. 编辑元数据内修改文件名（2026-12-17）

- **背景**：漫画 ID 由书库 + 相对路径推导（`store.PathToID`），直接改名会被扫描当成新书入库、旧记录丢失进度/书签/标签。本次在详情页「编辑元数据」表单里增加「文件名」，由后端做「磁盘改名 + 数据库身份迁移」，改名后仍是同一条记录。
- **后端接口**：`POST /api/comics/:id/rename-file`，body `{"filename":"新文件名"}`，在 `comicByIDWrite` 组（`RequireComicManagePermission`）。仅可改文件名（不能含 `/ \`、`<>:"|?*`、控制字符，不以空格/点结尾），文件漫画须保留原扩展名；图片文件夹漫画则重命名整个目录（`isFolder=true`，`relativePath` 以 `/` 结尾）。返回 `{success,id,oldId,filename,relativePath,isFolder}`；**改名后漫画 ID 会变化**，前端需跳转新 ID。错误码：400 校验失败/未变化、403 书库锁定、404 不存在/找不到文件、409 扫描进行中/目标记录或磁盘同名冲突、500 改名或写库失败（写库失败会回滚磁盘改名）。在线书源虚拟 ID（`online:`）拒绝。
- **改名流程**（`internal/service/comic_rename.go` `RenameComicFile`）：持 `syncMu`/`syncInProgress` 与扫描互斥 → `ResolveContentPath` 定位原文件与书库根 → 计算同目录新相对路径与新 ID → 冲突校验 → `os.Rename` → `store.RenameComicIdentity(comicID, newID, newRel)` → 迁移缩略图缓存（`archive.MigrateThumbnailCache`）与页缓存（`migratePageCache`）→ `InvalidateAllCaches()`。
- **身份迁移事务**（`internal/store/comic_rename.go`）：单事务内更新 `Comic` 的 `id`/`filename`/`relativePath`/`format`/`editionStemKey`/`editionMatchKey`/`editionLabel`/`updatedAt`（标题保持原文不转）；随后显式 `UPDATE comicId` 所有关联表（`ComicTag`、`ComicCategory`、`ComicGroupItem`、`ReadingSession`、`UserComicState`、`UserBookmark`、`UserHighlight`、`MetadataSyncLog`、`ComicSeriesItem`、`ComicChapterRule`、`BookEditionItem`、`ComicShare`、`ScanRuleOpLog`，以及 `ComicDownloadJob.newComicId`）——带 `ON UPDATE CASCADE` 外键的表此时已被级联更新，显式更新为幂等兜底，不依赖旧库外键定义；`UserReaderPreference` 的 `scope="comic:<id>"` 字符串用 `INSERT OR IGNORE` + `DELETE` 合并迁移。
- **前端**（`frontend/src/app/comic/[id]/page.tsx`、`frontend/src/api/comics.ts`、`frontend/src/hooks/useComics.ts`）：编辑元数据表单新增「文件名」卡片（文件漫画只编辑主体名、扩展名作后缀标签展示；文件夹漫画编辑整个文件夹名；显示所在目录与说明，在线书源不显示）。点「保存」时先保存元数据，再按需调 `renameComicFile`；成功后 `invalidateComicsCache()`、提示「已重命名为 xxx」并 `router.replace('/comic/<newId>')` 跳转到新 ID（「同时写入原文件」也使用新 ID）；失败 toast 后端中文原因并保留编辑态。
- **文档**：`docs/API.md` 新增「修改本地文件名」章节。
- 验证：`go build ./...`、`go vet ./internal/store ./internal/service ./internal/handler`、`tsc -b`、`npm run build:all` 全过；本机 5080 重建重启 health 200（前端资源 `index-CItn0rOq.js`）。临时书库端到端实测（测完已删除临时书库/漫画与测试目录、恢复库为 4 书库 44 本）：文件漫画改名 200、ID 变化、磁盘旧文件消失新文件出现、标题不变、标签/收藏/进度保留、旧 ID 记录与关联行清零；子目录内文件改名目录不变；图片文件夹改名（`isFolder=true`、`relativePath` 带 `/`）；同名/改扩展名/路径分隔符/空名 400、磁盘同名 409；重扫仍为 3 本无重复。按部署约定未同步 NAS / GitHub，改动未提交。

### 20. 单本漫画转移书库（一期，2026-12-19）

- **背景**：在应用内主动把漫画从书库 A 物理移动到书库 B 的目录并迁移数据库身份，保留阅读进度、书签、标签、分类、分组、分享、阅读偏好与缓存。现有 `scanner.go` 的 `toMove` 仅在扫描时被动更新 `libraryId`（`BulkUpdateComicLibraryID`），不移动文件、不迁移 ID/关联表，不能满足需求。
- **一期范围**：单本、同盘 `os.Rename`、保持原相对路径（只换书库根目录）、目标书库多根目录取首个存在的根目录；文件漫画与图片文件夹漫画均支持；在线书源虚拟 ID 拒绝；**属于系列的卷拒绝**（系列绑定书库，单卷转移会使 `ComicSeries.libraryId = Comic.libraryId` 不再成立；系列整体转移归二期）。
- **接口**：`POST /api/comics/:id/move-to-library`，body `{"targetLibraryId":"书库ID"}`，挂 `comicByIDWrite` 组（`RequireComicManagePermission` 校验源书库），handler 另校验 `store.UserCanManageLibrary(uid, targetLibraryID)`。返回 `{success,id,oldId,libraryId,filename,relativePath,isFolder}`。
- **store**（`internal/store/comic_rename.go`）：`RenameComicIdentity` 重构为共用 `migrateComicIdentity`，新增 `MoveComicIdentity(oldID, newID, newRelativePath, targetLibraryID, comicType)`——单事务更新 `Comic` 的 `id`/`libraryId`/`type`/`filename`/`relativePath`/`format`/`editionStemKey`/`editionMatchKey`/`editionLabel`/`updatedAt`，并复用原有 13 张关联表 + `ComicDownloadJob.newComicId` + `UserReaderPreference` (`comic:<id>`) 迁移逻辑。新增 `internal/store/comic_move.go` `GetSeriesBriefByComicID` 判断系列归属。
- **service**（`internal/service/comic_move.go` `MoveComicToLibrary`）：持 `syncMu`/`syncInProgress` 与扫描互斥 → 校验源/目标书库、锁定、系列归属 → `ResolveContentPath` 定位 → `PathToID(targetLibraryID, rel)` 计算新 ID 并查重（ID 记录 + 相对路径）→ 目标根取首个存在根目录 → 不同盘符拒绝跨盘（二期）→ 在目标根创建同相对路径父目录后 `os.Rename`（源/目标绝对路径相同则跳过磁盘移动只迁移身份）→ `store.MoveComicIdentity`（失败回滚磁盘移动）→ 清理源侧空父目录（`pruneEmptyParentDirs`）→ `MigrateThumbnailCache`/`migratePageCache` → `InvalidateAllCaches()`。类型按目标书库 `type`（`novel`/`comic` 覆盖，`mixed` 保持原类型）。
- **handler/路由**：新增 `internal/handler/comic_move.go` `MoveToLibrary`；`routes_comics.go` 注册 `comicByIDWrite.POST("/move-to-library", comic.MoveToLibrary)`。
- **前端**：`frontend/src/api/comics.ts` 新增 `MoveComicToLibraryResult` 与 `moveComicToLibrary`；`hooks/useComics.ts` 导出；详情页 `app/comic/[id]/page.tsx` 元数据操作区加「转移到书库」按钮（`FolderInput` 图标），`ModalDialog` 弹窗加载 `fetchAccessibleLibraries()`，过滤 `id !== comic.libraryId && canManage === true && !locked && enabled`，确认后成功 `invalidateComicsCache()`、toast、`router.replace('/comic/<新ID>')`。
- **文档**：`docs/API.md` 新增「转移书库（一期：单本同盘转移）」章节。
- **验证**：`go build ./...`、`tsc -b && vite build && copy-dist` 全过；本机 5080 重建重启 health 200。端到端实测（临时书库/临时文件，测完删除临时书库与目录）：文件漫画（子目录 `sub/x.cbz`）转移 200、新 ID 不同、`libraryId` 更新、磁盘移入目标库并自动建 `sub/` 目录、源侧空 `sub/` 被清理；标签/收藏/进度 3/0.5 保留，新 ID 可读、旧 ID 不再可访问；重复转移同库 400、不存在目标书库 403、不存在漫画 404；系列内卷（`MySeries/vol1.cbz`+`vol2.cbz` 自动成系列）转移被 409 拦截。按部署约定仅部署本机 5080，未提交、未同步 NAS/GitHub。

### 21. 转移书库二期：批量 / 跨盘 / 冲突策略 / 系列转移（2026-12-19）

- **背景**：在一期「单本同盘转移」基础上补齐二期规划全部内容，并把界面按钮文案「转移到书库」统一改为「转移书库」。
- **store**（`internal/store/comic_rename.go`、`internal/store/comic_move.go`）：
  - 抽出 `migrateComicIdentityTx`（单事务内逻辑）供改名/转移/批量共用；`RenameComicIdentity`/`MoveComicIdentity` 保留；新增 `ApplyComicMoves(specs, seriesUpdates)` 在一个串行写事务内批量迁移多本漫画身份与系列记录。
  - **修复缺口**：身份迁移同步更新 `ComicSeries.coverComicId`（`WHERE coverComicId = oldID` → `newID`），改名与转移都生效。
  - 新增 `SeriesIdentityUpdate` + `migrateSeriesIdentityTx`：更新 `ComicSeries.libraryId`/`rootRelativePath`/`coverComicId`（`seriesId` 不变；若根路径变化同步调整 `ComicSeriesSection.relativePath` 前缀），并显式检查 `UNIQUE(libraryId, rootRelativePath)` 冲突；新增 `GetSeriesLocation`、`SeriesRootTaken`。
- **service**（`internal/service/comic_move.go`）：
  - 单本：`MoveComicToLibraryWithStrategy`（`MoveComicToLibrary` 保留为 fail 包装），支持 `conflictStrategy=fail|rename`（skip 400）；系列内单卷仍 409（提示整部系列转移）。
  - 批量：`MoveComicsToLibrary(ids, targetLib, strategy)`——支持 `series-<id>` 展开；按系列分组，系列必须整部选中；先全部规划（`planComicMove`：新 ID/相对路径/磁盘冲突检测；`rename` 自动 ` (n)` 后缀），再顺序执行磁盘移动，任一失败逆序回滚已移动项；全部磁盘成功后在单个数据库事务提交（失败则回滚全部磁盘）；最后清理源空目录、迁移缩略图/页缓存、`InvalidateAllCaches()`。冲突策略 `fail|skip|rename`。
  - 跨盘回退：`movePathCompat` 先 `os.Rename`，失败后走 `copyPathRecursive`（临时路径 `.nowen-move-tmp-*`）→ `verifyCopiedPath`（递归校验文件大小与目录项数）→ `os.Rename` 落位 → `DeleteAll` 源；源删除失败撤回目标副本；任一步失败清理临时产物。文件夹漫画与单文件均适用。
  - 系列：`MoveSeriesToLibrary(seriesId, targetLib, strategy)`——校验源/目标书库、锁定、目标根系列冲突（409）；全部卷先规划后顺序移动，失败回滚；单事务同时提交全部卷身份迁移 + 系列记录更新（覆盖 `coverComicId` 映射）；`seriesId` 不变，标签/分类/收藏/分享（`ComicShare.seriesId`）继续有效；保持原目录结构与相对路径。
- **handler / 路由**：`internal/handler/comic_move.go` 单本支持 `conflictStrategy`，新增 `MoveComicsToLibrary`（逐项校验源书库与目标书库 manage）；新增 `internal/handler/series_move.go` `SeriesHandler.MoveToLibrary`；`routes_comics.go` 注册 `POST /api/comics/move-to-library`（AuthRequired，静态路径），`routes_series.go` 注册 `POST /api/series/:id/move-to-library`。
- **前端**：
  - 新增通用弹窗 `frontend/src/components/MoveToLibraryDialog.tsx`（可访问书库列表排除来源书库、冲突策略 fail/rename/skip 单选、内联错误、busy 态），单本详情页文案「转移到书库」→「转移书库」并更新提示。
  - 系列详情页操作栏新增「转移书库」（`moveSeriesToLibrary` → `invalidateComicsCache()` → `load()`）。
  - 书架批量工具栏 `BatchToolbar` 新增「转移书库」入口；`books/page.tsx` 收集选中项来源书库并调用 `moveComicsToLibrary`，展示 moved/skipped 数量。
  - `api/comics.ts` 新增 `MoveConflictStrategy`/`BatchMoveResult`/`moveComicsToLibrary` 并扩展 `moveComicToLibrary` 的 `conflictStrategy`；`api/series.ts` 新增 `SeriesMoveResult`/`moveSeriesToLibrary`；`hooks/useComics.ts` 导出。
- **文档**：`docs/API.md` 重写「转移书库（二期）」章节；`D://nowen//文档与规划//nowen-reader-文件转移书库-规划.md` 标记二期完成。
- **验证**：`go build ./...`、`go vet`、`npm run build:all` 全过；本机 5080 重建重启 health 200（前端资源 `index-DxU2d2d0.js`）。临时书库端到端实测（测完删除临时书库与目录）：
  - 改名封面卷后 `ComicSeries.coverComicId` 同步为新 ID；
  - 单本冲突默认 409、批量 skip 跳过 1 项且文件不动、单本 rename 生成 `dup (2).cbz` 并移动成功；
  - 批量规划期冲突（磁盘存在无记录同名文件）整批 409，已规划项未移动（alpha 仍在原库）；
  - 批量转移 alpha+beta 200、`count=2`、旧 ID 不可访问、新 ID 保留标签/收藏/进度 4；
  - 系列部分卷被 409 拦截；系列接口转移 `mySeries` 200、`seriesId` 不变、封面指向新卷 ID、标签/收藏保留、两卷 ID 全部更新、目录从源库移至目标库、系列分享公开接口仍返回 `targetType=series` 且 2 卷有效；
  - 批量接口传 `series-<id>` 整部转移 `betaSeries` 200；
  - 跨盘（D: → C:）单文件移动 200、源文件删除目标生成、新 ID 可读；跨盘图片文件夹漫画（`PicFolder/` 两张 PNG）`isFolder=true` 整目录迁移成功；跨盘系列转移 + 系列分享保持有效；
  - 目标库已存在相同 `rootRelativePath` 系列时系列转移 409 且源文件未动。
- 按部署约定仅部署本机 5080，未提交 Git、未同步 NAS/GitHub。

### 22. 目录分类独立页面（2026-12-19）

- **需求**：书架页「目录分类」点击后不再原地筛选，而是进入独立页面（新路由、新历史记录）。
- **新增路由**：`/directory/:libraryId/*`（`frontend/src/main.tsx` 懒加载 `@/app/directory/page`，`SiteTitle` 动态标题「目录分类」）。
- **新增页面** `frontend/src/app/directory/page.tsx`：
  - 书库校验（`fetchAccessibleLibraries`）：不存在/无权限或非 `comic + seriesDepth>1` 时给出提示与返回书库入口；
  - 面包屑（全部作品 / 各级目录，`fetchLibraryDirectories` 带缓存）＋「返回上级」＋「返回书库」＋顶栏搜索（仅当前目录内）＋排序字段/方向＋网格/列表视图（沿用 `viewMode`）＋子目录卡片分页；
  - 作品列表复用 `useComics({ seriesView:true, libraryIds:[libraryId], directoryPath, search, sortBy, sortOrder, page })`，卡片复用 `ComicCard`，页码同步到 `?page=`，空状态/骨架屏/分页完整。
- **书架页改动**（`frontend/src/app/books/page.tsx`）：
  - `handleNavigateDirectory` 改为 `router.push(buildDirectoryPageUrl(activeDirectoryLibraryId, nextPath))`（书库未知时才回退旧原地筛选逻辑），目录卡片、面包屑、「全部作品」「返回上级」均进入新页面；
  - 多书库提示区的「目录分类」书库快捷按钮改为直接打开 `/directory/<libId>`；
  - 原 `apiToComic` 抽到 `frontend/src/lib/comic-mappers.ts` 供书架页与新页面共用；新增 `frontend/src/lib/directory-route.ts` 负责目录 URL 构造（逐段 `encodeURIComponent`）。
- **文档**：本文件第 22 节；无后端/API 变更。
- **验证**：`npm run build:all`（`tsc -b && vite build && copy-dist`）通过；Go 重新编译嵌入新版 `web/dist` → 本机 5080 重启 health 200，入口资源 `index-DXDPnO_o.js`；`GET /directory/test-lib` SPA 回退 200；用深度 2 书库「目录漫画」实测 `/api/libraries/<id>/directories` 与带 `directoryPath` 的 `/api/comics` 均 200 返回数据。按约定未提交 Git、未同步 NAS/GitHub。

### 23. 目录分类展示升级——搜索 / 排序 / 视图切换 / 大封面（2026-12-19）

- **需求**：书架页「目录分类」和 `/directory` 页当分类很多（按作者/社团建目录，上百个）时不好查找，旧卡片封面只有 44×36、名称被截断成「大本営 (TY…」，且一页塞 100 个过长。
- **后端**（`internal/store/library_directories.go`、`internal/handler/library_directories_handler.go`）：
  - `GET /api/libraries/:id/directories` 新增 `q`（本层目录名过滤：`normalizeTitleForSort` 折叠全半角/大小写/标点，空白分词后全部命中）与 `sort`（`name` 默认 / `works_desc` / `works_asc`，同作品数按名称排序）；过滤、排序都在分页前完成，`total` 为过滤后数量；非法 `sort` 返回 400。
- **前端公共组件** `frontend/src/components/DirectoryCategoryGrid.tsx`：
  - 卡片视图：3:4 大封面（`aspect-[3/4]` 圆角 + hover 缩放）、名称两行 `line-clamp-2` 不再截断、`N 部作品` 副标题、`hasChildren` 时右下角箭头；`variant="full"` 网格 2→8 列自适应，`variant="preview"` 为首页 8 个预览（2/4/8 列）。
  - 列表视图：`md:grid-cols-2` 紧凑行（小封面 + 完整名称 + 作品数 + 含子目录标注），适合大量分类快速扫读。
- **独立页** `frontend/src/app/directory/page.tsx`：
  - 目录分类工具条：搜索框（250ms 防抖、带清空按钮，空结果给出「清除搜索」）、排序下拉（名称 / 作品数从多到少 / 从少到多）、卡片/列表切换；每页 `24` 个分类（原 100），分页保留；
  - `q` / `dsort` / `dview` / `page` 同步到 URL（`replaceState`），排序与视图记忆到 localStorage（`directoryCategorySort` / `directoryCategoryView`）；从书架页带 `?q=` 进入可恢复搜索词；切换到其他目录时清空搜索词；
  - 作品区仍用原顶栏搜索 + 排序 + `viewMode`，与目录分类控件状态互相独立。
- **书架页** `frontend/src/app/books/page.tsx`：
  - 目录分类区块改为固定取 `pageSize=8`、`sort=name` 的预览，复用 `DirectoryCategoryGrid`（`variant="preview"`）；移除原 100 个/页列表与分页（及 `homeFilter:directoryPagination` 会话存储）；
  - 预览下方显示「仅显示前 8 个，共 N 个分类」+「查看全部 N 个分类 →」按钮跳 `/directory/<libId>`（继承当前 `effectiveDirectoryPath`）。
- **路由构造** `frontend/src/lib/directory-route.ts`：`buildDirectoryPageUrl(libraryId, path, query?)` 支持 `q/dsort/dview/page` 查询串。
- **API 层** `frontend/src/api/libraries.ts`：`LibraryDirectorySort` 类型；`fetchLibraryDirectories` / `getCachedLibraryDirectories` 支持 `q`/`sort`，缓存键包含两者。
- **文档**：`docs/API.md` 书库目录分类导航参数表与说明已更新。
- **验证**：`npm run build:all` 通过（入口 `index-B93h1b6G.js`）；Go 重新编译 → 本机 5080 重启 health 200；`go test ./internal/handler -run "Directory|Directories"` 通过；实测「目录漫画」库：默认名称序 `えーすけ(38)`、`大本営 (TYPE.90)(73)`，`sort=works_desc` 反序、`sort=works_asc` 升序、`q=え` / `q=type` / `q=大本 type` 各命中 1 条、`q=nomatch` 0 条、`sort=bogus` 返回 400。按约定只部署本机 5080，未提交 Git、未同步 NAS/GitHub。

### 24. 目录分类改为弹窗选择（2026-12-19）

- **需求**：不再使用 `/directory` 新页面，改为书架页内弹窗选目录；选定后在书架页原地筛选作品。
- **新增** `frontend/src/components/DirectoryCategoryDialog.tsx`：
  - 基于 `ModalDialog`（Esc / 点击背景关闭），桌面宽 `min(980px, 100vw-2.5rem)`，移动端近全屏；固定头部（标题 + 书库名 + 路径面包屑 +「返回上级」+「查看本目录作品 / 全部作品」+ 关闭）、固定工具条（搜索 250ms 防抖、排序下拉、卡片/列表切换）、中间滚动目录区（`DirectoryCategoryGrid`，每页 24）、固定底部分页；
  - 打开时定位到书架页当前目录并清空搜索；点带子目录的分类弹窗内下钻，点叶子分类或「查看本目录作品」回调 `onSelect(path)` 关闭弹窗；排序/视图沿用 `directoryCategorySort` / `directoryCategoryView` 本地记忆；
  - 新增多语言键 `directoryNav.viewCurrentDirectoryWorks`（`zh-CN.ts` 值 + 接口声明、`en.ts` 同步）。
- **书架页** `frontend/src/app/books/page.tsx`：
  - `handleNavigateDirectory` 恢复为原地 `setDirectoryPath` 筛选（多书库快捷按钮场景先切 `selectedLibraryIds` 再筛选）；
  - 目录卡片、面包屑、「全部作品」「返回上级」重新变为原地筛选；「查看全部 N 个分类」与多书库「目录分类」快捷按钮改为打开 `DirectoryCategoryDialog`；URL 继续通过 `?lib=&dir=` 同步（刷新/分享可直达筛选结果）。
- **移除** `frontend/src/app/directory/page.tsx`、`frontend/src/lib/directory-route.ts`；`main.tsx` 删除 `DirectoryPage` 懒加载与标题分支，保留 `directory/:libraryId/*` 重定向到 `/books?lib=<id>&dir=<path>` 兼容旧链接。
- **验证**：`npm run build:all` 通过（入口 `index-yY_ktcr5.js`）；Go 重新编译替换 → 本机 5080 重启 health 200；`/books` 返回新资源，`/directory/<libId>` 返回 SPA 200（前端重定向），目录接口 `q/sort` 数据正常。按约定只部署本机 5080，未提交 Git、未同步 NAS/GitHub。

### 25. 目录分类弹窗改为下滑无限加载（2026-12-19）

- **需求**：弹窗内的目录分类不翻页，改为滚动到底部自动加载下一页。
- **改动** `frontend/src/components/DirectoryCategoryDialog.tsx`：
  - 状态由单页 `listing` 改为累积列表 `nodes` + `total` + `hasMore` + `loaded`；每页仍为 24 个，按 `res.totalPages` 判断是否还有下一页，追加时按 `path` 去重；首屏仍优先读取 `getCachedLibraryDirectories` 缓存。
  - 滚动容器加底部哨兵，`IntersectionObserver`（`root` 为滚动区、`rootMargin: 200px`）进入视口时自动请求下一页，并在加载中/加载完成重新观察，内容不足以滚动时也会继续加载直到填满或加载完。
  - 底部固定分页条改为加载进度文案（`已显示 X / Y 个分类` / `Y 个分类已全部加载`）；列表尾部显示 `正在加载更多分类…` / `继续下滑加载更多` / `已加载全部 Y 个分类`，加载更多失败时保留已加载内容并显示「重试加载」。
  - 切换目录、搜索词（250ms 防抖）、排序或重新打开弹窗时中止进行中的请求并重置列表回第 1 页，切换目录/查询时滚动回顶部；面包屑由响应携带并校验 `parent` 一致。
  - 后端分页接口无改动。
- **验证**：`npm run build:all` 通过（入口 `index-Cmy4qkpF.js`）；Go 重编译替换 → 本机 5080 health 200；已按用户要求同步 NAS（备份 `backup/20261219-scroll/nowen-reader` sha256 `e135a3d0…`；新文件 41,595,040 字节 sha256 `edc2a1da…`）→ 容器启动后 health 200、首页资源 `index-Cmy4qkpF.js`、`/books` 与资源 200、日志无 panic、`directories` 接口 24 条/共 255 正常。未提交 Git、未推送 GitHub。

### 26. 目录分类弹窗支持调节封面大小 / 每行数量（2026-12-19）

- **需求**：弹窗内目录封面大小可调（即每行显示的数量）。
- **改动**：
  - `frontend/src/components/DirectoryCategoryGrid.tsx`：新增可选 `columns?: number`，传入时卡片视图改用内联 `gridTemplateColumns: repeat(N, minmax(0,1fr))`（覆盖默认响应式列数），不传保持原样（书架页预览 `variant="preview"` 不受影响）；列表视图忽略该参数。
  - `frontend/src/components/DirectoryCategoryDialog.tsx`：新增 `categoryColumns` 状态，取值 3~8（默认 6），保存到 localStorage `directoryCategoryColumns`；工具条在卡片视图下显示「每行 N 个」下拉（LayoutGrid 图标 + 下拉 3~8 个），切换列表视图时隐藏该控件；列数传入 `DirectoryCategoryGrid`。数量越少封面越大、越多封面越小。
- **验证**：`npm run build:all` 通过（入口 `index-B1-XDMDM.js`）；本机 Go 重编译替换 → 5080 health 200；已同步 NAS：备份 `backup/20261219-columns/nowen-reader`（sha256 `edc2a1da…`）→ 停容器上传 Linux 版（41,595,040 字节，sha256 `31751e35…`，内嵌 `index-B1-XDMDM.js`）→ 启动后 health 200、首页资源一致、`/books` 与资源 200、日志无 panic。未提交 Git、未推送 GitHub。

### 27. 修复归档自然排序对超长数字串 panic（2026-12-19）

- **现象**：漫画详情/阅读页加载失败，返回 `internal server error: strings: negative Repeat count`（NAS 日志 `[PANIC] GET /api/comics/<id>/pages|page/0|thumbnail`）。
- **根因**：`internal/archive/archive.go` 的 `naturalSortKey` 用 `strings.Repeat("0", 20-len(num))` 给每个数字段补零到 20 位；当压缩包内条目的文件名（或路径）包含超过 20 位的连续数字（如长 ID / 时间戳）时，`20-len(num)` 为负数触发 panic。`/pages`、`/page/:n`、`/thumbnail` 均会经 `GetImageEntries` → `naturalLess` → `naturalSortKey` 走到这里。
- **修复**：仅在 `len(num) < 20` 时补零，超过 20 位的数字段原样写入（不再计算负补零数）；排序规则其余不变。`internal/store/group_crud.go` 的同名实现是循环补零，本身不会 panic，未改。
- **测试**：新增 `internal/archive/natural_sort_test.go`（超长数字键不 panic + 正常自然排序；真实构造含 30 位数字文件名的 CBZ 调用 `GetImageEntries` 成功返回 3 张图），`go test ./internal/archive -run "NaturalSort|GetImageEntriesWithLongDigit"` 通过。
- **部署**：本机 5080 重编译替换，health 200；NAS 备份 `backup/20261219-natural-sort/nowen-reader`（sha256 `31751e35…`，与升级前一致）→ 停容器上传 Linux 版（41,595,040 字节，sha256 `253cdd07…`）→ 启动，health 200、重启后日志无新增 panic。未提交 Git、未推送 GitHub。

### 27. 修复归档自然排序对超长数字串 panic（2026-12-19）

- **现象**：漫画详情/阅读页加载失败，返回 `internal server error: strings: negative Repeat count`（NAS 日志 `[PANIC] GET /api/comics/<id>/pages|page/0|thumbnail`）。
- **根因**：`internal/archive/archive.go` 的 `naturalSortKey` 用 `strings.Repeat("0", 20-len(num))` 给每个数字段补零到 20 位；当压缩包内条目的文件名（或路径）包含超过 20 位的连续数字（如长 ID / 时间戳）时，`20-len(num)` 为负数触发 panic。`/pages`、`/page/:n`、`/thumbnail` 均会经 `GetImageEntries` → `naturalLess` → `naturalSortKey` 走到这里。
- **修复**：仅在 `len(num) < 20` 时补零，超过 20 位的数字段原样写入（不再计算负补零数）；排序规则其余不变。`internal/store/group_crud.go` 的同名实现是循环补零，本身不会 panic，未改。
- **测试**：新增 `internal/archive/natural_sort_test.go`（超长数字键不 panic + 正常自然排序；真实构造含 30 位数字文件名的 CBZ 调用 `GetImageEntries` 成功返回 3 张图），`go test ./internal/archive -run "NaturalSort|GetImageEntriesWithLongDigit"` 通过。
- **部署**：本机 5080 重编译替换，health 200；NAS 备份 `backup/20261219-natural-sort/nowen-reader`（sha256 `31751e35…`，与升级前一致）→ 停容器上传 Linux 版（41,595,040 字节，sha256 `253cdd07…`）→ 启动，health 200、重启后日志无新增 panic。未提交 Git、未推送 GitHub。

### 28. 修复系列刮削无法使用哔咔 / 禁漫源（2026-12-19）

- **现象**：系列详情页「刮削元数据」里即使开启了哔咔（bika）/ 禁漫（jm）源，搜索也没有这两个源的结果；单本刮削与旧 `/api/groups/:id/scrape-metadata` 正常。
- **根因**：`internal/handler/series_scrape_handler.go` 的 `filterSeriesMetadataSources` 白名单只包含 anilist/bangumi/mangadex/mangaupdates/kitsu/googlebooks/bangumi_novel/anilist_novel，未包含 `bika`、`jm`，系列接口在调用 `service.SearchMetadata` 前把这两个源直接过滤掉了（前端面板仅在后台开启成人向源时才显示这两个选项，所以更容易误导）。
- **修复**：白名单增加 `bika`、`jm`（仅漫画内容类型且在后台 `adultSourcesEnabled` 开启时放行；小说类型仍剔除；provider 自身的 `Enabled()` 也会再校验一次后台开关），去重逻辑不变。
- **测试**：`internal/handler/series_scrape_handler_test.go` 新增 `TestFilterSeriesMetadataSourcesAdultProviders`（开关关闭时剔除 / 开启时保留且去重 / 小说类型剔除），与 `TestApplySeriesScrapedMetadata` 一起通过。仅后端改动，前端与 API 无变更。
- **部署**：本机 5080 重编译替换，health 200。按约定未提交 Git、未同步 NAS/GitHub。

### 29. 发布前准备：提交、App 构建与 NAS 更新（2026-12-19）

- 服务端与前端全部改动提交为 `143ad1b`（转移书库二期、目录分类弹窗、系列刮削修复、README 更新），App 源码同步提交为 `7915fb0`；`all.json` 保持未跟踪，不提交。
- App 使用当前源码构建两枚同版本 APK：`NowenReader-PRO-v1.0.0-6.apk`（arm64，sha256 `3e6bae63…`）与 `NowenReader-PRO-v1.0.0-6-x64.apk`（x64 模拟器，sha256 `4167ed83…`），校验文件 `app/SHA256SUMS.txt` 已生成。构建后 `pubspec.yaml` 版本推进至 `1.0.0+7`，`app_version.dart` 为 `v1.0.0-6`。
- NAS 已按约定先备份旧二进制到 `/volume1/docker/nowen-reader-pro/backup/20261219-gitpush/nowen-reader`（sha256 `253cdd07…`，与升级前一致），再上传 Linux 版（41,595,040 字节，sha256 `fbb2e255…`，内嵌 `index-B1-XDMDM.js`）并重启容器；health 200、/books 200、日志无 panic。
- README / README.en.md 已更新：移除已取消的客户端独立画质开关说明，补充转移书库、目录分类弹窗、系列分享/刮削、长数字文件名修复，并把「不分发 APK」改为 Releases 下载说明。
- 待 GitHub 凭据确认后：推送两个新提交到 `private/nowen-reader-plus`，创建 `app-1.0.0-6` Release 上传两枚 APK 与 SHA256SUMS，并用 GitHub API 更新仓库详情页描述 / topics。

### 30. 系列封面自定义修改（2026-12-19）

- **需求**：系列漫画封面支持自己修改，方案复用独立作品（漫画/小说）已有的封面方案（上传本地图片 / 输入 URL / 平台获取 / 第一张图 / 内页选图 / 恢复默认）。
- **后端**：`internal/handler/images.go` 把 `UpdateCover` 的核心抽成共用函数 `applyCoverUpdate(c, ownerID, isSeries, cachePath, saveCover, resetCover)`，单本与系列共用；新增 `UpdateSeriesCover`（`POST /api/series/:id/cover`），写入系列专用缓存 `SeriesCoverCachePath`，读取端 `GetThumbnail` 对 `series_` 前缀优先命中该缓存，因此无需改动读取链路。系列无自身文件，从内容取图（`useFirstPage`/`pageIndex`/`embeddedImageIndex`）时请求体用 `comicId` 指定系列内某一卷，服务端校验该卷属于系列且用户有权访问其书库；保留原方案「先验证编码再清缓存」的安全语义。`routes_series.go` 注册路由（沿用 series 组 AuthRequired + handler 内 manage 校验）。
- **前端**：新增 `components/SeriesCoverEditor.tsx`（自建封面展示 + 编辑组件，逻辑对齐漫画页封面方案，不改动漫画页/小说页零回归）；系列详情页封面区替换为该组件。选项一致：上传本地图片 / 输入图片 URL / 从漫画平台获取 / 使用第一张图 / 从内页选择 / 恢复默认；从内页选图弹窗顶部可切换系列内的卷。成功后失效 SW 缓存与漫画列表缓存并刷新版本号。
- **验证**：`go build ./...`、`go test ./internal/handler -run "UpdateCover|Series"`、`tsc -b`、`npm run build:all` 全通过。本机 5080 重编译替换重启（新 PID 37904，health 200，入口 `index-CegN9s55.js`）。端到端实测：非图片上传被拒（不破坏原封面）→ 图片上传成功且封面由 307 变 200（缓存命中）→ 从内页选图成功（带 comicId，缺 comicId 被拒）→ 重置回退 307 且缓存清除 → 未授权 401 / 系列不存在 404。测试图片已清理。
- **部署**：按约定只部署本机 5080，未提交 Git、未同步 NAS/GitHub。

### 31. 系列默认封面改为第一本书的封面（2026-12-19）

- **问题**：系列封面改用 `GET /api/comics/series_<id>/thumbnail` 后频繁不显示。该接口在未命中自定义封面缓存时用 307 重定向到封面卷的漫画缩略图 URL，重定向链经 Service Worker 的 cache-first（IMAGE_CACHE）缓存后易裂图，且漫画封面若指向失效的外部刮削 URL 也会导致空白。
- **修复**：`internal/handler/images.go` 的 `serveSeriesCoverThumbnail` 去掉回退处的 307 重定向，改为直接 `service.GetComicThumbnail(coverComicId)` 读取第一本书（封面卷）的本地缩略图并以 200 返回（带 Content-Type/ETag/Cache-Control）。仅当该卷封面读取失败时才回退到刮削封面 URL。用户自定义封面缓存分支保持不变、仍然优先。
- **效果**：默认封面稳定显示第一本书的封面；自定义封面上传/选图/恢复默认均正常。前端组件无需改动（仍用 `?v=coverKey` 规避缓存）。
- **验证**：`go build ./...` 通过；本机 5080 重编译重启（health 200）。端到端实测：两个系列封面均直接 200 image/jpeg（不再 307）→ 上传自定义封面命中缓存（4095B）→ 恢复默认回退第一本书封面（58480B）。
- **部署**：按约定只部署本机 5080，未提交 Git、未同步 NAS/GitHub。

### 32. 书源校验/搜索健康与在线书源交互调整（2026-12-19）

- **需求一｜搜索结果会话级保留**：在线书源聚合搜索页（`/sources`）切换页面/重挂载后结果不再被清空。`frontend/src/lib/source-search-cache.ts` 新增 `saveLastSnapshot/loadLastSnapshot/clearLastSnapshot`，用 sessionStorage 存「最近一次搜索结果」（无 TTL、页面关闭才清、下次搜索覆盖）。`sources/page.tsx` 搜索完成时同时写 localStorage 多快照与会话快照；挂载时若 URL 无 q、或 URL q/page/group 与会话快照一致，直接铺结果不发请求（深链/新关键词仍走真实搜索）。
- **需求二｜校验不自动禁用、连续失败不暂停搜索**：
  - `internal/source/verify.go` 的 `finalize()` 去掉失败写健康记录、成功 Reset 的副作用（校验只报告，不改运行状态），删除无用的 `failureReason()`。
  - `internal/handler/source_handler.go` 删除 `reclassifyAfterVerify()`，VerifySource/VerifySources 不再自动停用或移动分组；「校验全部」改为校验全部实例（不再特殊包含「校验失败」分组）。
  - `internal/source/health.go` 的 `cooling()` 恒返回 false，`ShouldSkipSource()` 因此恒 false——连续失败只作诊断记录，不再把书源踢出聚合搜索；健康记录仍保留 success/failure/consecutiveFailures/lastError。
  - 前端 `SourceManagementPanel.tsx` 去掉「已暂停搜索」筛选与标签，更新所有「自动停用/自动进组」文案为「校验只报告」；健康页「连续失败 N 次」标注「不影响搜索」。
  - 同步更新 `health_test.go`：`TestFailuresNeverParkSource`（失败不再暂停、记录仍累计）、`TestResetSourceHealth`（重置只清记录）。
- **需求三｜校验报告按错误类型一键操作**：`VerifyReport` 新增 `diagnoseVerify()`，按失败步骤 key 与错误文案推断类型（配置错误 / 站点失效→删 / 站点不可达→停用 / 搜索·详情·目录·正文规则失效→编辑）；报告底部提供「停用/启用」「编辑规则」「删除」按钮，删除需二次确认，推荐动作高亮。两处调用（书源列表、搜索健康）都传入 instance 与回调。
- **需求四（追加）｜测试搜索框行内展开**：点书源放大镜不再把测试搜索面板渲染到列表最底部，而是在该书源行内就地展开（`openTest` 同时展开该行）；删除底部独立面板。
- **需求五（追加）｜测试搜索结果可交互**：结果标题可点击打开 `/online/<virtualId>` 阅读；每项新增「加入书库/移出书库」按钮（调 `setOnlineLibrary`，带 title/author/description/coverUrl/type）与独立「阅读」链接；本地维护 `testLibraryIds/testPendingIds` 即时反馈。
- **验证**：`tsc -b`、`go build ./...`、相关单测全部通过；前端 `build:all` 成功（入口 `index-D22zAEmb.js`）。本机 5080 重编译重启（health 200，PID 59344）。端到端实测：健康接口 86 条记录 `parked` 全 false（含连续失败 8 次的源）；校验一个启用源（7979875c…，score 33 未通过）前后 enabled/group 完全不变。
- **部署**：按约定只部署本机 5080，未提交 Git、未同步 NAS/GitHub。

### 33. 搜索结果改为内存快照（切页保留 / 刷新清空）+ 按错误类型批量处置（2026-12-19）

- **需求一｜搜索结果切页保留、刷新清空**：上一版用 sessionStorage 存快照，但只在流式 `onDone` 才写；搜索中途切走会 abort 流导致快照从未保存，且 sessionStorage 刷新后仍在（与「刷新清空」相悖）。
  - `frontend/src/lib/source-search-cache.ts` 重写为**模块内存快照**（`lastSnapshot` 变量，不落 storage）：`saveLastSnapshot/loadLastSnapshot/clearLastSnapshot` 语义不变；新增 `consumeFirstBoot()`（sessionStorage 标记 `nowen.online.searchBooted`）区分「全新深链」与「刷新」。
  - `sources/page.tsx`：`runSearch` 移除 localStorage 多快照命中分支，改为流式 `onGroup`/`onFailure`/`onDone` 每轮即时 `persist()` 写内存快照（中途切走也保住已见结果）；启动逻辑重写——有内存快照就无条件恢复（切页/返回），无快照时仅「标签页首次加载且 URL 带 q」才自动搜索，刷新（非首次）保持空列表；显式搜索/刷新结果/翻页始终走网络。移除 `skipCache` 选项。
- **需求二｜校验报告按错误类型批量处置**：`SourceManagementPanel.tsx` 搜索健康页汇总卡片新增「按错误类型批量处置」区。
  - `diagnosisBuckets` useMemo：按 `diagnoseVerify()` 标签把未通过的书源归并，分别记 enabled / disabled 列表与建议动作。
  - `batchToggleDiagnosis()`：整批停用（仅 enabled）/ 启用（仅 disabled），逐个 `setSourceEnabled` + `patchInstance`，汇总成功数并刷新健康。
  - `batchDeleteDiagnosis()`：二次确认后逐个 `deleteSourceInstance`，收集成功 id 统一清理校验结果/编辑器/测试态并 `load()`，汇总成功/失败。
  - 新增 state `batchDiagnosisBusy` / `batchDeleteConfirm`；更新健康页说明文案。API/LOCAL_CHANGES 文档同步。
- **验证**：`npx tsc --noEmit` 两次均通过（exit 0）。
- **部署**：按约定只部署本机 5080，未提交 Git、未同步 NAS/GitHub。

## 34. 在线书源 Cookie 挑战自动应对（2026-12-19，未提交）

- **需求**：站点频率风控下发一次会话 Cookie 挑战（403 + Set-Cookie，携带后恢复）；用户要求实现完整机制（自动存 Cookie + 携带重试 + 按书源开关 + 持久化 + App 提示文案）。
- **后端**：
  - 新增 `internal/source/cookie_store.go`：按 `书源ID + 域名` 持久化 Cookie 到 `data/source-cookies.json`，线程安全；`cookieHeaderFor/storeSetCookies/clearSourceCookies`，过期自动清除、按名排序稳定输出。
  - `internal/source/fetch.go`：新增 `WithCookieContext(ctx, sourceID, enabled)` 传递书源上下文；`FetchDetailed` 抽出 `doRequest`（每次重建请求/POST body），开启 Cookie 存储的书源请求自动携带 Cookie，遇 `403 + Set-Cookie` 保存并重试一次（最多一次），并记住任何响应下发的 Set-Cookie。显式 Cookie 头优先不覆盖。
  - `internal/source/legado.go`：`LegadoProvider.cookieStoreEnabled()`（读 `instance.Options["cookieStore"]`，默认关）与 `requestContext()`；`fetchAndContextWith`/`fetchWithOptions`/`Image` 三处出站请求都带上上下文。
  - `internal/source/jsengine.go`：`jsScope.fetchResult` 的 JS `java.ajax` 链路也带上书源 Cookie 上下文。
  - `internal/source/instances.go`：`DeleteInstance` 删除书源时清除其持久化 Cookie。
  - 单测 `internal/source/cookie_challenge_test.go`：验证 403 挑战重试一次、Cookie 持久化、第二次请求免 403，以及关闭开关不重试（`NOWEN_ALLOW_PRIVATE_SOURCES=1 go test ./internal/source/` 全通过）。
- **前端**：`SourceManagementPanel.tsx` 书源编辑表单新增「Cookie 存储」开关与用户给的使用提示文案；`openEdit` 读取 `options.cookieStore === "1"`；`handleSave` 保留其它 options（如 allowedHosts）再写入/删除 cookieStore，避免整表覆盖。
- **文档**：API.md 新增「在线书源 Cookie 挑战（频率风控）」章节。
- **验证**：`npx tsc --noEmit` exit 0；`go test ./internal/source/` 全通过。
- **部署**：按约定只部署本机 5080，未提交 Git、未同步 NAS/GitHub。

## 35. 在线书源正文对称解密 createSymmetricCrypto（2026-12-19，未提交）

- **背景**：用户问 kettlerunsports.org（实为"倚天中文网"笔趣阁克隆站）"获取失败"及正文 `webView:true` 能否修复。实测该站 403 Cookie 挑战（已由第 34 节解决）；正文页把 AES-CBC+ZeroPadding 密文 base64 塞进 `x("<data>","encryptedDatastr","<iv>")`，JS 解密后写入 `#booktxthtml`。结论：无需无头浏览器，Go 原生 AES 即可解；而 JS 引擎的 `createSymmetricCrypto` 此前是空壳（全部方法抛错），导致书耽等加密正文源失效。用户选"完整实现 AES"。
- **后端**：新增 `internal/source/crypto_aes.go`：`newSymmetricCrypto(transformation,key,iv)` 解析 AES/CBC|ECB|CTR|CFB|OFB + PKCS5/7|Zero|No|ISO10126 padding，实现 encrypt/decrypt 的 str/base64/hex/urlsafe 方法；密文入参 base64 优先、hex 次之、原样兜底。`internal/source/jsengine.go`：`jsBytes()` 把 goja 的 `[]int`/`[]interface{}`/string 转 `[]byte`；`java.createSymmetricCrypto` 空壳替换为真实绑定，对齐 Legado SymmetricCrypto 接口。
- **测试**：`crypto_aes_test.go`（真实站点密文解密出 5411 字正确中文 + PKCS5 往返 + 7 种模式往返）、`jsengine_test.go` 的 `TestJSRuleSymmetricCrypto`（goja 规则里调 decryptStr 往返）；`NOWEN_ALLOW_PRIVATE_SOURCES=1 go test ./internal/source/` 全过。
- **文档**：API.md 新增「在线书源正文对称解密（createSymmetricCrypto）」章节。
- **部署**：按约定只部署本机 5080，未提交 Git/NAS/GitHub。

## 36. 倚天中文网书源正文规则接入 AES 解密（2026-12-19，未提交）

- **背景**：第 35 节实现了 `createSymmetricCrypto` 通用 AES 能力，但用户反馈"这个书源还是没正文"——根因是书源本身 `ruleContent.content` 仍是老的 `@css:#booktxthtml p@text`（依赖 WebView 渲染的空容器），从未改成调用解密函数。能力有了，规则没接上。
- **修复**：更新 `.cache/sources.json` 中「倚天中文网」(`6a1498ea-be46-4e57-9da7-3d0de87983ce`) 的 `ruleContent.content` 为 `@js:` 规则：从章节页 HTML 正则提取最长的 `x("密文","key","iv")`（正文那段密文最长），还原 `\u002b`/`\/` JS 转义，再 `java.createSymmetricCrypto("AES/CBC/ZeroPadding", java.strToBytes(key), java.base64DecodeToByteArray(iv)).decryptStr(密文)` 得到正文；保留原 `nextContentUrl` 续页规则；更新 bookSourceComment。改前已备份 `.cache/sources.json.bak-kettle-*`。
- **验证**：新增自包含回归测试 `internal/source/kettle_rule_test.go`（用 `testdata/biquge_aes_cipher.txt` 密文构造含 JS 转义的 x() 页面，验证规则解出 2043 字正确中文）。重启 5080 后走真实 HTTP 端到端：正文接口返回 2043 字 / 40 段正常中文，Cookie 挑战自动处理成功。
- **说明**：搜索接口仍会偶发 403，是该站"搜索 30 秒间隔"频率限制（书源注释已注明），与正文解密无关，稍后重试即可。
- **部署**：按约定只部署本机 5080（重启生效），未提交 Git/NAS/GitHub。

## 37. 章节 URL 的 ,{...} 选项后缀导致在线书章节 404（2026-12-19，未提交）

- **背景**：用户反馈"5080 里还是加载失败"。日志显示阅读在线书 `/xs/95340/` 时 `/api/comics/online:.../chapter/0`、`/chapter/1` 全返回 404，但书源层 `/content/` 接口正常。根因：书源 `ruleToc.chapterUrl` 里 `##$##,{"webView":true}` 给每个章节 URL 追加了选项后缀，manifest 生成时 `p.resolve(chapterRef)` 把大括号 URL 编码成 `%7B%22webView%22:true%7D` 存进 ref；阅读时把该编码串当 URL 请求 → 404。系统不支持 WebView，正文靠 AES 解密，这个后缀纯属噪音。
- **修复**（`internal/source/legado.go`）：① manifest 生成章节 ref 时先 `stripRequestOptions(chapterRef)` 再 resolve，存干净 URL；② `LegadoProvider.Content`  likewise 先 `splitURLAndOptions(itemRef)` 剥后缀再 resolve（兜底兼容历史 ref），并用新增的 `fetchAndContextOpts` 把真实选项（POST/headers）带上请求；③ 抽出 `fetchAndContextOpts` 供 `fetchAndContextWith` 复用。
- **影响面**：统计 110 个书源，仅「倚天中文网」「找书神器a」「爱丽丝书屋」「红袖添香」4 个用 webView 后缀，无书源依赖章节 URL 的 POST 选项，剥离安全。`splitURLAndOptions` 对单引号 `,{'webView': true}` 也返回正确 target（JSON 解析失败时忽略选项），一并覆盖。
- **验证**：新增 `internal/source/chapter_options_suffix_test.go`（manifest 存干净 ref + 带后缀 Content 都能解出正文）。重新编译部署 5080，调 `DELETE /api/sources/cache` 清掉旧 manifest 缓存后端到端：`/chapter/0` 返回 200、2040 字正确中文，标题正确。
- **注意**：书架里已缓存的旧 manifest 需清缓存或等刷新（`RefreshDetail` 也会删 manifest 缓存）才会换成干净 ref；本次已全局清缓存。
- **部署**：只部署本机 5080，未提交 Git/NAS/GitHub。

## 38. 书源导出功能（2026-12-19）

- **需求**：用户要「增加书源导出功能」。确认口径：导出为开源阅读 3.0 兼容书源 JSON（可回灌本系统/阅读 App）、按分组导出、入口放在「导入书源」区块内。
- **后端**：`internal/source/legado_import.go` 新增 `ExportLegadoSources(groupFilter)`——导入的逆操作：遍历 legado 实例，按当前分组过滤（`""`=全部，`__ungrouped__`=未分组），以存储的 `legadoJson` 为规则真源解析 `LegadoSource`，再用实例当前字段覆盖 name/url/enabled/group（这些可在 UI 单独改），保留未知字段。`internal/handler/source_handler.go` 新增 `ExportSources`，`routes_source.go` 在 admin 组加 `GET /api/sources/export?group=`，返回 `{sources,count,group}` 信封。
- **前端**：`api/sources.ts` 加 `exportLegadoSources(group)` 与 `downloadJSON()`；`SourceManagementPanel.tsx` 在导入区块内加「导出书源」区（分组下拉复用 buckets + 导出按钮，浏览器下载 `书源-<分组>-<日期>.json`）；新增 `FileDown` 图标。分组哨兵 `ALL_GROUPS` 省略传参=全部，空 key 转为 `__ungrouped__`。
- **测试**：`internal/source/legado_export_test.go` 覆盖 round-trip（规则/未知字段保留）、UI 字段覆盖（改名/停用）、分组与未分组过滤、导出为合法书源数组。`tsc --noEmit` 通过；`go test ./internal/source/ ./internal/handler/` 全过；`npm run build:all` 通过。
- **端到端**（本机 5080）：全部导出 110 个（790KB）、未分组 1 个、「花火」分组 10 个且每条 `bookSourceGroup=花火`、规则字段齐全。新 bundle `index-9L9OsrSS.js`，health 200。
- **部署**：本机 5080 已重启生效；Git 提交/NAS/GitHub 同步待用户确认。

## 39. 请求层兼容性增强（2026-12-20）

- **需求**：用户问「书源好多失败的能增加兼容性吗」。诊断 87 个失败源：403（29）、连接失败 EOF/网关（17）、TLS 证书/超时（6）可改善；域名失效 DNS（10）、规则不全（10）、HTTP 404（6）改不了只能换源。用户勾选全部四项增强，范围先本机 5080。
- **根因**：请求层默认 UA 是 `NowenReader/1.0`（小说站普遍拦截 → 403 大头）；站点可达校验用裸 `Fetch` 不带书源 header；403+Set-Cookie 挑战只对开了 Cookie 存储的 2/110 个源生效；无瞬时错误重试；证书校验失败无降级。
- **改动**（`internal/source/fetch.go` 为主）：
  - 默认 UA 换主流 Chrome UA（`defaultUserAgent`），书源 header 仍可覆盖。
  - 站点可达校验（`verify.go`）改 `FetchWithHeaders` 并带书源 header + cookie context。新增包级 `cookieStoreEnabled(instance)`/`legadoHeaderOf(instance)`，provider 方法复用。
  - 403+Set-Cookie 挑战改为**所有源**内存重试一次（`extraCookies` 不落盘），仅 opt-in 源持久化；真 403 无 cookie 不重试。cookie 合并 `mergeCookies`（挑战 cookie 覆盖同名）。
  - 瞬时状态码 429/502/503/504 + 网络 EOF/reset 退避重试（`transientRetryLimit=2`，线性 300ms/600ms），有上限快速失败。
  - TLS 证书校验失败时降级：`insecureTLSClone` 克隆 transport 设 `InsecureSkipVerify=true`，仅重试一次；正常站点仍严格校验，只有自签/过期证书站点降级。
  - SSRF 防护（checkPublicHost / Redirect guard）与 Cookie 持久化语义保持不变。
- **测试**：`internal/source/fetch_compat_test.go` 新增 6 个测试（浏览器 UA、无 CookieStore 也能挑战重试、瞬时重试与上限、TLS 跳过、x509 错误识别）；更新 `cookie_challenge_test.go`（关闭存储时改为「内存重试但不持久化」）。全量 `go test ./internal/source/ ./internal/handler/` 通过。
- **端到端**（本机 5080）：校验之前 403 的 kkbiquge 源，「站点可达」从 403 → HTTP 200（48143 字节）；其余源仍 403 系本机直连超时（000/301）或搜索规则失效，属改不了的类。health 200。
- **部署**：仅本机 5080 已重启生效；未提交 Git / 未同步 NAS/GitHub（按用户本次选择）。

## 40. 书源列表「在浏览器打开书源」（2026-12-20）

- **需求**：用户要求「书源列表增加功能 在浏览器打开书源」。
- **前端**：`frontend/src/components/SourceManagementPanel.tsx` 每本书源行的操作区新增外链按钮（`ExternalLink`），展开详情里的地址也改成可点击链接，均以 `target="_blank" rel="noopener noreferrer"` 打开新标签。
- **URL 处理**：新增 `sourceHomepage()`：从实例的 `baseUrl` 读取站点首页，缺失协议时依次尝试 `https://` / `http://`，只接受 http(s)，并去掉导入书源常见的 `#🎃` / `##标记` 这类 fragment；无有效地址时按钮置灰并提示「该书源没有可用的网址」。
- **验证**：`npx tsc --noEmit` 通过；构建并部署本机 5080 后，在书源列表可见新按钮，点击按规范化后的首页地址打开。
- **部署**：本机 5080 已重启生效；Git/NAS/GitHub 同步见第 41 节。

## 41. Git 提交与 GitHub / NAS 同步（2026-12-20）

- **提交**：`e07139a feat(source): 书源导出、请求兼容性增强与列表浏览器打开`，包含第 38~40 节全部改动（13 个文件，755 行新增）。
- **验证**：`npx tsc --noEmit` 通过；`NOWEN_ALLOW_PRIVATE_SOURCES=1 go test ./internal/source/ ./internal/handler/` 全过。
- **GitHub**：已推送到 `private/nowen-reader-plus`（`asdjnvb/nowen-reader-plus`），远端 `refs/heads/nowen-reader-plus` 已确认指向 `e07139a`。
- **NAS**：重新构建 `linux/amd64` 静态二进制（41,672,864 字节，SHA-256 `08193a68…ce675`），与本地构建校验和一致；旧文件备份为 `backup/nowen-reader-20261220-browseropen` 及 `backup/nowen-reader`。替换 `/volume1/docker/nowen-reader-pro/nowen-reader` 后重启容器。
- **验证**：容器 RUNNING，端口 `6681 → 3000` 正常；启动日志显示 `Version: nas, Commit: e07139a`，`Server started on http://localhost:3000/`。新前端块 `SourceManagementPanel-C6jqJdi6.js` 已嵌入二进制。

## 42. 设置→关于页清理与 GitHub 链接替换（2026-12-23）

- **需求**：删除设置→关于里的原作者内容（Nowen 开源实验室/公众号、更新日志、意见与 Bug 反馈、QQ 群、支持作者赞赏）及页脚 `Made with ❤️ by Nowen`，GitHub 按钮改为用户仓库。
- **前端**：`frontend/src/app/settings/page.tsx` 的 `AboutPanel` 移除上述卡片、二维码资源、联系方式、赞助状态与 footer；保留版本信息卡、技术栈、本地 API Docs；GitHub 按钮指向 `https://github.com/asdjnvb/nowen-reader-plus`；清理不再使用的 `Heart`/`ChevronDown`/`Mail` 导入。
- **未改**：README/NOTICE 中按派生声明要求保留的上游署名链接；其他设置子页未动。
- **验证**：`npx tsc --noEmit`、`npm run build:all` 通过；构建产物不再包含 `cropflre/nowen-reader`、`Made with`、`nowenlab@qq.com`、`nowen-note`；本机 5080 health 200。

## 43. 元数据编辑「原作」选择器同步到 Web（2026-12-23）

- **背景**：App 元数据编辑页（`metadata_edit_page.dart`）已有「原作」单选选择器，本次同步到 Web 漫画详情页的元数据编辑。
- **组件**：新增 `frontend/src/components/PublisherPickerDialog.tsx`，基于 `ModalDialog`：顶部搜索框；已有原作按引用数降序（同数量按名称）排序并截断前 80 项，超出提示继续输入缩小范围；点一项回填并关闭；空态区分「还没有已有原作」与「没有匹配……」。
- **页面**：`frontend/src/app/comic/[id]/page.tsx` 的「原作」输入框右侧新增选择按钮（`aria-label="从已有原作选择"`）；进入元数据编辑时静默请求 `GET /api/publishers`，失败忽略不影响编辑；仍可手输新建，保存逻辑未改。

- **验证**：`npx tsc --noEmit`、`npm run build:all` 通过；构建产物 `page-BZaT4bE9.js` 含「选择原作」与实时联想；带登录会话请求 `/api/publishers` 返回 75 条原作及引用数；本机 5080 重启后 health 200，新前端块 `page-BZaT4bE9.js`、`page-CU-hT2Pj.js` 均 200。
- **部署**：本机 5080 已重启生效；Git/NAS/GitHub 同步见第 45 节。

## 44. 元数据编辑「原作」输入实时联想下拉（2026-12-23）

- **需求**：在「原作」输入框输入时实时显示联想候选下拉。
- **实现**：`frontend/src/app/comic/[id]/page.tsx` 基于 `publisherOptions` 做大小写不敏感的包含匹配，引用数降序（同数量按名称）排序，最多 8 项；输入框 `role="combobox"` + 下拉 `role="listbox"`，支持 ArrowDown/ArrowUp 高亮、Enter 选中、Escape 关闭；鼠标悬停高亮、点击回填；无匹配时提示「保存时将按新原作写入」；`onBlur` 延迟 120ms 关闭以兼容点击。
- **兼容**：仍可手输新建，保存逻辑未改；`startEditMetadata` 时重置下拉状态；选择弹层（第 43 节）保留。
- **验证**：`npx tsc --noEmit`、`npm run build:all` 通过；本机 5080 health 200。

## 45. Git 提交、GitHub/NAS 同步与 App v1.0.18 发布（2026-12-23）

- **Web 提交**：`774ca98 feat(web): 关于页清理与 GitHub 地址替换、元数据原作选择器与实时联想`（第 42~44 节）。
- **App 同步**：`f0c67e0 feat(app): 同步安卓客户端最新源码至 v1.0.18`，把 `D:/nowen/nowen-reader-app` 源码同步到 `app/`（42 个文件，+3713/-418）：版本号改为 `v主.次.build`、检查更新、设置备份与恢复、诊断日志、触觉反馈、书签管理、音量键翻页、屏幕方向、原作选择弹层、系列/合集分类标签、快捷方式与 `nowen://` 深链、下载通知、空状态优化与新增 3 个测试文件；不包含构建产物/备份/截图。
- **验证**：App `flutter test --no-pub` 28 项全部通过。
- **GitHub**：两个提交已推送到 `private/nowen-reader-plus`；新建 Release `app-1.0.18`（`https://github.com/asdjnvb/nowen-reader-plus/releases/tag/app-1.0.18`），附件 `NowenReader-PRO-v1.0.18.apk`（24,997,402 字节，SHA-256 `1a8c835d…12e5c8`）和 `SHA256SUMS.txt`；确认 latest Release 指向该版本、APK 可下载（206）。
- **NAS**：交叉编译 `linux/amd64` 静态二进制（41,672,864 字节，SHA-256 `337cdc85…a7866`），远端校验一致；旧文件备份为 `backup/nowen-reader-20261223-web`。替换 `/volume1/docker/nowen-reader-pro/nowen-reader` 后重启容器。
- **验证**：容器 `RUNNING`，端口 `6681 → 3000` 正常；启动日志显示 `Version: nas, Commit: f0c67e0`、`Server started on http://localhost:3000/`；新前端块 `page-BZaT4bE9.js`（含「选择原作」与 GitHub 地址）已嵌入二进制。

## 46. 书架「打开漫画返回定位」（2026-12-23）

- **需求**：打开漫画返回后定位到之前漫画位置。
- **实现**：
  - `frontend/src/app/books/page.tsx`：持续把滚动位置、视口锚点卡片、打开的作品与当前列表条件签名写入 `sessionStorage`（`homeShelfSnapshot` / `favoritesShelfSnapshot`）；点击卡片链接、右键「阅读/详情」前再精确记录一次。返回书架且列表条件一致时，按锚点卡片所在视口位置恢复并多次校准（用户主动滚动或按键即取消），打开的作品短暂高亮 2.6 秒。去掉旧的卸载时保存（避免 Next 路由切换先把滚动归零）与 `?tags=` 直接跳顶部的特判，改由列表签名判断；换筛选、换页、换书库不会误跳回旧位置。
  - `frontend/src/components/ComicCard.tsx`：卡片根节点增加 `data-comic-id`，新增 `located` 高亮属性，`onClick` 回调带上事件，封面与标题链接均触发回调。
  - `frontend/src/components/library-book-card.css`：新增 `.library-card-located` 高亮动画。
- **验证**：`npx tsc --noEmit`、`npm run build:all` 通过；构建块 `page-Cz_RBY9Z.js`；无头浏览器实测：在滚动 y=450 处点击视口内漫画 `60ecc16a999f` 进入 `/reader/...`，`history.back()` 返回 `/books` 后 y 恢复 450、该卡片 top 由 370.75 恢复为 370.75，并带有 `library-card-located` 高亮。
- **部署**：仅本机 5080（`dev-20261223-shelflocate`，备份 `backup/nowen-server-20261223-before-shelflocate.exe`）；未提交 Git / 未同步 NAS/GitHub。Android 客户端 `library_page.dart` 的 `_onResume` 已会回到原滚动偏移，无需改动。

## 47. 书架页「目录分类」预览默认折叠（2026-12-23）

- **需求**：书架顶部「目录分类」大封面预览区默认太高，希望调小或默认折叠。
- **实现**：`frontend/src/app/books/page.tsx` 新增 `directoryPreviewOpen` 状态（默认 `false`，折叠），展开/收起选择写入 `localStorage` 的 `booksDirectoryPreviewOpen`（`"1"` 展开）；标题行右侧新增「展开/收起」按钮（`aria-expanded`、`aria-controls="books-directory-preview"`，`ChevronDown/ChevronUp` 图标）；折叠时只隐藏封面网格，目录面包屑、返回上级/全部作品、分类数量、「查看全部 N 个分类」弹窗入口保持可见，并显示「已折叠，点「展开」查看封面」提示。原有弹窗 `DirectoryCategoryDialog` 与目录筛选逻辑不变。
- **验证**：`npx tsc --noEmit`、`npm run build:all` 通过；构建块 `page-WfYUCZFZ.js`（含 `booksDirectoryPreviewOpen`）；本机 5080 重启后 `/api/health` 200、新构建块 `/assets/page-WfYUCZFZ.js` 200（备份 `backup/nowen-server-20261223-before-dirfold.exe`）。未提交 Git / 未同步 NAS/GitHub。

## 48. App v1.0.22 源码同步与本项目同步记录（2026-12-23）

- **Web/NAS 同步**：`a449d2a feat(web): 书架打开漫画返回定位、目录分类预览默认折叠`（第 46~47 节）已推送 `private/nowen-reader-plus`；NAS 交叉编译静态二进制 `41,676,960` 字节（SHA-256 `e0e98c75…cdca`），旧文件备份为 `backup/nowen-reader-20261223-shelfold`，替换后重启容器，启动日志 `Version: nas, Commit: a449d2a`，6681 端口正常。
- **App 同步**：从 `D:/nowen/nowen-reader-app` 同步 18 个修改文件 + 新增 `app/lib/core/orientation.dart` 至主仓库 `app/`，版本 `v1.0.22`（pubspec `1.0.0+23`）。主要变化：服务器连接页地址与端口拆分为两个输入框（默认端口 6681）、屏幕方向设置 `orientation.dart`、平板横屏底栏/设置页限宽居中、多项页面适配与阅读体验优化；测试新增「地址与端口拆合」。
- **验证**：`flutter test --no-pub` 29 项全部通过；APK `NowenReader-PRO-v1.0.22.apk`（25,062,938 字节）已在本机构建。
- **GitHub Release**：`app-1.0.22`（`https://github.com/asdjnvb/nowen-reader-plus/releases/tag/app-1.0.22`），附件 `NowenReader-PRO-v1.0.22.apk`（25,062,938 字节，SHA-256 `f051d0dc694f93571852f386e41c4b081f72e196ef0bf64a9588f3a074f76734`）与 `SHA256SUMS.txt`；latest 指向该版本，APK 下载返回 206。

## 49. App 更名为 NowenReader Plus 并出包 v1.0.23（2026-12-23）

- **需求**：下一版本 App 后缀由 PRO 改为 Plus（`NowenReader Plus` / `NowenReader-Plus`），内部相关内容一并更改；用户确认连包名一起全改。
- **改名范围**（`D:/nowen/nowen-reader-app` 并同步主仓库 `app/`）：
  - 显示名：`NowenReader PRO` → `NowenReader Plus`（AndroidManifest `android:label`、`lib/app.dart` 窗口标题、`lib/widgets/ui.dart`、关于页与设置页文案）。
  - 产物与标识：`NowenReader-PRO-` → `NowenReader-Plus-`（`build.sh`、README）、User-Agent `NowenReader-Plus`、备份标签 `nowen-reader-plus-backup`。
  - 包名：`pubspec.yaml` `nowen_reader_plus`、全部 Dart import、`com.nowen.reader.plus`（`build.gradle.kts` namespace/applicationId、Kotlin 目录 `com/nowen/reader/plus/MainActivity.kt`、桌面快捷方式 `shortcuts.xml`）；Windows 工程 `nowen_reader_plus`。
  - **注意**：包名变更使 Plus 与 PRO 成为两个独立 Android 应用，无法覆盖安装，需卸载旧 PRO 版。
- **验证**：`flutter pub get --offline`、`flutter test --no-pub` 29 项全过；`./build.sh`（PUB_OFFLINE=1）出包 `NowenReader-Plus-v1.0.23.apk`（25,062,942 字节，SHA-256 `6acb5c9e…476`）；无线 adb 安装到小米手机成功（`com.nowen.reader.plus`，versionCode 23）。
- **GitHub Release**：`app-1.0.23`（`https://github.com/asdjnvb/nowen-reader-plus/releases/tag/app-1.0.23`），附件 `NowenReader-Plus-v1.0.23.apk` + `SHA256SUMS.txt`，latest 指向该版本，下载 206。

## 50. 入库阶段自动剥离社团/作者署名标题（2026-12-24）

- **需求**：入库阶段就按社团格式自动剥掉方括号署名（如 `[50on! (愛上陸)]夢見ル乙女.cbz` → `夢見ル乙女`），同时有元数据的继续使用元数据标题。
- **实现**（`internal/store/group_detect.go`、`internal/store/comic_store.go`）：
  - 新增 `isCreatorTag`：识别社团/作者署名/语言版本类方括号标签（`[50on! (愛上陸)]`、`[夕鍋進行中 (田辺京)]`、`[八尋ぽち]`、`[中文]`、`[無修正]` 等），排除卷号/格式/状态标签与纯编号；未并入 `isScanGroupTag`，不影响分组与版本键逻辑。
  - `stripScanGroupPrefix` 方括号前缀改为可连续剥除多个标签，且条件放宽为 `isScanGroupTag || isCreatorTag`；修复形式 2 返回 `orig` 覆盖形式 1 结果的缺陷。
  - 新增 `stripTrailingCreatorTag`：`FilenameToSmartTitle` 同时剥除文件名末尾的社团/组别标签。
  - 新增 `isAttributionOnly`：`FilenameToSmartTitle` 父目录循环跳过纯社团目录，避免社团名被当作作品名前缀拼回标题。
  - 元数据优先级不变：`enrichNewImportsWithEmbeddedMetadata`（默认开启 `localMetadataEnabled`）用 ComicInfo.xml / epub OPF 标题覆盖文件名派生标题（此节最初只清洗文件名派生路径，第 51 节已扩展为元数据标题同样运行命名规则）。
- **验证**：`go test ./internal/store/... ./internal/service/...` 全过，新增 8 条社团格式用例；用 NAS「本子」库 581 本无元数据漫画只读试算，458 本标题被正确清洗，0 本变空、0 本仍以 `[` 开头。
- **部署**：本机 5080（备份 `backup/nowen-server-20261224-before-creatorstrip.exe`，health 200）；NAS 6681 交叉编译静态二进制 `41,681,056` 字节（SHA-256 `277801c29db7d9e623b8ae9cdedd19dc1585dfaa8219381c83cd446d7fa7eda6`），旧文件备份为 `backup/nowen-reader-20261224-creatorstrip`，替换后重启容器，日志 `Version: nas, Commit: dev-20261224-creatorstrip`，`RUNNING`、6681 端口正常。未提交 Git / 未推 GitHub；历史数据未改动。

## 51. 元数据标题同样运行命名规则（2026-12-24）

- **需求**：有元数据的漫画不再跳过命名规则，而是以元数据标题作为输入运行同一套规则（不再用文件名派生覆盖元数据标题，也不整串豁免）。
- **实现**：
  - `internal/store/group_detect.go`：新增导出 `StripAttributionBrackets`，统一供文件名派生标题与元数据标题调用；新增 `languageEditionTags` 与 `isTrailingAttributionTag`，尾部标签比开头保守（组别/语言/版本词或长度≥4、含括号/拉丁/数字的社团署名才剥），避免误删作品名内短强调词（如 `沙織お嬢様の【秘薬】`）。
  - `internal/service/scanner.go`：`enrichNewImportsWithEmbeddedMetadata` 用元数据标题覆盖前先经 `store.StripAttributionBrackets`，剥后为空则保留原串。
  - `internal/service/title_naming.go`：新增 `CleanTitleTextByNamingRule`（纯文本清洗，不去目录/扩展名，避免元数据标题里的 `Vol.2.5` 被截掉）；`CleanTitleByNamingRule` 复用内部 helper，行为不变。
  - `internal/store/library_naming_rule.go`：`NamingComicInfo` 增加 `MetadataSource`，SQL 补读 `metadataSource`。
  - `internal/service/scan_rules_naming.go`：`runNamingRuleAction` 对有元数据的漫画以 `info.Title` 为规则输入，无元数据仍从 `info.Filename` 派生。
- **验证**：`go test ./internal/store/... ./internal/service/...` 全过（新增 `TestStripAttributionBrackets`、`TestEnrichNewImportsWithEmbeddedMetadata_AppliesNamingRule`、`TestRunNamingRuleAction_UsesMetadataTitle`）；NAS「本子」库 1508 条元数据标题只读试算 459 条会变化、0 条变空，`【秘薬】` 等保留。
- **部署**：本机 5080（备份 `backup/nowen-server-20261224-before-metarule.exe`，health 200）；NAS 6681 交叉编译 `41,685,152` 字节（SHA-256 `26cbba6f9f356bb0cb4def01e4b7c2f32cd483502d74dafa94009c14c9a75f5c`），旧文件备份 `backup/nowen-reader-20261224-metarule`，重启后日志 `Version: nas, Commit: dev-20261224-metarule`，`RUNNING`、6681 正常。未提交 Git / 未推 GitHub；历史数据未改动。

## 52. 元数据抓取页隐藏「跳过元数据刮削」书库（2026-12-24）

- **需求**：书库开启「跳过元数据刮削」后，管理工具 →「元数据抓取」（`/scraper`）中不再显示该书库的内容。
- **实现**：
  - `internal/store/comic_query.go`：`ComicListOptions` 新增 `ExcludeScrapeSkippedLibraries`，`comicListFilter` 用 `NOT EXISTS (... Library.skipScrape = 1)` 在 SQL 层排除，分页/统计准确；`internal/handler/metadata_library_handler.go` 的 `GET /api/metadata/library` 启用该选项。
  - `internal/store/stats_store.go`：`GetMetadataFolderTree` 的 SQL 同样排除跳过书库（仅用于 `/api/metadata/folder-tree`）。
  - `internal/handler/group_crud_handler.go`：`GET /api/groups` 与 `GET /api/groups/:id` 支持可选 `excludeSkipScrape=true`，通过 `scrapeEligibleLibraryIDs` 将可见书库限定为非跳过书库；不影响默认接口与其他页面。
  - 前端 `frontend/src/lib/stores/collection-actions.ts`、`group-scraper-actions.ts`：`loadCollectionGroups`、`loadCollectionDetail`、`loadScraperGroups` 请求加 `excludeSkipScrape=true`。
  - `/api/metadata/stats` 此前已排除统计口径，顶部「已排除 N 项」提示保留。
- **验证**：新增 `TestMetadataScrapePageHidesSkipScrapeLibraries` 集成测试，覆盖列表、文件夹树、合集/系列列表与详情；`go test ./internal/store/... ./internal/handler/... ./internal/service/...` 全过；`npx tsc --noEmit`、`npm run build:all` 通过（前端块 `page-D4ZYeMs3.js`）。
- **部署**：本机 5080（备份 `backup/nowen-server-20261224-before-skipvis.exe`，health 200）；NAS 6681 交叉编译 `41,685,152` 字节（SHA-256 `ea9af64884073550b251c59aa9b78e051632a2475aeee4ee90e20bdcea30c322`），旧文件备份 `backup/nowen-reader-20261224-skipvis`，重启日志 `Version: nas, Commit: dev-20261224-skipvis`。按 NAS 数据库副本统计，6288 本中 2175 本（7 个 skipScrape 书库）将从元数据抓取页隐藏，剩余 4113 本。未提交 Git / 未推 GitHub；历史数据未改动。

## 53. 系列/管理工具刮削数据源统一遵循「元数据与翻译」逐源启停（2026-12-24）

- **问题**：后端 `gatedMetadataProvider.Enabled()` 与 `doSearch` 已按 `metadataDisabledSources` 过滤，但前端多处写死数据源列表并默认全选，导致关闭的源仍显示且默认勾选、看起来未生效（本机当前 5 个漫画源 + Google Books 已关闭，仅 bika/jm 与小说源启用）。
- **实现**：
  - 新增 `frontend/src/hooks/useMetadataProviders.ts`：统一从 `GET /api/metadata/providers` 读取数据源（`enabled` 已叠加站点逐源启停、成人源总开关与凭据状态），随 `useSiteSettings` 变化自动刷新；提供 `metadataSourceIcon`。
  - `GroupMetadataSearch.tsx`（系列/合集详情刮削）、`MetadataSearch.tsx`（管理工具单本精准刮削）、`scraper/page.tsx`（系列批量刮削弹窗）、`scraper-batch-actions.ts`、`scraper-core.ts`：数据源**全部显示**，站点已关闭的源默认不勾选、灰显不可选并带 tooltip 说明；默认勾选=当前已启用源，站点设置保存后自动同步清理旧勾选。
  - `scraper/page.tsx` 批量刮削数据源 tooltip 补充「已在元数据与翻译中关闭」说明。
- **验证**：`npx tsc --noEmit`、`npm run build:all` 通过（新块 `GroupMetadataSearch-DXivrSq0.js` 等）；本机 `/api/metadata/providers` 返回已关闭源 `enabled:false`。
- **部署**：本机 5080（备份 `backup/nowen-server-20261224-before-srcgate.exe`，health 200）；NAS 6681 交叉编译 `41,689,248` 字节（SHA-256 `f1772c8263acb8a56c1b3c850864728e54512b04c915848e06fd24a5ecd1b870`），旧文件备份 `backup/nowen-reader-20261224-srcgate`，重启日志 `Version: nas, Commit: dev-20261224-srcgate`，6681 正常。未提交 Git / 未推 GitHub。
