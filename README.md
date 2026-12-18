<h1 align="center">Plus 增强分支（基于 NowenReader）</h1>

<p align="center">
  <strong>独立维护的派生分支 · 与上游作者无隶属关系</strong><br>
  Go 单二进制 · 自托管漫画与小说管理阅读平台
</p>

---

> ### ⚠️ 关于本仓库
>
> **This is an independent fork of [cropflre/nowen-reader](https://github.com/cropflre/nowen-reader). Not affiliated with or endorsed by the original author.**
>
> 本仓库是 [cropflre/nowen-reader](https://github.com/cropflre/nowen-reader)（原作者：cropflre）的**独立派生分支**，在原项目基础上做了大量本地化改造。
>
> - 本仓库**不是**上游官方项目，**不代表**原作者立场，也**未获得**原作者的背书或授权推广。
> - 上游项目的 Issue、Discussion、QQ 群、公众号等社区渠道**与本分支无关**，请勿到上游渠道反馈本分支的问题。
> - 上游的所有荣誉、Star、下载量均属原项目，与本分支无关。
> - 本项目遵循上游的 **GPL-3.0** 协议，同样以 GPL-3.0 开源。原作者版权声明与许可证全文见 [LICENSE](./LICENSE)。
> - 界面内仍沿用原产品名「Nowen Reader / 弄文阅读」，仅为兼容既有数据与客户端，**不表示**与上游存在品牌关联。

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

<p align="center">
  <a href="#-这个分支是什么">分支说明</a> •
  <a href="#-主要改动">主要改动</a> •
  <a href="#-快速开始">快速开始</a> •
  <a href="./docs/LOCAL_CHANGES.md">完整改动总览</a> •
  <a href="./docs/API.md">API</a>
</p>

---

## 🧭 这个分支是什么

上游 NowenReader 是一个面向 NAS / 个人服务器的自托管漫画、小说管理阅读平台，基础能力相当完整。本分支**不重写**这个平台，只针对「中文书源生态 + 本地书库管理」这两块做补齐，并裁掉自己用不上的部分。

一句话概括差异：

| 方向 | 上游 | 本分支 |
|:---|:---|:---|
| 在线书源 | 基础 OPDS / 通用 HTML 适配 | **完整 Legado 3.0 规则引擎**（含 JS 规则、发现页、换源、正文缓存） |
| 在线 → 本地 | 无 | **在线书抓取合并成 TXT / EPUB，直接写入本地书库** |
| 元数据刮削 | 5 个数据源 | 多源聚合 + 匹配度评分 + 批量 / 单本 / 写回原文件 |
| 画质压缩 | 无 | **服务端多档压缩 + 目标体积，网页与 App 共用** |
| 书库组织 | 前端分组 | **Calibre 目录布局 + 系列自动识别（按目录层级）** |
| AI 功能 | 18 项 AI 能力 | **已整体移除**（精简体积与依赖） |
| 界面 | 全功能 | 设置页重构为 site / metadata / reader 三面板 |

基线版本：上游 `v1.2.6`（`origin/main`）。详细到文件与行号的记录见 [docs/LOCAL_CHANGES.md](./docs/LOCAL_CHANGES.md)。

## ✨ 主要改动

### 1. 在线书源：完整 Legado 3.0 规则引擎

本分支最大的一块改造，把「能导入书源」升级成「真正能跑 Legado 规则」。

- **规则解析**：支持 Legado 3.0 JSON 书源，含 `@js:` 规则、Xsoup 选择器、模板函数、目录 / 正文分页、排除索引
- **JS 执行**：内置 goja 沙箱，提供 `java` / `source` / `book` / `cookie` 桥接，书源里的脚本规则可直接跑
- **请求层**：统一出站（自定义请求头、POST 搜索、字符串时间戳），自动处理 GBK 等编码与 BOM
- **搜索**：多书源聚合搜索，SSE 流式返回，按相关度 + 命中源数排序并去重
- **发现页**：`/discover` 按书源分类浏览，支持翻页与筛选
- **阅读器**：`/online/[id]` 在线阅读，章节正文持久缓存 + 后台预取 + 全本缓存
- **换源**：从任意一本书切到其他书源的同一本书，复用聚合缓存
- **运维**：书源分组折叠、手工增删分组、书源健康度检测、按分组清理缓存、单行删除

### 2. 在线书 → 本地书库导入

把在线书源里的书抓下来，合并成 TXT 或 EPUB，直接落进本地书库并完成入库扫描，之后与本地书同等对待（可刮削、可导出、可同步进度）。

- 支持选择**目标书库**（自动排除漫画书库）
- EPUB 输出补全元数据：标题、作者、原作、简介、语言、年份、标签、封面，含 `nav.xhtml` 与封面页
- 后台任务队列（迁移 62 的任务表），可查看进度、可取消
- 在线版本保留在书源侧，不删原缓存

### 3. 元数据刮削增强

- 多数据源聚合，返回**匹配度评分**，只有高置信度结果自动写库，其余进「待确认」
- 批量刮削支持三种入口：选中项、整个文件夹、全库
- 单本刮削后可逐字段确认，选择是否**写回原文件**（ComicInfo.xml / epub OPF）
- 数据源可在设置里逐个开关，关闭的源不参与请求

### 4. 统一出站代理

刮削、书源抓取、翻译走统一代理层，按作用域隔离缓存；支持临时单次走代理、代理连通性测试，密码回显做脱敏处理。

### 5. 阅读页画质压缩

- 服务端对单页图片做压缩：支持画质档位、最大宽度、**目标体积**（先降质再缩宽，压不小就回退原图）
- 站点设置定默认值，用户阅读器可独立覆盖（三项配置云同步）
- 画质档位由服务端统一处理，App 与网页端共用站点设置，不再维护客户端独立开关

### 6. Calibre 布局与本地书库

- 直接识别 `作者/作品/文件` 的 Calibre 目录结构，读 `metadata.opf`
- **`metadata.opf` 缺失时回退到漫画 / 电子书内部元数据**（ComicInfo.xml、epub OPF），opf 存在但字段为空时逐字段补齐
- 书库支持按作者 / 原作 / 出版社筛选

### 7. 系列识别与系列进度

- 按**目录层级**自动切分系列，书库可设置识别深度（1~8 层）
- 分季 / 分篇 / 特辑命名自动识别并排序，话名自然排序
- 系列级阅读进度 `progressRatio` = 各卷阅读比例均值，供书架系列卡进度条使用

### 8. 大库性能

- 标签筛选显示数量并按数量排序
- 为 facets 聚合加覆盖索引（迁移 61），大书库切换明显变快
- 设置页书源列表编辑 / 移动分组改为局部状态更新，不再重拉整份书源 JSON

### 9. 其他

- **繁简转换**：入库时按配置把标签、分类归一化为简体或繁体（不影响标题原文）
- **无封面文本封面**：没有真实封面时自动生成「书名 + 作者 + 格式角标」封面，内嵌 Noto Sans SC 子集，运行时不依赖系统字体
- **单本导出**：CBZ / EPUB / TXT / 原文件四种格式，按权限校验
- **媒体库排序**：可拖拽调整书库显示顺序
- **移除 AI**：删掉 18 项 AI 能力及其依赖，界面与配置同步精简
- **设置页重构**：拆成站点 / 元数据 / 阅读器三个面板，各自独立保存
- **转移书库**：单本 / 批量 / 系列整部转移，支持跨盘回退、冲突策略（失败 / 跳过 / 改名），切换身份时同步迁移进度、书签、标签、分享与系列封面
- **目录分类**：弹窗内搜索、排序、卡片 / 列表视图、每行封面数量可调、下滑无限加载；书架页原地筛选，支持 `?lib=&dir=` 直达
- **系列分享**：系列级公开分享链接，按卷查看，分享阅读画质独立配置
- **系列刮削**：系列详情页可选用哔咔 / 禁漫（需在站点设置开启成人向源）等数据源，结果可同步到所有卷
- **文件名兼容**：归档自然排序兼容超过 20 位的数字文件名，避免阅读页加载失败

## 🚀 快速开始

```bash
# 1. 下载本分支的生产配置
curl -O https://raw.githubusercontent.com/asdjnvb/nowen-reader-plus/nowen-reader-plus/docker-compose.pro.yml

# 2. 一键启动（必须 --build，本分支没有预构建镜像）
docker compose -f docker-compose.pro.yml up -d --build

# 3. 浏览器访问
# http://localhost:6680（端口在 compose 里改左边的 6680 即可）
```

首次访问会引导注册管理员账号。把漫画放进 `./comics/`、小说放进 `./novels/` 即可自动扫描入库。

从源码构建（需要 Go 1.23+ 与 Node 20+）：

```bash
cd frontend && npm install && npm run build:all && cd ..
go build -o nowen-server ./cmd/server
PORT=6680 ./nowen-server
```

> 部署到子路径时设置 `BASE_PATH=/reader`，并让反向代理保留该前缀。

## 📱 安卓客户端

除了 Web 界面，本仓库还带一个配套的 **Android 原生客户端**，源码在 [`app/`](./app/)（Flutter / Dart，约 2.9 万行）。

| 能力 | 说明 |
|:---|:---|
| 书架与检索 | 网格/列表双视图、无限滚动、分类/标签/原作筛选、继续阅读、系列聚合卡 |
| 在线书源 | 聚合搜索、发现页、换源，与网页端共用 `/api/sources` |
| 漫画阅读器 | 阅读模式切换、画质档位（省流/均衡/原图）、预加载、进度同步 |
| 小说阅读器 | 自研分页引擎（不丢字/不重叠）、12 套主题、字号行距调节、自动翻页 |
| 离线下载 | 整本排队、暂停/继续/重试、断点续传、仅 Wi-Fi、缓存上限；解包到本地后断网可读 |
| 元数据编辑 | 单本逐字段修改（标题/作者/原作/简介/语言/分类/标签），可写回 cbz 的 `ComicInfo.xml` 或 epub 的 OPF |
| 服务端对接 | 多服务器地址与自动回退、Cookie 会话、反代子路径支持 |

构建方式见 [`app/README.md`](./app/README.md)。客户端由本分支维护者独立编写，仅调用服务端公开接口；**上游没有官方客户端**，请勿向上游反馈本客户端的问题。

```bash
cd app
export PUB_CACHE="C:/pub-cache"   # 必须是纯英文路径，否则 jni/CMake 会失败
./build.sh                        # 真机包（android-arm64）
```

> 预编译 APK 在 [Releases](https://github.com/asdjnvb/nowen-reader-plus/releases) 发布（`app-*` 标签）。真机用不带后缀的包，模拟器用 `-x64` 包，二者不可混装；也可以按上面的命令自行构建。

## 📚 文档

| 文档 | 内容 |
|:---|:---|
| [docs/LOCAL_CHANGES.md](./docs/LOCAL_CHANGES.md) | **本分支相对上游的完整改动记录**（按模块、含文件清单与提交列表） |
| [docs/API.md](./docs/API.md) | RESTful API 参考（含本分支新增接口） |
| [docs/INSTALL.md](./docs/INSTALL.md) | 安装指南（上游文档，部署方式基本通用） |
| [docs/CONFIGURATION.md](./docs/CONFIGURATION.md) | 环境变量与站点设置 |
| [docs/ONLINE_SOURCES.md](./docs/ONLINE_SOURCES.md) | 在线书源说明 |
| [docs/METADATA_SOURCES.md](./docs/METADATA_SOURCES.md) | 元数据来源 |
| [docs/FAQ.md](./docs/FAQ.md) | 常见问题 |
| [app/README.md](./app/README.md) | **安卓客户端**：功能、目录结构、构建与联调约定 |

## 🏗️ 架构

```
┌─────────────────────────────────────────────────────────┐
│            Nowen Reader Architecture (upstream)         │
├──────────────────────┬──────────────────────────────────┤
│   Frontend (SPA)     │   Backend (Go)                   │
│  React 19 + Vite 6   │   Gin + SQLite (WAL + FTS5)      │
│  Tailwind CSS v4     │   Handler / Service / Store      │
│  React Router v7     │   Archive (ZIP/RAR/7Z/PDF)       │
│  PDF.js              │   Source (Legado 3.0 engine) ★   │
│  go:embed ──────────►│   NetProxy / TextConv ★          │
└──────────────────────┴──────────────────────────────────┘
★ = 本分支新增
```

**技术栈**：Go 1.23 · Gin · SQLite（modernc，WAL + FTS5） · React 19 · Vite 6 · TypeScript 5 · Tailwind v4 · goja · Docker 多阶段构建

## 📸 界面

以下截图取自**上游基线版本**，用于说明平台整体形态；本分支的界面有差异（设置页已重构、AI 入口已移除、新增书源与发现页）。

<details>
<summary>展开截图</summary>

<p align="center">
  <img src="./docs/screenshots/01-home-reading-overview.jpg" alt="首页" width="100%" />
</p>

<table>
  <tr>
    <td align="center" width="50%"><b>书库总览</b></td>
    <td align="center" width="50%"><b>作品详情</b></td>
  </tr>
  <tr>
    <td valign="top"><img src="./docs/screenshots/02-library-grid.jpg" alt="书库总览" width="100%" /></td>
    <td valign="top"><img src="./docs/screenshots/03-book-detail.jpg" alt="作品详情" width="100%" /></td>
  </tr>
  <tr>
    <td align="center"><b>漫画阅读</b></td>
    <td align="center"><b>小说阅读</b></td>
  </tr>
  <tr>
    <td valign="top"><img src="./docs/screenshots/04-comic-reader.jpg" alt="漫画阅读器" width="100%" /></td>
    <td valign="top"><img src="./docs/screenshots/05-novel-reader.jpg" alt="小说阅读器" width="100%" /></td>
  </tr>
</table>

</details>

## 🤝 反馈

- 本分支的 Bug 与建议：请提到本仓库的 [Issues](https://github.com/asdjnvb/nowen-reader-plus/issues)
- **上游相关的问题请去 [上游仓库](https://github.com/cropflre/nowen-reader/issues)**，不要混在一起
- 本分支不设 QQ 群 / 公众号，上游的社区渠道与本分支无关

## 📄 协议与署名

- **License**：[GNU General Public License v3.0](./LICENSE)（GPL-3.0）
- **上游项目**：[cropflre/nowen-reader](https://github.com/cropflre/nowen-reader)，版权归原作者 cropflre 及贡献者所有
- 本分支的所有修改同样以 GPL-3.0 发布；对外分发时必须保留许可证全文与原作者版权声明
- 完整的署名与来源说明见 [NOTICE.md](./NOTICE.md)

> 本项目只提供自托管工具，**不提供、不托管、不分发任何书籍或漫画内容**。使用者需自行确保所访问内容与所在地区法律合规。

---

<p align="center">
  <sub>基于 <a href="https://github.com/cropflre/nowen-reader">cropflre/nowen-reader</a> 的独立派生分支 · 与上游作者无隶属关系</sub>
</p>
