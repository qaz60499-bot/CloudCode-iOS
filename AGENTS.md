# CloudCode-iOS 工作区规则（DevSpace / Codex 会话必读）

本文件为项目级护栏，优先级高于 `D:\wendangcodex\AGENTS.md` 的通用部分。
目的只有一个：**别让单轮对话变重**。本项目的证据目录里存在 1 MB 级日志和 10 MB 级截图，
一次整读就能把整轮对话顶穿。

## 0. 先读这条（最高优先级）

`read` 工具**每次调用最多返回 2,000 行 / 50 KB**，超出的部分被静默截断。
所以**任何超过 50 KB 的源文件都不许整读**：读全一个 268 KB 的文件要 6 次以上调用，
每次灌进上下文约 5 万字符，单轮直接报废。

- 先用 `grep` / `glob` 工具定位到具体行区间（本工作区**已开放这两个工具**，
  不要用 bash 里的 grep 代替），再 `read` 带 `offset` + `limit` 取不超过 300 行的小窗口。
- **同一个文件在同一轮里只读一次。** 需要再确认时，只读你上次没读过的那一段。
- `Sources/CloudCodeApp/AppEnvironment.swift`（268 KB）是本项目最大的单文件陷阱，
  实测一天内被读 31 次。除非真的要改它，否则不要打开。

## 1. `.delivery/` 的读取上限

`.delivery/` 里存放 CI 日志、崩溃报告、截图与交付产物，体积实测如下。**禁止整读**：

| 类型 | 实测体积 | 唯一允许的读法 |
|---|---|---|
| `ci-*.log`、`build*-ci-*.log` | 0.6 ~ 1.3 MB | `rg`、`tail -n 200`、按时间窗口切片 |
| `*.png` 截图 | 9 ~ 11 MB | 单张查看图像本身，**禁止**文本读取 |
| `*.ipa`、`*.delivery.enc` | 约 9 MB | 只看元数据：`ls -l`、`shasum`、`unzip -l` |
| `*.ips` 崩溃报告 | 数十 KB ~ MB | `head -n 80`，只取异常类型与调用栈顶部 |
| `acceptance-*/`、`run-*/artifact/` | 单目录几十 MB | 先 `ls`，再按需取单个文件 |

- **任何单次读取的输出不得超过约 20,000 字符。** 超了说明做法错了，不是文件太大。
- 要定位 CI 失败原因，先过滤再读，例如：
  `rg -n "error:|FAIL|failed" .delivery/ci-*.log | head -50`
- **已读过一次的大文件不要重复读。** `Sources/CloudCodeApp/AppEnvironment.swift`（268 KB）
  曾在一日内被重复读取 16 次；再确认时只读变化的那一段。

## 2. 搜索必须限定目录

- `D:\wendangcodex` 根工作区有 **504,501 个文件 / 83,737 个目录**，在根上跑递归命令必然撞到
  工具约 40 秒的 yield 上限，并额外浪费一整轮模型往返。
- 优先使用 `grep` / `glob` 工具，并带明确的子路径（`Sources/…`、`Tests/…`）。
- 必须用 shell 时把范围钉死：`rg -n "foo" Sources Tests`。**禁止** `rg -n "foo" .` 或在根上 `find`。
- 本项目自身只有 **6,733 个文件 / 490 个目录**，在 `CloudCode-iOS/` 内搜索是毫秒级，没有理由扩大范围。

## 3. 等待型命令一律转后台

CI、真机、构建这类要等几十秒到几十分钟的活儿：

- 启动时后台 + 落盘：`nohup <cmd> > .delivery/<name>.out 2>&1 &`
- 下次需要结果时只读关键行：`tail -n 40 .delivery/<name>.out`
- **一次等待 = 一次调用。** 不要用 `sleep` + 重试把一次等待拆成十几次调用。
- 命令被 yield 时**续等它原来那个会话**（`write_stdin`），不要重发一条同样的命令。
  重发会白丢一整轮模型往返，并且是本项目历史上调用数膨胀的直接原因之一。

## 4. 批量取证，压低单轮调用数

- 同一轮里把互不依赖的只读检查合并进一条 shell 调用（`;` / `&&` 串联），并用
  `head` / `tail` / `rg` 压住输出。
- 一次编辑把同一文件里所有已知的精确替换做完，再统一验证一次；不要每改一行验一次。
- 复用已有的 `workspaceId`，不要反复 `open_workspace`。

## 5. 长任务与会话连续性

- 本工作区的任务普遍偏长。一旦出现上下文偏大、响应变慢的迹象，
  **先把当前结论落盘成小文件**（如 `.delivery/notes-<topic>.md`），再开新对话继续，
  不要在一个已经跑了几小时的对话里硬撑。
- 落盘只写结论，不写原始输出。原始日志留在 `.delivery/`，让后续会话按需 `rg` 取。

## 6. iPhone AX / OCR 可视状态硬隔离

手机侧曾出现 Accessibility Inspector / AX Audit 运行态残留导致的绿色可视块。设备重启会清掉它，
但不能把重启当修复，也不能把它归因成 Cloud Code 自身 UI/IPA 问题。

- 普通截图、OCR、PC-control 验收只走 `ScreenshotService -> Local Vision OCR`；
  **不得为了截图/OCR 打开 AccessibilityAudit / deviceInspector**。
- 只有显式 AX 诊断才允许启用 `deviceInspectorEnable:`、app monitoring 或 target PID。
- 任何 AX 诊断**禁止裸跑**。统一使用：
  `python .delivery/run_ax_guarded.py .delivery/<ax-script>.py [args...]`
- guarded runner 和 AX 脚本都必须 fail-closed：进入前、退出后都关闭 visuals/monitoring，
  清零 target/UI PID，并执行 `deviceInspectorEnable=False`；单个清理动作失败不能阻断后续清理。
- 如果绿色块/绿框再次出现，优先使用与 Cloud Code 解耦的手机运行态工具：
  `D:\wendangcodex\iPhoneRuntimeTools\Clear-iPhone-Green-Inspector.cmd`
  它会清理 Inspector 状态；hard 模式会重启一次 `axauditd` 后再次清理，不修改 App、不重建 IPA。
- `axauditd` 是 iOS launchd 管理的系统服务，可自动重启；它存在本身不等于绿块仍存在。
  真正验收目标是 Inspector / AccessibilityUIServer 的可视 scene 和 monitoring 状态被撤销。
- `.delivery/status_green_indicator_live_readonly.py` 会把右上角固定的约 26×27 绿色状态栏元素误判为候选；
  这些候选不得单独作为“绿块存在”的依据，必须结合真实截图位置或用户目视判断。

## 7. Shared iPhone short leases

- Every Agent phone operation must take a short turn in the shared FIFO queue at `D:\DevSpace\state\phone-queue` through this project's existing `device_step.py` entry. The currently connected owner labels are examples, not a limit on the number of cooperating Agents; a new entry must explicitly use the same queue state directory.
- Queue ownership is determined by the FIFO ticket and existing device-window/controller checks. A page mismatch alone does not mean another Agent is using the phone or that it is free. When the target page is absent, refresh the page evidence and, within the current task authorization, switch to the target App/page and locate the control again.
- The queue coordinates Agent calls only; it does not track a person's manual touches. If the foreground/page changes unexpectedly while a lease is held, stop touching and refresh Owner/controller and page evidence before continuing. Each touch remains a bounded operation; do not carry coordinates across frames.
