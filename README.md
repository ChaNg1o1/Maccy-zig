<p align="center">
  <img src="assets/repo-header.png" alt="MaccyZig 仓库头图">
</p>

<h1 align="center">MaccyZig</h1>

<p align="center">
  <a href="README.md">简体中文</a> · <a href="README.en.md">English</a>
</p>

<p align="center">
  <img alt="Platform" src="https://img.shields.io/badge/platform-macOS-000000?logo=apple&logoColor=white">
  <img alt="macOS" src="https://img.shields.io/badge/macOS-14%2B-blue">
  <img alt="Zig" src="https://img.shields.io/badge/Zig-0.16.0-f7a41d?logo=zig&logoColor=white">
  <img alt="UI" src="https://img.shields.io/badge/UI-AppKit%20%2B%20Cocoa-5c6bc0">
</p>

MaccyZig 帮你在 macOS 上找回和复用复制过的内容。

它常驻菜单栏，自动保存可搜索的剪贴板历史，让你快速找回之前复制过的文字、链接、图片和文件，不用反复切换 App 或翻笔记。

## 下载

预构建的 macOS 版本会发布到 GitHub [Releases](https://github.com/ChaNg1o1/Maccy-zig/releases) 页面。你也可以在仓库页面右侧的 Releases 区域直接下载。

下载 `MaccyZig-*-macOS.zip`，解压后把 `MaccyZig.app` 移动到 `/Applications`。

## 你可以用它做什么

- 从 macOS 菜单栏打开剪贴板历史。
- 搜索最近复制过的文字、链接、图片和文件。
- 正常粘贴，也可以粘贴为纯文本。
- 把重要内容加入收藏，清理历史时不会丢失。
- 在使用图片前先预览。
- 历史太乱时，一键清空未收藏内容。
- 在设置菜单里调整历史数量上限。
- 调整窗口大小，并在下次打开时保留尺寸。
- 在英文和简体中文界面之间切换。

## 面向开发者

MaccyZig 使用 Zig、Objective-C、AppKit、Cocoa 和 SQLite 构建。仓库也提供 CLI 命令，用于捕获、监听、统计、列出、基准测试和导入现有 Maccy 数据。

## 环境要求

- 运行 App 需要 macOS 14 或更新版本。
- 从源码构建需要 Zig `0.16.0` 或兼容的近期构建。
- 编译 macOS 桥接代码需要 Xcode Command Line Tools。
- 需要在 `.signing-identity`（或 `CODESIGN_IDENTITY`）中固定一个代码签名身份，详见「代码签名与辅助功能权限」。

安装常用依赖：

```sh
xcode-select --install
```

## 构建

构建开发版二进制：

```sh
zig build
```

从构建产物运行 App：

```sh
zig build run
```

构建优化版：

```sh
zig build -Doptimize=ReleaseFast
```

## 打包 App

生成 `dist/MaccyZig.app`：

```sh
./scripts/package-app.sh
```

打包脚本会：

- 以 `ReleaseFast` 构建 `maccy-zig`
- 在 `dist/MaccyZig.app` 创建 App bundle
- 复制 `resources/Info.plist`
- 生成 `AppIcon.icns`
- 从 `assets/menubar.svg` 渲染菜单栏模板图
- 使用固定的签名身份进行签名（先 `CODESIGN_IDENTITY`，其次 `.signing-identity`）

指定签名身份：

```sh
CODESIGN_IDENTITY="Apple Development: Your Name (TEAMID)" ./scripts/package-app.sh
```

### 代码签名与辅助功能权限

macOS 用 App 的 designated requirement 记录辅助功能授权。ad-hoc 签名没有证书，
它的 requirement 只是一串 `cdhash H"..."`，每次重新构建都会变：系统设置里
MaccyZig 依然是勾选状态，但 `AXIsProcessTrusted()` 返回 false，于是每次粘贴都
弹窗。用证书签名后，requirement 由 bundle id 和证书构成，跨重建、跨重装都保持
不变。

因此打包脚本不再自动猜测身份。只需固定一次：

```sh
security find-identity -v -p codesigning
echo "Apple Development: Your Name (TEAMID)" > .signing-identity   # 已 gitignore
```

临时测试仍可用 `CODESIGN_IDENTITY=-` 走 ad-hoc，脚本会明确警告。身份变更时，
`scripts/install-replace.sh` 会发现 requirement 不匹配并执行
`tccutil reset Accessibility`，你只需要重新授权一次。

## 本地安装

目前还没有已签名的公开下载包。如果想现在试用，需要先从源码构建并在本地安装打包后的 App。

用新打包的版本替换 `/Applications/MaccyZig.app`：

```sh
./scripts/install-replace.sh
```

该脚本会谨慎处理安装流程：

- 打包 App
- 在可用时导入现有 Maccy 剪贴板历史
- 备份已有的 `/Applications/MaccyZig.app`
- 备份原 Maccy SQLite 数据和偏好设置
- 在备份目录中写入 `restore.sh`
- 安装并打开新 App

备份路径：

```text
~/Backups/MaccyZig-YYYYMMDD-HHMMSS/
```

恢复旧版本：

```sh
~/Backups/MaccyZig-YYYYMMDD-HHMMSS/restore.sh
```

## 开发者 CLI

查看帮助：

```sh
./zig-out/bin/maccy-zig --help
```

捕获当前剪贴板一次：

```sh
zig build run -- once
```

持续监听剪贴板：

```sh
./zig-out/bin/maccy-zig watch --max-blob-mib 4
```

列出历史条目：

```sh
./zig-out/bin/maccy-zig list
```

查看存储统计：

```sh
./zig-out/bin/maccy-zig stats
```

使用自定义数据库路径：

```sh
./zig-out/bin/maccy-zig watch --db /tmp/maccy-zig.sqlite
```

常用选项：

```text
--db PATH            SQLite 路径
--interval-ms N      watch 轮询间隔，默认 500
--max-items N        未固定历史上限，默认 500
--max-blob-mib N     跳过超过 N MiB 的单个剪贴板 blob，默认 16
--max-age-days N     自动删除超过 N 天的未固定条目，默认 0 = 关闭
--no-images          仅存储 text/html/rtf/文件 URL
```

## 验证

运行单元测试：

```sh
zig build test
```

Smoke test 打包结果：

```sh
./scripts/smoke-package.sh
```

Smoke test 启动：

```sh
./scripts/smoke-bundle-launch.sh
```

验证产物会写入：

```text
dist/verification/
```

## Release 构建

推送类似 `v0.1.0` 的 tag，或在 Actions 页面手动运行 `Release` workflow，都会触发 GitHub Actions 创建发布版本。

CI 上没有签名证书，所以 release 包是显式以 ad-hoc 方式签名的（`CODESIGN_IDENTITY=-`）：首次打开需要按
release notes 里的步骤放行，并且每次升级后都要重新授予一次辅助功能权限——原因见上面的
「代码签名与辅助功能权限」。两个架构的最低系统版本都取自 `resources/Info.plist` 的
`LSMinimumSystemVersion`，`scripts/smoke-package.sh` 会校验二进制和它一致。

每个 release 会包含：

- `MaccyZig-<tag>-macOS.zip`
- `MaccyZig-<tag>-macOS.zip.sha256`
- 带小型 ASCII logo 和安装说明的 release notes

## 项目结构

```text
.
├── build.zig
├── assets/
│   ├── logo.png
│   ├── logo-mark.png
│   ├── logo-thumb.png
│   └── menubar.svg
├── resources/
│   └── Info.plist
├── scripts/
│   ├── package-app.sh
│   ├── install-replace.sh
│   ├── smoke-package.sh
│   └── smoke-bundle-launch.sh
└── src/
    ├── main.zig
    ├── capture_service.zig
    ├── storage.zig
    ├── macos_app.m
    ├── macos_clipboard.m
    ├── macos_hotkey.m
    └── macos_paste.m
```

## 数据存储

默认数据库路径：

```text
~/Library/Application Support/MaccyZig/Storage.sqlite
```

数据库使用 WAL 模式，元数据存放在 `history_items`，剪贴板内容存放在 `history_contents`。

## 权限

和其他剪贴板管理器一样，本应用会读取系统剪贴板。根据目标应用和粘贴路径，执行粘贴操作时可能需要 macOS 辅助功能权限。

如果粘贴动作不可用，请打开：

```text
系统设置 -> 隐私与安全性 -> 辅助功能
```

如果复选框已经勾选但粘贴仍然弹窗，说明 App 是 ad-hoc 签名的，参见「代码签名与
辅助功能权限」。

## 任务记忆与本地预测

打开「设置 → 智能推荐 → 任务记忆…」，勾选「根据当前任务预测粘贴内容」。默认关闭，单独使用不需要 Jev 或 API key。建议同时授予辅助功能权限。允许屏幕录制后，打开面板时还会在本机识别粘贴点附近的文字并比对图像。

例如从聊天窗口切到监控页面，复制几张截图、一个请求 ID 和一个链接，再回到原会话。应用结合离开前的问题、复制时的标签、相同编号、输入框和近期操作，在当前筛选允许的历史条目中寻找候选。匹配明确时预选对应行，旁边显示「编号一致」「同一条记录」「下一步常用」等原因。证据相近时只标记最多两条。最终粘贴需要用户确认，手动选择优先。

| 选项 | 作用和范围 |
| --- | --- |
| 根据当前任务预测粘贴内容 | 维护最近的应用、窗口、字段和复制关联。近 10 分钟的任务上下文只在内存中使用。历史内容的本地特征跟随条目生存期。 |
| 复制时识别缺失的字段标签 | 另行开启且有屏幕录制和辅助功能权限时，短文本缺少来源标签会尝试单次读取原窗口的局部图。仅使用能唯一对应复制内容的字段类别，不保存或上传截图。 |
| 记住我的粘贴习惯 | 在本机 SQLite 的 `task_events` 中保留最多 4,096 条记录，包括位置摘要、条目关联、操作阶段和纠错。首次授权并产生记录时才创建表。 |
| 接收本机应用提供的上下文 | 允许可选的 Chrome、Zed 和 zsh 组件通过本机消息端口发送有限信息。只接受与当前前台应用相符的提示。 |
| 允许 Jev 比较更早的历史条目 | 需要 Jev 同时开启。可向当前服务发送从保留历史中找出的最多 12 条候选预览和简短匹配原因。图片仍需独立授权。关闭这项时，云端候选维持原来的列表前 12 条。 |

「清除学习记录…」会清除本地任务上下文和学习表中的记录，保留剪贴板条目。关闭学习会停止使用和追加这些记录，需要移除旧记录时请另行清除。删除剪贴板条目时，关联学习记录也会删除。Jev 的文字评测样本单独管理，详见下节。

应用切换和焦点变化会触发本机预计算。输入框、表格、选区和会话名称能否读取，取决于目标应用的辅助功能实现。没有提供相应属性时，推荐仍可使用已有线索。不会监听全局键入内容或持续录屏。历史和屏幕可能包含敏感信息，启用 Jev 前请查看下面的共享范围。

可选集成随 App 打包。选择「任务记忆 → 打开集成文件夹」，按 [接入指南](integrations/README.md) 配置需要的组件。打包不会更改浏览器、编辑器或 Shell 的个人配置。

```sh
./zig-out/bin/maccy-zig task-self-check
./zig-out/bin/maccy-zig task-report --limit 100
node scripts/test-context-integrations.mjs
```

自检使用合成数据和内存数据库。离线报告区分面板选择、写入剪贴板、发出快捷键和观察到文字插入，最后一项只覆盖能核对选区的短文本。它不统计绕开面板的直接粘贴。集成测试需要 Node 和已打包的 App。设计与边界见 [任务记忆实现](docs/task-memory.md)。

## Jev 智能推荐（可选，默认关闭）

在「设置 → 智能推荐」中打开后，唤出面板时如果本地没有明确的匹配，会让
[TypeSafe 的 Jev 模型](https://docs.typesafe.ai/)判断：在你即将粘贴的那个应用里，
历史记录中哪一条才是你想要的，并直接预选它。Jev 返回的是候选行 id 上的类型化
choice，可以直接驱动选中逻辑。面板底部会显示选中了哪条以及置信度；
「操作… → 用 Jev 推荐要粘贴的内容」是同一个开关，方便不打开设置就切换。

在「设置 → 智能推荐」那一行左侧选择通过哪个服务调用 Jev，把对应的 API key 粘贴进去并点击
**保存并验证**：会先真实请求一次服务确认可用，通过后 key 才存进登录钥匙串（仅本机，不进
NSUserDefaults，也不进仓库），输入框随即清空。每个服务各存各的 key，来回切换不用重填。

三种服务说的是同一套 TypeSafe 报文，区别只有地址、模型名和凭证：

| 服务 | 请求地址 | 模型名 | 用什么 key |
| --- | --- | --- | --- |
| TypeSafe（直连） | `https://api.typesafe.ai/v1/systemone` | `jev-1.16.0` | TypeSafe API key |
| Vercel AI Gateway | `https://ai-gateway.vercel.sh/typesafe/v1/systemone` | `typesafe-ai/jev-1.16.0` | AI Gateway API key |
| 自定义地址 | `<Base URL>/v1/systemone` | 默认 `jev-1.16.0`，可改 | 上游服务要求的 key |

- **Vercel AI Gateway**：用的是它的
  [TypeSafe 兼容接口](https://vercel.com/docs/ai-gateway/sdks-and-apis/typesafe)，不需要 TypeSafe 账号，
  在 Vercel 控制台的 AI Gateway 里创建 API key 即可。Vercel 按 TypeSafe 的标价计费、不加价，每个团队
  每月有免费额度，但免费额度只覆盖一部分模型——Jev 在不在其中以 Vercel 的
  [Free Tier 模型列表](https://vercel.com/ai-gateway/models?freeTier=true)为准。
- **Cloudflare AI Gateway**：选「自定义地址…」。先在 Cloudflare 的 AI Gateway 里建一个
  [Custom Provider](https://developers.cloudflare.com/ai-gateway/configuration/custom-providers/)，
  `base_url` 填 `https://api.typesafe.ai`，slug 比如 `typesafe`；然后 Base URL 填
  `https://gateway.ai.cloudflare.com/v1/<account_id>/<gateway_id>/custom-typesafe`，API key 仍然填
  TypeSafe 的 key（网关原样转发）。如果网关开了鉴权，把 `cf-aig-authorization` 和 `Bearer <token>` 填进
  「附加请求头」，它的值同样存在钥匙串里。Cloudflare 的网关本身免费（日志、缓存、限流），但它只是
  你自己 TypeSafe key 前面的一层代理，模型调用的费用仍由 TypeSafe 收取。
- 自定义地址只接受 `https://`：API key 和剪贴板预览都经过这个地址。

### 搜索图片

在「全部」或「图片」里输入文字，就能查到截图中的中英文、颜色、来源、日期和条码类型。试试「红色报错」「昨天」「二维码」或 `503`。Apple Vision 在后台逐张识别，结果会陆续出现。首次加载模型可能需要几秒。索引和搜索结果小图只保留在内存里，重新启动后会重新识别。本机搜索不需要 API key。

在「设置 → 智能推荐 → 图片隐私…」可以单独允许两类图片离开 Mac。**两项默认关闭**，只有同时打开 Jev 总开关才会生效。授权按服务保存，自定义服务按完整 Base URL 区分。

| 授权 | 什么时候发送 | 发送给所选服务的额外内容 |
| --- | --- | --- |
| 剪贴板图片与搜图 | 请求粘贴推荐 | 本次候选中最多 3 张通过检查的缩略图 |
| 剪贴板图片与搜图 | 在「图片」页输入描述并停顿 350 毫秒 | 搜索词和最多 8 张候选缩略图，搜图请求不包含目标应用上下文 |
| 粘贴位置附近的画面 | 请求粘贴推荐，且有辅助功能和屏幕录制权限 | 目标应用粘贴位置附近的一张局部图 |

想按画面找图时，切到「图片」页输入「黑色背景的终端截图」或「上周的架构图」。Jev 给本机筛出的图片分别打分，结果按匹配程度排列，精确命中优先。搜索框持续输入不会对每个按键发请求。服务不可用时仍保留本机结果。选择其他标签或修改搜索词会取消旧请求。

**隐私与费用**　图片只在发送前临时编码。识别到条码、疑似凭证或扫描失败时会跳过相应图片。条码和二维码查询只在本机处理。识别可能漏掉隐私信息，缩略图中也可能有可读文字。图片会增加输入 token，实际计费见[模型说明](https://docs.typesafe.ai/models)。[图像接口](https://docs.typesafe.ai/images)仍属实验功能。自定义网关需要支持该接口并转发图片请求头。保存并验证 API key 只检查文字请求。

### 推荐与评测

Jev 处理最多 12 个候选的文字预览（每条最多 200 字符）、来源、复用记录和目标应用的输入上下文。屏幕录制权限允许在本机识别粘贴位置附近的文字，最多发送 600 字符。关闭画面上传后，这部分 OCR 文字仍会参与推荐。已识别的密码框和含疑似凭证的输入框跳过推荐，疑似凭证的候选和屏幕文字行会被过滤。

有图片时，同一请求会同时给出文字和视觉判断。通过置信度检查的视觉判断参与预选，面板会标注「Jev 看图推荐」。文字判断留作对照。没有把握时选中行不变。你手动选择后，迟到的推荐不会改变选中项。图片被服务拒绝时，客户端只在剩余时间内向同一服务重试一次纯文字请求。

「操作… → 查看 Jev 判断过程」显示最近一次截图、上下文、概率和耗时。开启检查器可能展示敏感内容。检查器记录在内存中。为了评测，粘贴时会另存本轮的文字上下文、候选预览、推荐行号和统计数据到本机 SQLite，最多保留 2,000 条。评测样本不保存图片或 Base64。清空历史时也会清除样本。

- `maccy-zig jev-report --limit 100` 离线比较同一次请求的文字和视觉判断，显示命中、误移选中行、耗时与输入 token。
- `maccy-zig jev-eval --limit 50` 用当前服务重放**文字**样本，每条都会发送并计费。请使用 App 包内的二进制。
- `maccy-zig jev-context` 打印当前焦点的文字上下文。`maccy-zig ocr-check` 测量屏幕识别耗时。更多细节见 [Jev 上下文说明](docs/jev-context.md)。

以下自检只用合成数据，无需密钥。图片自检覆盖本机视觉识别、敏感图拦截、缩略图尺寸、SQLite 召回和搜索排序。

```sh
./zig-out/bin/maccy-zig jev-self-check
./zig-out/bin/maccy-zig image-self-check
./zig-out/bin/maccy-zig ui-self-check
```

Apple Silicon 请使用原生版本。强制以 Rosetta 启动可能使 Vision 的中英文识别模型加载失败。这种情况下仍可在本机查颜色和条码，未通过检查的图片不会上传。

`ui-self-check` 在屏幕外检查中英文面板、设置和图片授权对话框，勾选测试仅操作测试窗口。设置 `MZ_UI_SNAPSHOT_DIR` 可以把窗口渲染成 PNG。

## 发布检查清单

发布到 GitHub 前：

- 运行 `zig build test`。
- 运行上面的任务、Jev、图片和界面自检。
- 运行 `./scripts/smoke-package.sh`。
- 运行 `./scripts/smoke-bundle-launch.sh`。
- 在干净的 macOS 账号或机器上验证打包后的 App。
- 确认打包产物的 bundle identifier 是 `io.github.chang1o1.MaccyZig`（与原版 Maccy 区分，确保 TCC 授权独立）。

## 许可证

MaccyZig 使用 MIT License。详情见 [LICENSE](LICENSE)。
