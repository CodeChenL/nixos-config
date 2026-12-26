# ChenAsahiLinux 安装 Runbook

本文档面向 `chen@192.168.2.35` 这台 Apple M1 Mac mini。该机器当前运行 Debian 13 + Asahi Linux，磁盘布局已经包含 macOS、Asahi UEFI 环境、Linux `/boot`、Linux `/` 和 Recovery 分区。

## 0. 风险边界

- 本 runbook 只适用于当前 `192.168.2.35` 的现有 `/dev/nvme0n1` GPT 布局。
- `hosts/ChenAsahiLinux/hardware-configuration.nix` 只声明现有文件系统的挂载。**不要在这块盘上运行 disko 分区或格式化模式**：即使不使用 destroy，也可能改写 Apple 分区的 GPT 名称和属性、同时跳过已有的 ext4 文件系统。
- 先备份 `/home/chen`、服务数据和 ESP，确认可以恢复。第 5 节的全新安装会清空 p6、p7；保留数据或修复已有系统时禁止执行格式化步骤。不要将 NixOS 直接覆盖安装到旧 Debian 根目录。
- 如果 GPT、iBootSystemContainer、RecoveryOSContainer 或 Asahi UEFI 分区被破坏，可能需要另一台机器通过 DFU/`idevicerestore` 恢复。

## 1. 控制机准备

当前仓库位于控制机 `/home/chen/nixos-config`。逐项确认需要的新文件已进入 Git 索引，
`secrets/` 无跟踪项；有遗漏时仅添加确认过的源码路径。使用远端 Git 安装还需保证远端已有所需版本。

```sh
git status --short
git ls-files -- secrets/
```

下载或构建 `nixos-apple-silicon` installer ISO。推荐直接下载 release ISO：

```sh
# 打开 release 页面，下载最新 installer-bootstrap ISO
xdg-open https://github.com/nix-community/nixos-apple-silicon/releases
```

写入 U 盘，注意 `of=` 必须是整盘设备，不是分区：

```sh
sudo dd if=nixos-apple-silicon.iso of=/dev/sdX bs=4M status=progress conv=fsync
sync
```

## 2. 目标机启动安装器

目标机是 `192.168.2.35`，不是当前控制机。当前机器已经能启动 Debian Asahi，所以优先复用现有 Asahi UEFI/U-Boot 环境，不要在控制机执行 Asahi installer。

1. 在目标 Mac mini 上插入 NixOS Apple Silicon installer U 盘。
2. 接 HDMI 显示器、键盘和网线。
3. 开机进入 U-Boot；如果自动启动旧 Debian，按键打断 autoboot。
4. 在 U-Boot 执行：

```text
bootmenu
```

选择 `usb 0`。如果没有菜单项，依次尝试：

```text
bootmenu -e
```

或：

```text
setenv boot_targets "usb" ; setenv bootmeths "efi" ; boot
```

进入 installer 后：

```sh
sudo su
setfont ter-v32n  # 可选，字体太小时使用
```

## 3. 确认目标分区

在 installer 中确认磁盘仍是当前布局：

```sh
lsblk -o NAME,START,SIZE,PARTTYPE,PARTLABEL,PARTUUID,UUID,LABEL,FSTYPE,MOUNTPOINTS /dev/nvme0n1
```

必须匹配以下关键分区：

| 分区 | 用途与起止扇区（512 B） | 标识 |
| --- | --- | --- |
| `nvme0n1p5` | Asahi ESP `/boot/efi`，205643824–206667823 | UUID `30E1-58BA`，PARTUUID `7029a9db-5103-4a23-b979-21010fb19db8` |
| `nvme0n1p6` | NixOS `/boot`，206667824–209813551 | PARTUUID `ebe4f8eb-0c48-42c7-8e87-473a7ff87886` |
| `nvme0n1p7` | NixOS `/`，209813552–966619183 | PARTUUID `4815c1fe-58f9-4369-ae82-a4a86858f3e4` |

若磁盘、分区号、范围或标识与上表不一致，立即停止。安装器 root shell 中定义下列变量，保留该 shell 供第 5 节使用：

```sh
esp=/dev/disk/by-partuuid/7029a9db-5103-4a23-b979-21010fb19db8
bootfs=/dev/disk/by-partuuid/ebe4f8eb-0c48-42c7-8e87-473a7ff87886
rootfs=/dev/disk/by-partuuid/4815c1fe-58f9-4369-ae82-a4a86858f3e4
```

## 4. 获取配置仓库和 secrets

把配置放到 installer 的 `/mnt` 之前，可以先克隆到临时目录：

```sh
mkdir -p /tmp/install
cd /tmp/install
git clone <your-nixos-config-repo-url> nixos-config
cd nixos-config
```

没有远端 Git 仓库时，改用以下步骤。先在安装器控制台给临时 root 账户添加控制机的
**公钥**，确认 sshd 已启动并记下安装器的主机密钥指纹。不要复制任何私钥，也不要跳过指纹核对。

```sh
mkdir -p /tmp/install
mkdir /tmp/install/nixos-config  # 必须是新目录
install -d -m 0700 /root/.ssh
cat >> /root/.ssh/authorized_keys  # 粘贴控制机的 SSH 公钥一行，然后按 Ctrl-D
chmod 0600 /root/.ssh/authorized_keys
systemctl start sshd
ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub
```

在控制机上将 `installer_ip` 设为安装器的实际 IPv4。只传 Git 索引列出的工作树文件，不传 `.git`、构建输出和其他主机的运行状态：

```sh
(
  set -euo pipefail
  cd "$HOME/nixos-config"
  installer_ip=192.168.2.35
  mkdir -p /tmp/opencode
  git ls-files -z -- . ':!secrets/' |
    flock -x "/tmp/opencode/remote-$installer_ip" \
      rsync -a --no-owner --no-group --from0 --files-from=- --ignore-missing-args --exclude=/secrets/ \
        ./ "root@$installer_ip:/tmp/install/nixos-config/"
)
```

传输成功后，在安装器中为这个新目录建立本地索引。此时尚未放入 secrets：

```sh
cd /tmp/install/nixos-config
git init
git add -- . ':!secrets/'
git status --short
```

准备 OpenClaw secrets。不要把 secret 提交进 Git；安装后它们应位于：

```text
~/nixos-config/secrets/opencode/minimax.key
~/nixos-config/secrets/openclaw/gateway-token
```

## 5. 在现有分区上安装或恢复

### 5.1 仅限已确认清盘的首次安装

**恢复已有系统时直接跳到 5.2。** 只有确认备份可恢复且允许擦除原 Debian `/boot`
和 `/` 后，才在安装器中执行下列步骤。它们只对已核对的两个 Linux 分区创建文件系统，
不改分区表、不格式化 ESP。任何检查失败立即停止，不使用强制选项。

```sh
(
  set -eu
  test "$(readlink -e /dev/disk/by-id/nvme-APPLE_SSD_AP0512Q_0ba0161281e0d808)" = /dev/nvme0n1
  test "$(readlink -e "$esp")" = /dev/nvme0n1p5
  test "$(blkid -s UUID -o value "$esp")" = 30E1-58BA
  test "$(readlink -e "$bootfs")" = /dev/nvme0n1p6
  test "$(readlink -e "$rootfs")" = /dev/nvme0n1p7
  for part in "$bootfs" "$rootfs"; do
    mounts=$(lsblk -nr -o MOUNTPOINTS "$part")
    test -z "$mounts"
  done
  printf '擦除 p6 和 p7 的全部数据？输入 ERASE-P6-P7 确认：'
  read -r confirm
  test "$confirm" = ERASE-P6-P7
  mkfs.ext4 -L nixos-boot "$bootfs"
  mkfs.ext4 -L nixos "$rootfs"
)
```

### 5.2 仅挂载（首次安装及恢复共用）

```sh
(
  set -eu
  mount -t ext4 "$rootfs" /mnt
  mkdir -p /mnt/boot
  mount -t ext4 "$bootfs" /mnt/boot
  mkdir -p /mnt/boot/efi
  mount -t vfat "$esp" /mnt/boot/efi
  for point in /mnt /mnt/boot /mnt/boot/efi; do findmnt -M "$point"; done
)
```

核对三个挂载点，确认 ESP 保留原有 Asahi 固件。挂载失败或仍有旧 Debian 文件时不要继续安装。

## 6. 安装配置仓库到目标 root

**仅限首次安装**：从这里到第 7 节均在安装器的 root shell 中操作。目标仓库必须
不存在。恢复或重跑时保留已有仓库和运行状态，先核对差异，按需更新个别文件；
不要执行删除式同步，也不要递归更改整个旧家目录的属主。

```sh
(
  set -eu
  TARGET_REPO=/mnt/home/chen/nixos-config
  findmnt -M /mnt -S "$rootfs" >/dev/null
  findmnt -M /mnt/boot -S "$bootfs" >/dev/null
  findmnt -M /mnt/boot/efi -S "$esp" >/dev/null
  test ! -e /mnt/etc/debian_version
  install -d -m 0755 /mnt/home/chen
  mkdir "$TARGET_REPO"  # 若已存在则停止，不覆盖
  rsync -a --exclude=/secrets/ /tmp/install/nixos-config/ "$TARGET_REPO/"
)
```

确认上一步成功，再从安全来源单独安装两个必需文件：

```sh
TARGET_REPO=/mnt/home/chen/nixos-config
install -d -m 0700 "$TARGET_REPO/secrets"
install -d -m 0700 "$TARGET_REPO/secrets/opencode"
install -d -m 0700 "$TARGET_REPO/secrets/openclaw"
install -m 0600 /path/to/minimax.key "$TARGET_REPO/secrets/opencode/minimax.key"
install -m 0600 /path/to/gateway-token "$TARGET_REPO/secrets/openclaw/gateway-token"
```

## 7. 安装 NixOS

启用 flakes，并安装 `ChenAsahiLinux`：

```sh
mkdir -p /etc/nix
cat >> /etc/nix/nix.conf <<'EOF'
experimental-features = nix-command flakes
accept-flake-config = true
EOF

systemctl restart systemd-timesyncd

nixos-install --flake 'git+file:///mnt/home/chen/nixos-config#ChenAsahiLinux'
```

**首次安装完成后、重启前**：从已安装系统的账户表读取 `chen` 的实际 UID/GID
（不要用安装器的同名用户，也不要沿用 Debian 的 UID 101）。只交接新建的家目录
本身和新仓库，不跟随仓库内的符号链接。任一步失败都应先排查，不要重启：

```sh
(
  set -eu
  target=/mnt/home/chen/nixos-config
  ids=$(awk -F: '$1=="chen" && $6=="/home/chen" && $3>0 && $4>0 {print $3 ":" $4}' /mnt/etc/passwd)
  test -n "$ids"
  chown -h "$ids" /mnt/home/chen
  chown -hR -P "$ids" "$target"
  for file in "$target/secrets/opencode/minimax.key" "$target/secrets/openclaw/gateway-token"; do
    test -s "$file"
    test "$(stat -c '%u:%g:%a' "$file")" = "$ids:600"
    test "$(stat -c '%u:%g:%a' "$(dirname "$file")")" = "$ids:700"
  done
)
```

旧系统保留数据迁移时，先核实旧 UID、挂载点与文件归属，只交接已确认属于 `chen`
的文件；恢复已有仓库应保留目标端独有配置。确认文件属主、权限无误后重启：

```sh
reboot
```

## 8. 首次启动验证

登录 NixOS 后检查主机和 bootloader：

```sh
hostname
for point in / /boot /boot/efi; do findmnt -M "$point"; done
bootctl status
```

检查 `chen` linger 和 OpenClaw 用户服务：

```sh
loginctl show-user chen -p Linger
sudo -u chen test -r /home/chen/nixos-config/secrets/opencode/minimax.key
sudo -u chen test -r /home/chen/nixos-config/secrets/openclaw/gateway-token
sudo -iu chen systemctl --user status openclaw-gateway
sudo -iu chen journalctl --user -u openclaw-gateway -e --no-pager
```

检查 OpenClaw 端口：

```sh
ss -ltnp | grep 18789
curl -fsS http://127.0.0.1:18789 || true
```

## 9. 后续 rebuild

首次安装完成后，常规更新在目标机上执行：

```sh
cd /home/chen/nixos-config
sudo nixos-rebuild switch --flake .#ChenAsahiLinux
```

如果 U-Boot/m1n1 或 Apple Silicon 模块更新后启动异常，优先从 systemd-boot 选择上一代；无法进入系统时，从 USB installer 启动，按第 3 节核对分区并仅执行 5.2 挂载，核对已有仓库和系统后再 `nixos-install --no-root-password --no-channel-copy --flake 'git+file:///mnt/home/chen/nixos-config#ChenAsahiLinux'`。恢复时不要重建文件系统。
