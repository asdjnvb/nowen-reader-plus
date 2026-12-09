# NOTICE — 来源、署名与许可

本文件说明本仓库的来源、版权归属、许可方式与第三方组件授权。

## 1. 上游项目

| 项目 | 信息 |
|:---|:---|
| 名称 | Nowen Reader（弄文阅读） |
| 仓库 | https://github.com/cropflre/nowen-reader |
| 作者 | cropflre 及上游贡献者 |
| 许可 | GNU General Public License v3.0 |
| 本分支基线 | `origin/main`，v1.2.6 |

**版权归原作者及上游贡献者所有。** 本仓库不主张对上游代码的任何版权。

## 2. 本分支

| 项目 | 信息 |
|:---|:---|
| 仓库 | https://github.com/asdjnvb/nowen-reader-plus |
| 分支 | `nowen-reader-plus` |
| 维护者 | asdjnvb（独立维护） |
| 性质 | 非官方派生分支（unofficial derivative / independent fork） |
| 许可 | GNU General Public License v3.0 |

**This is an independent fork of cropflre/nowen-reader. Not affiliated with or endorsed by the original author.**

本分支不是上游官方项目，不代表原作者立场，未获得原作者背书。上游的 Star、下载量、社区渠道（Issue / Discussion / QQ 群 / 公众号）均属上游项目，与本分支无关。

## 3. 修改说明

本分支自基线版本起对源码做了大量修改，涉及后端、前端、数据库迁移与部署配置。逐项记录见：

- [`docs/LOCAL_CHANGES.md`](./docs/LOCAL_CHANGES.md) — 按模块的完整改动清单（含新增文件、接口、迁移）
- `git log` — 提交历史，作者为 `Bananice <146092659+asdjnvb@users.noreply.github.com>`

主要改动方向（详见 README）：在线书源 Legado 3.0 引擎、在线书转本地书库导入、元数据刮削增强、出站代理、阅读页画质压缩、Calibre 布局与系列识别、大库性能优化、移除 AI 功能。

## 4. 许可与分发义务

本分支整体沿用上游的 **GPL-3.0** 许可，许可证全文见 [`LICENSE`](./LICENSE)。

依据 GPL-3.0，任何对外分发本软件（含修改版、二进制、Docker 镜像）的行为必须：

1. 以 GPL-3.0 授权分发，并附完整许可证全文；
2. 保留原作者的版权声明与许可声明（即本文件与 `LICENSE`）；
3. 提供对应的完整源代码，或给出获取源代码的书面承诺；
4. 若修改过源码，需标明修改事实与修改日期（本文件第 3 节即为此用途）。

## 5. 名称与商标

「Nowen Reader」「弄文阅读」为上游项目名称。本分支仅在**描述性**语境下使用，用于说明技术来源（"基于 NowenReader"），不构成对上游名称、标识的任何权利主张，也不表示与上游存在品牌关联或合作。

程序界面内保留原产品名，仅为兼容既有数据库、配置文件与客户端，不作独立品牌使用。

## 6. 第三方组件

| 组件 | 许可 | 用途 |
|:---|:---|:---|
| Noto Sans SC（子集 `NotoSansSC-Cover.ttf`） | SIL Open Font License 1.1 | 无封面时生成文本封面；许可证全文见 [`internal/archive/assets/fonts/LICENSE.txt`](./internal/archive/assets/fonts/LICENSE.txt) |
| goja | MIT | 书源规则中的 JS 执行沙箱 |
| Gin / modernc.org/sqlite / goquery 等 | 各自原始许可 | 见 `go.mod` 与依赖仓库 |

其余依赖的许可信息见 `go.mod`、`frontend/package.json` 及各依赖仓库。

## 7. 内容免责

本项目仅提供自托管软件工具，**不提供、不托管、不分发任何书籍、漫画或图文内容**，也不内置任何内容源。

使用者自行配置的书源、自行导入的文件，其合法性与合规性由使用者自行负责。请遵守所在地法律法规。

---

最后更新：2026-12-09
