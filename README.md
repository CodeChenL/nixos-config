# ChenIdeaCentre NixOS 配置

ChenIdeaCentre 维护的 NixOS 多主机配置，使用 Nix Flakes + home-manager + 多个 overlay。

## 主机

| Host | 架构 | 用途 |
| --- | --- | --- |
| `ChenIdeaCentre` | x86_64-linux | 主桌面，KDE Plasma 6 Wayland + NVIDIA |
| `ChenWSL` | x86_64-linux | WSL2 中的 NixOS |
| `Aliyun` | x86_64-linux | 主机名 `ChenAliyun`，Btrfs、Sub2API 和 kiro-rs |
| `ChenRadxaOrionO6N` | aarch64-linux | Radxa Orion O6N (CIX Sky1)，运行 OpenWrt 容器 |
| `ChenAsahiLinux` | aarch64-linux | Apple M1 Mac mini，Asahi Linux + OpenClaw 网关 |
| `ChenXiaomiElish` | aarch64-linux | Xiaomi Pad 5 Pro，EFI/systemd-boot，保留 ABL 恢复镜像 |

切换主机的标准命令：

```sh
sudo nixos-rebuild switch --flake .#ChenIdeaCentre
```

## 目录结构

```
.
├── flake.nix              # 入口：inputs、mkHost helper、多台主机定义
├── hosts/
│   ├── common.nix         # 除 Aliyun 外五台主机共享的 Nix 设置、用户、基础包
│   ├── ChenIdeaCentre/    # 主桌面
│   ├── Aliyun/            # 阿里云轻量服务器（Btrfs + Sub2API）
│   ├── ChenWSL/           # WSL2 主机
│   ├── ChenRadxaOrionO6N/ # Radxa 板
│       └── openwrt/       # OpenWrt 容器：UCI 配置 + 启动脚本
│   ├── ChenAsahiLinux/    # Apple M1 Mac mini / Asahi Linux
│   └── ChenXiaomiElish/   # Xiaomi Pad 5 Pro / SM8250 / EFI
├── home/chen/             # home-manager：用户环境
│   ├── lsp.nix            # LSP/工具集（dev 与 headless 共享）
│   └── dev.nix            # 桌面主机的 LSP + 桌面工具 + 重资源 SDK
├── overlays/              # 自定义 packages
│   ├── default.nix        # 入口：unstable/master/NUR 通道 + 包聚合
│   ├── apply-debian-patches.nix
│   ├── linux-cix-main/    # 交叉编译的内核 overlay
│   ├── cix-*/             # CIX SoC 专用 VPU/NPU/固件 overlay
│   └── pkgs/              # 业务包（freedownloadmanager 等）
├── skills/                # AI Agent skills（lore-mail、radxa-*）
├── docs/                  # 当前安装与运维 runbook
└── .github/workflows/     # CI：flake check + overlay 构建
```

## 自定义 overlay

新增包约定：

1. 在 `overlays/pkgs/<name>/default.nix` 中直接返回包或包函数：
   ```nix
   { inputs, final, prev }:
   final.callPackage ({ lib, ... }: stdenv.mkDerivation { ... }) { }
   ```
2. 在 `overlays/default.nix` 中显式加入 `<name> = import ./pkgs/<name> { inherit inputs final prev; };`。
3. 包定义放在 `overlays/pkgs/<name>/default.nix`；少数共用 patch/lockfile 仍可放在 `overlays/` 顶层，由对应包显式引用。

如果包依赖 `inputs.*`（如 radxa-linkr-debuggerctl），仍可在包定义或 `overlays/default.nix` 中访问 `inputs`。

## 密钥管理

- 每台目标机的密钥源统一保留在 `/home/chen/nixos-config/secrets/`，目录 `0700`、文件 `0600`，不加入 Git。远端构建不会替你传送未跟踪文件。
- 先改完本次所有输入，再按上面的普通 `nixos-rebuild switch` 应用。即使 Nix 配置未变，开机和 switch 也会重新检查；无需另外复制运行文件或重启服务。失败时修正输入，再次 switch 即可。
- `secrets/gpg-public.key` 为 ASCII armored 公钥文本，可直接复制到 GitHub GPG keys；`secrets/gpg-secret.key` 为本地私钥备份，不可上传
- 只在运行时读取密钥，不用 `builtins.readFile` 或构建期摘要。请从 Git 工作树用 `.#主机名` 或 `git+file:///home/chen/nixos-config#主机名` 构建，不要强制使用会收集未跟踪文件的 `path:` 输入。
- `ChenAsahiLinux` 的 OpenClaw 网关声明式引用 `secrets/opencode/minimax.key` 和 `secrets/openclaw/gateway-token`
- `ChenAsahiLinux` 暂不在 flake 中直接引用 `/boot/efi/asahi` 的非再分发固件，以保持纯评估
- `o6n-openwrt-reconcile` 在运行时用 `secrets/o6n-openwrt.env` 渲染 `@@OWRT_SECRET:NAME@@` 占位符
- Home Manager 激活后按输入变化刷新已运行的 OpenCode Web、DSH Web 和 OpenClaw；手工停止的服务不会被拉起。DSH、OpenCode、Codex 缺少可选密钥时保留已有凭据，删除源文件不代表撤销授权。
- [Aliyun 运维手册](docs/chen-aliyun-ops-runbook.md#secrets) 和 [O6N 手册](hosts/ChenRadxaOrionO6N/openwrt/README.md#secrets) 区分可轮换输入、首次初始化种子与应用自身维护的状态。

`nix build --no-link .#checks.x86_64-linux.runtime-secrets .#checks.x86_64-linux.kiro-setup` 在测试机中使用合成数据验证同代切换、失败重试及初始化边界，不操作现役服务。

## CI

| Workflow | 触发 | 检查项 |
| --- | --- | --- |
| `nix-flake-check.yml` | 每次 push/PR | 禁用 IFD 的全平台检查、六主机 dry-run、secrets 跟踪检查、ShellCheck |
| `nix-overlay-build.yml` | 手动 + 每周一 | 分别在原生 x86_64、ARM64 runner 构建选定的 overlay 包 |

CI 只用 GitHub 托管 runner + 公开免费的 `DeterminateSystems/nix-installer-action`，**不**依赖 Cachix 私有缓存（成本太高）。

## 系统清理策略

- 导入 `hosts/common.nix` 的主机每日清理 7 天前的旧 system generations
- 每日清理 30 天前的 home-manager generations（`home/chen/default.nix` 的 `services.home-manager.autoExpire`）
- 当前各主机未启用 `auto-optimise-store` 或定期 store 优化。

`boot.loader.<loader>.configurationLimit` 限制启动菜单条目，不等同于删除系统 generations。

## 开发工具

`home/chen/dev.nix` 包含 VS Code（带运行时库包装）和 WakaTime；`b4` 由 `home/chen/packages-cli.nix` 提供。

`home/chen/opencode.nix` 管理 OpenCode 配置，并通过 V2 API 同步凭据。CLI 和原生桌面分别使用
`opencode-v2` 和 `opencode-desktop-v2`，详见 [OpenCode Slim](docs/opencode-slim.md)。
Codex 模板更新只轮换一份 `~/.codex/config.toml.hm-bak.latest`；已有时间戳备份不自动删除。

## 故障排查

- O6N/OpenWrt 网络、部署与恢复：参考 `hosts/ChenRadxaOrionO6N/openwrt/README.md`
- Aliyun 运维/迁移/回滚：参考 `docs/chen-aliyun-ops-runbook.md`
- Xiaomi Elish 构建与首次启动：参考 `docs/xiaomi-elish-bringup.md`
- OpenWrt 容器实现：`hosts/ChenRadxaOrionO6N/openwrt-container.nix` 中的 ensure/reconcile systemd 单元
- skill 工作流：每个 skill 自带 `SKILL.md`（`skills/*/SKILL.md`）
