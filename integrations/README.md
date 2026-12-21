# MaccyZig 本机应用接入

在「设置 → 智能推荐 → 任务记忆…」中打开本地预测和「接收本机应用提供的上下文」，保存后再接入需要的组件。所有组件都可选，不需要 API key。主程序只在这两个开关同时开启时监听本机消息端口，不启动 HTTP 服务。

以下命令假设使用安装在 `/Applications` 中的应用。若从仓库的 `dist` 目录运行，请相应调整应用路径。不要直接修改签名包里的文件。

## Chrome

1. 打开 `chrome://extensions`，启用开发者模式。选择「加载已解压的扩展程序」，选择本目录里的 `chrome` 子目录。可在文件选择框里按 ⇧⌘G 输入完整路径。
2. 复制扩展页面显示的 32 位 ID。下面的注册命令会在当前用户的 Chrome NativeMessagingHosts 目录新增一个 JSON 文件，只允许该扩展 ID 调用本机程序。已有同名配置会保留。

```sh
app=/Applications/MaccyZig.app
helpers="$app/Contents/Resources/Integrations"
"$helpers/chrome-host.sh" YOUR_EXTENSION_ID
```

3. 重新加载扩展，在需要的普通 HTTP 或 HTTPS 页面点击工具栏里的 MaccyZig。再次点击停止该页面的提示。页面刷新后需要重新开启。扩展不申请所有网站的访问权限，也不处理隐身窗口。
4. `ON` 表示已开启当前页提示，`?` 表示主程序未接受最近一次提示，`!` 表示注入或原生消息失败。检查主程序是否运行、授权是否打开、扩展 ID 和注册文件路径是否一致。

提示包含域名、有限的路径片段、表单名称与标签、表格列名和行号。不会读取输入框的值、Cookie 或 URL 查询参数。标签和路径也可能携带业务信息，只在信任的页面上启用。

卸载时在 Chrome 移除扩展，并从 `~/Library/Application Support/Google/Chrome/NativeMessagingHosts/` 中移走 `io.github.chang1o1.maccyzig.context.json`。若 App 或扩展移动位置，请核对新的 ID 和路径再注册。

## Zed

把本目录中 `zed/tasks.json` 的任务对象追加到用户的 `~/.config/zed/tasks.json` 或目标工程的 `.zed/tasks.json`，保留原有任务。若应用位置不同，在副本里修改 `command`。

在当前文件使用 `task: spawn` 选择 `MaccyZig: Share current editor context`。任务提供工作树名、文件名、当前符号和语言。它按需运行，不读取整个文件或选中文字。切换文件后重新运行即可更新。删除该任务即可停用。

## zsh

在需要的交互式终端中加载脚本。可用于 Otty、Ghostty、Terminal 和 iTerm 等终端。下面的设置只影响当前会话。

```sh
export MACCYZIG_BIN=/Applications/MaccyZig.app/Contents/MacOS/maccy-zig
source /Applications/MaccyZig.app/Contents/Resources/Integrations/zsh/context.zsh
```

脚本在提示符出现时异步发送项目和目录的末级名称、分支、上一条命令的粗分类与退出状态。分类在当前 Shell 内完成，不发送命令原文、参数和输出。没有 Git 仓库时仍可使用目录和退出状态。

在当前终端停用钩子可用下面两行。

```sh
add-zsh-hook -d preexec maccyzig_classify_command
add-zsh-hook -d precmd maccyzig_prompt_context
```

## 数据边界

- 消息有 4 KiB 上限，接收端只解析已知字段并限制长度。浏览器提示必须对应当前浏览器，编辑器与终端也会核对前台应用。普通本机消息不具备发送者身份认证，提示只参与推荐，不触发粘贴或执行命令。
- 临时提示在 90 秒内参与当前焦点判断。已经形成的任务上下文在内存中保留约 10 分钟。已授权的长期学习只保存位置摘要、条目引用和操作统计。
- 关闭应用集成会停止监听。单独授权 Jev 扩展候选范围后，它可以看到候选预览和固定的匹配原因，不能读取这些组件的原始消息。
