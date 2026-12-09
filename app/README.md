# 安卓客户端（Flutter）

配合本仓库服务端使用的 Android 原生客户端。目录即 `app/`，与服务端代码同仓，独立编译。

> **与上游的关系**：上游项目 `cropflre/nowen-reader` 没有官方客户端。本客户端由本分支维护者独立编写，仅调用服务端公开的 HTTP 接口，不属于上游，也不代表原作者。
> 服务端侧说明见[仓库根 README](../README.md)。

---

## 概览

| 项 | 值 |
|:---|:---|
| 平台 | Android（release 仅 arm64，约 19–21 MB） |
| 语言 / 框架 | Dart 3 / Flutter（Riverpod · go_router · Dio + CookieJar） |
| 代码规模 | `lib/` 53 个 dart 文件，约 2.9 万行 |
| 最低 SDK | 见 `android/app/build.gradle.kts` |
| 许可 | GPL-3.0（与本仓库服务端一致） |

## 功能

| 模块 | 说明 |
|:---|:---|
| **启动链路** | 未配置 → 连接服务器 → 首次初始化 → 登录；会话状态机（booting / needsServer / needsSetup / needsLogin / ready），断线自动回退到备用地址 |
| **书架** | 网格 + 列表两种视图、无限滚动、分类/标签/原作筛选、多种排序、继续阅读、系列聚合卡与阅读进度 |
| **搜索** | 本地书库搜索 + 在线书源聚合搜索（按相关度去重，边搜边出） |
| **发现** | 在线书源发现页（分类/榜单），点开即读或导入本地 |
| **详情** | 渐变头图、标签、分类、简介、操作卡、章节或页面入口、换源、一键离线下载 |
| **离线下载** | 整本排队下载（并发上限）、暂停 / 继续 / 重试 / 删除、断点续传（`Range: bytes=N-`，服务端不支持则回退重下）、实时进度与速度、仅 Wi-Fi 开关、缓存上限；下载完成后把 cbz/zip/epub 解包到应用私有目录，阅读器经 `nowenoffline://` 直接读本地，**断网可读** |
| **漫画阅读器** | 左右/上下/双页等阅读模式、画质档位（省流 / 均衡 / 原图）、预加载、进度同步、后台常亮；已缓存的书优先读本地文件 |
| **小说阅读器** | 自研分页引擎（`TextPainter` 逐段排版 + `computeLineMetrics` 填页）、12 套主题、字号/行距/边距/字体调节、自动翻页、章节缓存 |
| **系列 / 合集** | 系列列表与详情、合集浏览，进度按各卷阅读比例汇总；系列可整批加入下载队列 |
| **书源管理** | 启停、分组、校验、编辑（与服务端 `/api/sources` 对接） |
| **元数据** | 刮削入口与逐字段确认；**单本元数据编辑页**（标题/作者/原作/简介/语言/分类/标签），可把改动写回原文件（cbz 的 `ComicInfo.xml` / epub 的 OPF） |
| **书库管理 / 上传** | 新建与管理书库、上传文件 |
| **统计** | 阅读时长与阅读量概览 |
| **设置** | 服务器地址（主 + 备用，支持反代子路径）、外观与主题、阅读偏好 |

## 目录结构

```
lib/
  core/
    theme.dart            应用级颜色 token + 品牌渐变
    app_config.dart       服务器地址规整与持久化（支持反代子路径、多地址）
    api.dart              Dio + CookieJar 请求层，错误统一映射为 ApiException
    models.dart           后端 DTO 的宽松解析（字段缺失不抛异常）
    session.dart          会话状态机
    session_scope.dart    InheritedNotifier，页面内取 api / handleUnauthorized
    download_service.dart 离线下载队列（并发、断点续传、进度/速度、Wi-Fi 与容量策略）
    offline_library.dart  本地书仓库：解包到私有目录 + manifest.json 与 nowenoffline:// 协议
  features/
    boot | connect | login | first_run | resume      启动与连接链路
    shell | library | series | collections | detail   主框架与浏览
    reader_comic | reader_novel                       两个阅读器
    downloads | metadata | sources | upload | stats | settings   下载管理与设置
  widgets/                封面、进度环、通用 UI
```

**离线下载的两层存储**：任务状态在 sqflite（可断点续传、可重试），已完成的书解包进应用私有目录并写 `manifest.json`；两者分开，解包失败不影响重试。

## 构建

依赖：Flutter（Dart ≥ 3.13）、JDK 17、Android SDK。

```bash
# 关键：PUB_CACHE 必须指到纯英文目录，
# 否则 jni 里的 CMake 会因用户名含中文而失败（ninja: chdir ... No such file）
export JAVA_HOME="C:/android-dev/jdk-17"      # 换成你的 JDK 17
export PUB_CACHE="C:/pub-cache"               # 纯英文路径

flutter pub get
./build.sh              # 真机包（android-arm64）
./build.sh emulator     # 模拟器包（android-x64）
./build.sh all          # 通用包（真机 + 模拟器，体积约 2 倍）

adb install -r NowenReader-PRO-m1.apk
```

`build.sh` 支持用 `JAVA_HOME` / `PUB_CACHE` / `FLUTTER` 环境变量覆盖默认值。

> 只编了 x64 的包**不能装到真机**：`libflutter.so` 缺失，点开即闪退。产物文件名会带 ABI 后缀区分。

## 与后端的约定（踩过的坑）

- 鉴权只有 Cookie `nowen_session`，**没有 Bearer**；图片、章节等资源请求要手动带 `Cookie` 头。
- 列表 `page` 从 **1** 开始；`sortBy` 支持 `title / addedAt / updatedAt / lastReadAt / rating / custom / pageCount / fileSize`。
- 没有 `/api/history`。继续阅读 = `/api/comics?sortBy=lastReadAt&sortOrder=desc` 再本地筛 `hasProgress`。
- 取图必须带 `client=1` 且显式给 `cz=1&cth&cw&cq`，否则站点省流开关关闭时会**静默失效**；要原图用 `orig=1`。
- `lastReadPage` 是 **0 基**：漫画里是页号，小说里是**章节下标**；`positionRatio` 是章节内比例。
- 小说正文：`GET /api/comics/:id/chapter/:i` → `{content, title, mimeType}`；EPUB 返回的是 HTML 片段，客户端自行清洗分段。

## 测试

```bash
flutter test        # 含分页「不丢字 / 不重叠 / 页高不超限」断言
flutter analyze     # 目标 0 issue
```

集成测试位于 `integration_test/`，需连接真实服务端与设备：

```bash
flutter test integration_test/app_test.dart -d <device-id>
```

## 说明

- 客户端只使用服务端公开接口，不包含任何服务端密钥；服务器地址由用户在 App 内填写。
- 本仓库不分发 APK 二进制，请自行构建；构建产物（`*.apk`、截图、日志）已在 `.gitignore` 中排除。
