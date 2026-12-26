# ChenRadxaOrionO6N OpenWrt 容器运行手册

这是 O6N OpenWrt 基础设施的唯一当前态 runbook。旧的 bootstrap/cutover 模式和
switch-to-custom-image.sh 已不存在；主机始终使用双桥拓扑。网络、容器、镜像和
secret 变更必须先构建、保留本地或串口控制台，再进行可回滚验证。

## 当前拓扑

    enp49s0 -> vmbr1 -> OpenWrt eth0  (LAN)
    enp1s0  -> vmbr0 -> OpenWrt eth1  (WAN/PPPoE, MAC 88:c3:97:9b:92:03)

- OpenWrt 容器：o6n-openwrt
- Incus profile / storage pool：o6n-openwrt
- 主机 LAN 地址：192.168.33.100/24，接口 vmbr1
- 主机默认网关：192.168.33.1（OpenWrt LAN）
- OpenWrt 镜像别名：openwrt-custom

相关声明：

- 主机桥和地址：../networking.nix
- Incus、镜像和 reconcile：../openwrt-container.nix
- 镜像定义：../openwrt-image.yaml
- 原生 UCI 模板：config/
- 额外托管文件：plugins/
- OpenClash 自定义覆写脚本：custom/openclash_custom_overwrite.sh

## 声明式流程

o6n-openwrt-ensure.service：

1. openwrt-image.yaml 或 distrobuilder 变化时，先完成新镜像构建和导入，再替换别名；构建或导入失败保留旧镜像。image stamp 已匹配时，普通 switch 不重复构建。
2. 对现有容器比较 `volatile.base_image` 与 openwrt-custom 的目标指纹。漂移只给出“新镜像未应用”警告，不删除或重建有状态容器，也不阻止正常配置重放。
3. 确认 o6n-openwrt 容器存在、使用 o6n-openwrt profile，并处于运行状态；真正的启动失败会使服务失败。

o6n-openwrt-reconcile.service 使用 `wantedBy=multi-user.target`、`Type=oneshot`、`RemainAfterExit=false`；每次普通 switch 都会重放，无需手工 restart：

1. 优先验证 nixos-config 内的 secret；仅主路径不存在时尝试旧绝对路径。源权限、键或 hash 非法时失败且不覆盖现役副本；容器应用成功后才原子保存本次渲染使用的快照。
2. 托管文件暂存在目标目录，按实际内容比较后原子替换；完全无变化时不重载。失败保留 pending，下一次 switch 即使内容已相同也会继续未完成的应用。
3. 重载映射为：network→network/firewall、dhcp→dnsmasq/odhcpd、dropbear/rpcd/system/uhttpd/ttyd→同名服务、upnpd→miniupnpd、natfrp→natfrp、root→cron；network/firewall/dhcp 变化还会按状态处理 OpenClash。
4. cron 使用 `# BEGIN/END O6N MANAGED CRON` 块。更新或删除 plugins/root 只移除旧托管内容，保留非托管行；旧版未加标记的完整托管文件也按已保存输入撤销。
5. OpenClash 区分显式启用、运行中重载和禁用/移除：首次或显式启用可 start；已启用但手工停止且无 pending 时保持停止；禁用或移除会 stop 并确认已停止。
6. OpenClash 变更会失效 `/tmp/openclash.change`，强制绕过 quick start。覆写成功才原子创建 `/tmp/o6n-openclash-overwrite.ok`；start/restart 后必须同时确认进程 running 和本次成功标记，否则保留 pending，不能以上游退出码或进程存在代替生成成功。
7. 同步容器 root 密码；awk 直接读取容器内 root-only UCI，hash 不进入 argv 或进程环境。关键步骤失败即返回失败。

`custom/openclash_custom_overwrite.sh` 只注入本地 `SOCKS5-Proxy`（192.168.2.4:7891）和所需 DIRECT 规则（当前直连 IP 为 47.254.93.245）。它会幂等清理旧脚本加入的 Aliyun 节点及组引用，并将旧 `Aliyun-*` provider 引用恢复为 DIRECT；现有 DIRECT 和其他可用 provider 设置不变。脚本不读取额外秘密，仅使用既有 ruby-yaml 与 BusyBox mktemp，在同目录原子替换；YAML aliases 可用，失败保留原配置并清除成功标记。

### 镜像漂移与安全迁移

导入 openwrt-custom 只更新镜像别名，不等于更新已存在容器的 rootfs。指纹漂移警告可能在每次 switch 重复出现，但不会重复构建镜像、删除旧容器或阻断正常 UCI 重放。

迁移必须在人工维护窗口进行：先创建快照并导出需要保留的状态，基于目标镜像创建替代容器，重放配置并完成 LAN、WAN、DNS、OpenClash 验证后再手工切换。不要只修改 `volatile.base_image` 冒充迁移，也不要让声明式流程自动删除旧容器。

主机上的 Natfrp 不属于 OpenWrt 容器。修改 `/home/chen/nixos-config/secrets/natfrp/`
下的 `token` 和 `remote-password` 后，正常 switch 即可。`natfrp-config-apply.service`
按输入和配置指纹判断是否需要查询 API、生成配置或重启服务；未变化时不重复查询。
API 超时或返回异常时保留旧配置。失败时检查 `journalctl -u natfrp-config-apply.service`，
修复后再次 switch，不要直接编辑 `/var/lib/natfrp/config.json`。

## Secrets

主路径位于 nixos-config，旧路径只用于升级兼容；运行时副本按需维护：

    /home/chen/nixos-config/secrets/o6n-openwrt.env
    /etc/nixos/secrets/o6n-openwrt.env          # 仅主路径不存在时回退
    /var/lib/o6n-openwrt/secrets.env           # root 所有的运行时副本

源文件必须是 owner-only（0600），且绝不能被 Git 跟踪。主路径存在但非法时不会回退到旧值。两个源路径都不存在时只使用最后一次已验证的运行时副本；副本也缺失则失败，不触碰容器配置。

首次准备和跟踪检查：

    cd /home/chen/nixos-config
    install -d -m 0700 secrets
    install -m 0600 \
      hosts/ChenRadxaOrionO6N/openwrt/o6n-openwrt.env.example \
      secrets/o6n-openwrt.env
    $EDITOR secrets/o6n-openwrt.env
    git check-ignore -v secrets/o6n-openwrt.env
    ! git ls-files --error-unmatch secrets/o6n-openwrt.env

最后一条必须因“未跟踪”而返回成功。不要对 secrets/ 执行 git add；使用下方显式 Git flake URL，禁止改用 `path` 形式，以免未跟踪 secret 被复制进 Nix store。

当前必需键：

    WAN_PPPOE_USERNAME
    WAN_PPPOE_PASSWORD
    WG_VAMRS_PRIVATE_KEY
    WG_CHEN_INTERFACE_PRIVATE_KEY
    WG_CHEN_PEER1_PRIVATE_KEY
    WG_CHEN_PEER2_PRIVATE_KEY
    OPENCLASH_DASHBOARD_PASSWORD
    OPENCLASH_SUBSCRIBE_ADDRESS
    OPENCLASH_SUBSCRIBE_INFO_URL
    RPCD_ROOT_PASSWORD_HASH

`RPCD_ROOT_PASSWORD_HASH` 同时用于 LuCI/rpcd 和容器 root，须为完整的 SHA-512 crypt
记录（`$6$` 前缀、可选 `rounds=`、1–16 位盐、86 位校验字段）。特殊内容可写成
`NAME=base64:<base64-value>`。修改 secret 后执行普通 switch 即自动重放；权限过宽、
缺少必需键或哈希截断会在推送前失败，保留现役副本。

## 安全部署

涉及 networking.nix、openwrt-container.nix、openwrt-image.yaml、config/
或 plugins/ 时，不要只保留当前 SSH 会话作为恢复路径。

1. 打开本地显示器/键盘或稳定的串口控制台。
2. 记录当前系统与容器状态，并创建容器快照：

       readlink -f /run/current-system
       sudo incus info o6n-openwrt
       snapshot=pre-nix-$(date +%Y%m%d-%H%M%S)
       sudo incus snapshot o6n-openwrt "$snapshot"
       printf '%s\n' "$snapshot"

3. 先构建，不激活：

       sudo nixos-rebuild build \
         --flake 'git+file:///home/chen/nixos-config#ChenRadxaOrionO6N'

4. 从本地/串口控制台临时激活：

       sudo nixos-rebuild test \
         --flake 'git+file:///home/chen/nixos-config#ChenRadxaOrionO6N'

5. 完成下面的主机、容器、LAN、DNS 和外网验证后，才执行 switch。

## 验证

主机与 systemd：

    systemctl is-active incus.service incus-preseed.service
    systemctl show -p Result -p ExecMainStatus \
      o6n-openwrt-ensure.service o6n-openwrt-reconcile.service
    ip -br link show vmbr0 vmbr1 enp1s0 enp49s0
    ip -br address show vmbr1
    ip route show default

容器与 OpenWrt：

    sudo incus info o6n-openwrt
    sudo incus exec o6n-openwrt -- ubus call system board
    sudo incus exec o6n-openwrt -- ip -br address
    sudo incus exec o6n-openwrt -- uci show network
    sudo incus exec o6n-openwrt -- uci show firewall
    sudo incus exec o6n-openwrt -- logread -e pppd

从 LAN 客户端验证：

    ping -c 3 192.168.33.1
    nslookup openwrt.org 192.168.33.1
    curl -I --max-time 10 https://openwrt.org/

## 故障恢复

先在本地/串口控制台保存日志；不要先删容器、profile、storage pool 或镜像：

    sudo journalctl -u o6n-openwrt-ensure.service \
      -u o6n-openwrt-reconcile.service -b --no-pager -n 300
    sudo incus info o6n-openwrt --show-log

若新 NixOS generation 导致主机网络异常：

    sudo nixos-rebuild switch --rollback

若 reconcile 失败，修复 secret 或模板后直接再次普通 switch；oneshot 不保持 active，pending 会自动重试，无需先手工 restart：

    sudo nixos-rebuild switch \
      --flake 'git+file:///home/chen/nixos-config#ChenRadxaOrionO6N'

成功的 oneshot 在下一次 switch 前显示 inactive/dead 属正常状态，应以日志中的 Result: success 和实际配置为准。

若必须恢复部署前容器快照，操作期间网络会中断，只能从本地/串口控制台执行：

    sudo incus stop o6n-openwrt
    sudo incus restore o6n-openwrt <snapshot-name>
    sudo incus start o6n-openwrt

恢复后重新执行完整验证；确认稳定后再删除旧快照。
