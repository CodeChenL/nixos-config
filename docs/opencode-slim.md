# OpenCode Slim

OpenCode 使用 `oh-my-opencode-slim` 替代 OMO；宿主为 **opencode-v2 2.6.7**（overlay
`overlays/pkgs/opencode-v2` 在 nixpkgs 官方 bun 构建配方上跟踪上游；内嵌模型目录由仓库
锁定的 `models-dev` 输入构建，避免快照落后于新增模型）。上游 issue #51541（toggle 类模型无推理变体，含全部 MiMo）
未修，mimo 字节补丁已**放弃**（无需 variant）；MiMo 模型（含 `mimo-v2.6-pro-ultraspeed`）及 MiniMax DeepSeek-Flash 使用该目录条目，不再在 `opencode.nix` 手工补 provider 模型。
插件固定为 3.0.11 正式版（源码构建，已合入 PR #2074 与 #2094）；3.0.11 的
task_report/内部唤醒继续走 `session.synthetic` admission，原先的
`internal-initiator-coalescing.patch`（并发内部唤醒合并为一次 turn 的优化）仍未重基、
当前未启用。PR #2074 增加了 `provider.content-filter`（含 OpenAI `cyber_policy`
HTTP 400 或流中断）的同模型 native continuation 重试：同一 provider/model/variant
最多追加两次 `CONTINUE` 后才走正常 fallback；预算按 session 持久化（子会话独立）。
`ChenIdeaCentre` 和 `ChenXiaomiElish` 使用同版原生 Rune 桌面（`opencode-desktop-v2`，
命令仍为 `opencode-desktop`）。桌面打包本仓库的 CLI，沿用 `service.json` 发现共享服务。

## Web 访问

`ChenIdeaCentre` 的 OpenCode 后端固定监听 `127.0.0.1:4098`（本地 OpenCode CLI/TUI 与
`ocs` 直连回环）；对外 `0.0.0.0:4096` 由 `sslh` 固定监听并按首包分流：

- HTTP → 直接转发到 `127.0.0.1:4098`
- HTTPS → 转发到 Caddy `127.0.0.1:4097`（`tls internal { on_demand }`，反代到
  `127.0.0.1:4098`；`default_sni 127.0.0.1` 处理无 SNI 的 IP 访问）

`sslh` 与 Caddy 监听地址固定，不随网卡/IP 变化重载或重启，因此连接不会因地址变化中断。
访问地址：

- `http://<当前任一 LAN/USB/WireGuard IPv4>:4096/`
- `https://chenideacentre.local:4096/`（Caddy local CA，根证书位于
  `/var/lib/caddy/.local/share/caddy/pki/authorities/local/root.crt`，可导入浏览器信任库）
- `https://<LAN IPv4>:4096/`（IP 无 SNI，使用默认 `127.0.0.1` 证书，需在浏览器接受证书警告）
- 本机 `http://127.0.0.1:4096/` 或直接 `http://127.0.0.1:4098/`（回环即 secure context）

非回环 HTTP 页面不是浏览器的 secure context；需要 WebGPU、剪贴板等 secure-context
能力时请用 HTTPS 或本机回环入口。

### Web 音视频播放

Rune Web 默认打开「设置 → 实验 → 时间线中的媒体」，已手动关闭的浏览器仍沿用原选择。
回复里用行内代码标出工作区文件（如 `out/tone.wav`）即可点击播放，也可以直接打开文件
预览，或用 `/media` 浏览当前会话。Home Manager 通过 `experimental.session_asset` 开启
服务端索引。具体编码能否解码取决于浏览器；显式鉴权的媒体沿用 Web 客户端每个文件
64 MiB 的读取上限，不把密码放进播放地址。

`/media` 可以播放工作区内的文件和服务端已存为 blob 的附件。只有消息内嵌数据、
没有文件路径或 `blobID` 的附件可被索引，但无法在面板中播放；这份配置没有改变
`experimental.media_blob` 存储策略。

`overlays/pkgs/opencode-v2/rune-web.nix` 复用桌面端的 Cargo 依赖（通过 `buildPackages` 支持
`x86_64-linux` 与 `aarch64-linux`），以 `--fuzz=0` 打补丁、`--remap-path-prefix` 清洗构建路径、
经单轮 `wasm-opt -Oz` 压缩主模块并按 `PSBC_PACKS` 校验内置插件 FNV-1a 哈希；字体、字典、
终端等未修改资源来自同版本官方发行包。若低功耗 ARM 主机需临时跳过本地 WASM 编译，可通过
`customWeb = false` 回退到官方静态资源。升级时核对 `packages/desktop/Cargo.lock` 的
`wasm-bindgen` 版本和 [上游 PR #76271](https://github.com/anomalyco/opencode/pull/76271)
的合入情况，避免重复应用 `web-reply.patch`。

### 额度查询

OpenCode Web/Desktop 没有插件侧栏接口，额度通过 `@slkiser/opencode-quota`
（overlay `overlays/pkgs/opencode-quota`，6.7.1）的 `/quota`、`/quota_usage`、
`/quota_status` 斜杠命令在聊天中输出报告，不触发模型回复；TUI 另有侧栏/状态栏。
AGY ACP 额度走 `OPENCODE_QUOTA_AGY_CLI=1` + `OPENCODE_AGY_PATH` 调用
`agy usage --json`（未使用 google-agy-auth companion）。`~/.config/opencode/opencode-quota/settings.jsonc`
由 activation 物化为普通 0600 文件（非只读链接），`/quota_settings` 可临时修改；
下次 Home Manager 切换会恢复 `home/chen/opencode.nix` 中的声明值。

## 配置

- `home/chen/opencode.nix`：服务端与 TUI 插件注册、provider、MCP、记忆插件和后台任务环境变量。
- `home/chen/shell.nix`：`opencode-caps on|off|toggle|500k|status` 只切换限额插件，
  不改各模型手工设置。`500k` 在运行时把 OpenAI GPT 的默认**输入**上限下调至 500000，
  保留回复空间和更小的窗口；显式 `limit` 配置优先。切换不需要后台服务在线。
  旧版写入的 `context=input=500000` 与手工值无法区分，先用 `opencode-caps status`
  核对清单。仅当清单全是旧版生成值时才执行 `opencode-caps migrate-500k`：
  它删除这些配对字段并启用新策略，保留 `output` 等其他设置。旧版曾覆盖的原值无法推断。
- `home/chen/opencode-slim.nix`：Slim 角色、模型链、fallback 和并行设置。
- `overlays/pkgs/oh-my-opencode-slim/default.nix`：固定源码、依赖、构建和回归测试（3.0.11 正式版源码）。

主代理为 `orchestrator`，不固定主会话模型，保留用户通过模型选择器选择的模型。
仅使用 slim 内置 5 角色（**不自定义 agent**）：角色提示词由 slim 自动注入，配置只负责模型。
每个角色保留跨 provider 的备用模型链。

模型阵容按**首发模型**分五套 **preset**（`preset` 为默认激活），**按需分配**：
`oracle` 是重推理岗、家族 head 首发；`designer`/`fixer`/`observer` 要的是快与
视觉（Kimi K3.1 系含图像输入），统一 Kimi K3.1 Pro Highspeed 首发，其中
`designer` 的家族 head 上到**第 2 首发位**（设计判断受益强模型）；`explorer`
是检索岗、走检索链首发。当前 `astra` 与 `sol` 槽都使用 GPT-6.3 Astra；
`-fast` 变种把套内 GPT 模型换成 `-fast` 通道，并把统一尾巴的 MiMo 槽换成
`mimo-v2.6-pro-ultraspeed`。

| preset | `oracle` | `designer` | `fixer`/`observer` | 说明 |
| --- | --- | --- | --- | --- |
| `opus55` | Opus 5.5 max → K31 | K31 → Opus 5.5 max → GPT-6.3 Astra xhigh | Opus 5.5 max → K31 → GPT-6.3 Astra xhigh | 思考深度经 `output_config.effort` 可调（无需 -thinking 模型） |
| `astra`（默认） | GPT-6.3 Astra xhigh → K31 | K31 → GPT-6.3 Astra xhigh | K31 → GPT-6.3 Astra xhigh | 重推理家族 |
| `astra-fast` | GPT-6.3 Astra Fast xhigh → K31 | K31 → GPT-6.3 Astra Fast xhigh | K31 → GPT-6.3 Astra Fast xhigh | `astra` 的 -fast 通道变种 |
| `sol` | GPT-6.3 Astra xhigh → K31 | K31 → GPT-6.3 Astra xhigh | K31 → GPT-6.3 Astra xhigh | 当前与 `astra` 同一模型 |
| `sol-fast` | GPT-6.3 Astra Fast xhigh → K31 | K31 → GPT-6.3 Astra Fast xhigh | K31 → GPT-6.3 Astra Fast xhigh | `sol` 的 -fast 通道变种 |

普通套在表列模型之后统一接 `mimo-v2.6-pro` →
`deepseek/deepseek-flash` max → `minimax-cn-coding-plan/DeepSeek-Flash` max →
`minimax-cn-coding-plan/MiniMax-M4` max；`-fast` 套模型顺序相同，只把 MiMo 槽
换成 `mimo-v2.6-pro-ultraspeed`。普通 `explorer` 检索链为
`deepseek/deepseek-flash` → `minimax-cn-coding-plan/DeepSeek-Flash` →
`gpt-6-luna-fast` → MiMo 槽 → `MiniMax-M4`；
`opus55` 的 `explorer` 在最前增加 Claude Opus 5.5。
`orchestrator` 主模型始终由 `/model` 手选，其 fallback 链为
`claude → gpt-6.3-astra → k31` 后接上述统一尾巴（`astraHead` 与 `solHead`
当前相同，链中只保留一次）。
切换：`/preset opus55|astra|astra-fast|sol|sol-fast`（当前会话即时生效，只影响
子代理推理设置）或 `OH_MY_OPENCODE_SLIM_PRESET=<name>`；改配置的 `preset` 值
影响之后的新会话。

| 原有用途 | Slim 角色 |
| --- | --- |
| 主会话协调 | `orchestrator` |
| 代码探索、外部资料 | `explorer`（`librarian` 是其别名） |
| 常规实现、设计、视觉分析 | `fixer`、`designer`、`observer` |
| 架构咨询 | `oracle` |

后台子代理由 OpenCode v2 原生生命周期管理，slim 配置只声明
`backgroundJobs.mode = "native"`；`defaultConcurrency`、`wallClockTimeoutMs`、
`maxSessionsPerAgent` 等属于 v1 managed-only 字段，在 v2/slim 3.x 下不再声明
（否则会拒绝加载整个插件）。
任务停止或取消后保留子会话，使用 `task_status` 查看、`task_result` 取结果、
`task_revive(task_id, prompt)` 续跑——在主会话发起，续跑发生在同一子会话内。
注意：slim 的提示词不会主动建 todo，todo 驱动的自动唤醒（`orchestratorWake`）在
纯 omos 用法下不会触发；长程任务建议开工时显式要求建 todo 清单，或直接派后台
子任务走 children 唤醒 + `task_revive`。

fallback 配置为 `maxRetries = 5`、`retryDelayMs = 10000`（10s）。
内容/安全过滤拒绝（`provider.content-filter`，含 OpenAI `cyber_policy` HTTP 400 或
流中断）不再立即切换模型：PR #2074 在 OpenCode 2.6 的 native continuation 路径下，
先在同一 provider/model/variant 上追加至多两次 `CONTINUE` 重试；预算按 `sessionID`
持久化（子会话独立，删除会话清理，用户 Stop 丢弃挂起 continuation），两次耗尽后才
进入正常 fallback 链并沿用 `maxRetries`/`retryDelayMs`。3.0.11 起恢复了 per-agent
`skills`/`mcps` 注册默认项（ADR-006），与 OpenCode 全局 `permissions` 并用。
V1 内部完成通知和自动继续优先沿用已切换的模型；新的用户轮次可重新选择。
PR #2074 继续使用宿主 retry hook 切换模型；旧的 abort 加 prompt 重放 fallback 路径
仍关闭。
Slim 的错误分类和重试策略与旧 OMO 不完全相同，旧配置中的 HTTP 状态列表和冷却参数没有同名直译。

配置由 Home Manager 生成，为只读文件。`/preset` 只做会话级切换；其"写入/保存
preset"功能不适用于这份声明式配置，持久修改模型分工请编辑 Nix 配置。主会话的
模型选择器不受影响。
V1 通过 `skills.paths` 加载 Slim 内置 skills，用户的 `.agents/skills` 和 `.claude/skills` 继续由原配置提供。
opencode-mem、Ghidra、Konnect 保留。Council 未配置，自动终端分屏默认关闭。
桌面伴随进程的打包、配置与素材工程已全部移除。

## 生效

待运行中的任务完成后，在仓库根目录执行：

```sh
sudo nixos-rebuild switch --flake .#ChenIdeaCentre
```

只改 `~/nixos-config/secrets/` 时也使用同一条命令。Home Manager 同步成功后按需刷新
运行中的 `opencode-web` 和 `dsh-web`，不自动启动已停用服务。独立启动、未由 systemd
管理的进程不被强制终止。终端环境没有重新登录时，使用：

```sh
OPENCODE_EXPERIMENTAL_BACKGROUND_SUBAGENTS=true OPENCODE_ENABLE_EXA=1 opencode
```

继续旧会话时，将主代理切换为 `orchestrator`。旧 OMO 的 agent 名称和 `background_*` 工具不再注册。
Home Manager 切换会移除旧 `.omo/omo.jsonc` 的托管链接；opencode-mem 数据不做删除或迁移。
会话/凭据方面：V2 首次启动执行一次性的 V1→V2 迁移（含 `import_legacy_credentials`，读取
auth.json 入库）。Home Manager 现在通过 `home/chen/opencode-sync-credentials.py` 调用 V2
官方凭据 API，同步运行时读取的 `secrets/opencode/{and,deepseek,kimi,xiaomi,minimax}.key`
（anthropic 与 openai 共用 Sub2API 网关的 `and.key`）；
不再重写 auth.json，也不要求未使用的 vamrs 两个 key 文件存在。

## 升级与验证

1. **桌面与 Web 插件**：ACP 和 Quota 的 GUI 入口采用 Psychoscript `gui/plugin.toml`。
   升级后退出旧桌面再启动，检查 GUI 加载、授权提示、切换模式和刷新模型。桌面源码与
   CLI 必须配套升级；锁定的 master 尚未包含 [nixpkgs #606322](https://github.com/NixOS/nixpkgs/pull/606322)，
   `overlays/default.nix` 暂时回合了该 PR 的 Cargo 哈希与服务文件名修正。
2. **V2 凭据同步与按需刷新**：每次 activation 在本机随机端口启动密码保护的
   临时 V2 服务，通过 `/api/credential` 创建并原子激活新密钥，回读校验后只清理旧的
   `Home Manager: …` 托管账户；重复执行不增殖账户。迁移后的轮换、首启后补 secrets 均支持。
   `auth import` 虽支持 stdin，但跳过已有 ID、保留原活动账户，不能单独用于轮换。
   密钥不进入 argv、日志或 Nix store；数据库/sidecar 为 0600，数据目录为 0700。
   缺失文件逐项告警并保留原账户（删除 secrets **不等于撤销授权**）；空/不可读文件或 API
   故障使 activation 失败，禁止静默宣称成功。各供应商单独切换，并非跨供应商事务，失败可重试。
   同步脚本不加载项目插件。`hosts/home-secrets.nix` 在激活成功后对比运行时输入指纹，
   只刷新受影响的用户服务。只管理默认本地数据库（尊重 `XDG_DATA_HOME`，拒绝 `OPENCODE_DB`
   覆盖）；不更新远端服务、V1 auth.json，也不删除迁移/手工/OAuth 账户，旧非托管密钥需自行清理。
   该 API 契约已在 2.6.7 上重跑（2026-12-25），升级宿主时须重跑隔离回归：

   ```sh
   OPENCODE_TEST_BINARY="$(nix build .#nixosConfigurations.ChenIdeaCentre.pkgs.opencode-v2 --no-link --print-out-paths)/bin/opencode" \
     python3 home/chen/opencode-sync-credentials.test.py
   ```

3. ~~**codex-desktop-api-key 的 divider 性能补丁在新版 bundle 上被跳过**~~ —— 该社区包已不再
   安装（桌面端改用 nixpkgs master 的官方 `chatgpt` 包），此条作废。
