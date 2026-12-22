# ChenAliyun（api.nenorei.cn）

## Sub2API 升级与热重载

通过 NixOS 切换版本，不用 Web 后台覆盖只读的 Nix store。**首次从旧 unit 切到
v0.2.31 会重启服务**，请留维护窗口。之后若只改 Sub2API 包，`nixos-rebuild switch`
会先切换 `/run/current-system/sw/bin/sub2api`，再通知常驻 supervisor 启动新 worker；
新 worker 就绪后，旧 worker 默认最多用 600 秒排空在途请求。修改 unit 中的环境变量
等配置仍走重启；单独修改 `EnvironmentFile` 内容也需要重启服务才能生效。

手动轮换 worker 用 `sudo systemctl reload sub2api`。命令返回只表示已发送信号，
不表示新 worker 已就绪。后续热重载/手动 reload 前后（首次迁移重启除外）`MainPID`
应不变，日志应有 `Blue-green switch complete`，新 worker 的可执行文件应指向目标版本。

```sh
pid=$(systemctl show sub2api -p MainPID --value)
echo "supervisor=$pid target=$(readlink -f /run/current-system/sw/bin/sub2api)"
for worker in $(pgrep -P "$pid"); do sudo readlink "/proc/$worker/exe"; done
journalctl -u sub2api -n 100 --no-pager | grep -F 'Blue-green switch complete'
```

热切换只更新 worker；若需要更新 supervisor 本身，在维护窗口执行
`sudo systemctl restart sub2api`。涉及非向后兼容数据库迁移的版本，也应先在维护窗口
备份数据库并用 `systemctl restart sub2api` 切换，不依赖蓝绿热重载。

回滚到 **v0.2.31 之前**的版本必须在维护窗口完成：`ExecReload` 会先执行目标二进制的
`-graceful-check`，发现旧版本不支持时拒绝 reload 并提示手工
`sudo systemctl restart sub2api`，不会发送 SIGUSR2；legacy 版本运行期间不要手动 reload。
回滚程序版本不等于回滚数据库迁移。

## PostgreSQL 大版本迁移（17 → 18，2026-12-06 已完成一次）

`services.postgresql.dataDir` 固定为 `/var/lib/postgresql/data`，并显式钉住
`package = pkgs.postgresql_18`。升级 PG 大版本时**必须**做 `pg_upgrade`；固定目录为空
而旧集群仍在 `/var/lib/postgresql/17` 时，`preStart` 守卫会直接失败（避免静默起一个空集群）。

### 0. 迁移前只读检查（在旧集群还活着时）

```sh
sudo -u postgres psql -At -c "select version()"
for p in server_encoding data_checksums data_directory; do sudo -u postgres psql -At -c "show $p"; done
sudo -u postgres pg_controldata -D /var/lib/postgresql/17 | grep -iE "checksum|locale"
sudo -u postgres psql -At -c "select datname, datcollate, datctype from pg_database where not datistemplate"
# 记下旧 PG 的 store 路径（switch 后作 --old-bindir；旧代数被 GC 就没了）
nix-store -qR "$(readlink -f /run/current-system)" | grep -E '/postgresql-[0-9]+\.' | tee /root/pg-old-path.txt
```

### 1. 物理备份

```sh
sudo systemctl stop postgresql
sudo cp -a /var/lib/postgresql/17 /var/lib/postgresql/17.bak
sudo systemctl start postgresql
```

### 2. 部署新配置（会 initdb 一个空的新集群）

```sh
sudo nixos-rebuild switch
```

新集群的 `initdbArgs` 已钉 locale / encoding，必须与旧集群一致；**checksums 也要一致**，
否则 `pg_upgrade` 直接拒绝。注意当前配置**不再**钉 checksums（对现有集群无影响，见文末
「checksums 现状」），所以将来若重新 initdb 又要从旧集群 pg_upgrade，需临时加回
`--no-data-checksums`（PG 18 专属）或先给旧集群开 checksums。

### 3. pg_upgrade

```sh
sudo systemctl stop postgresql
PGOLD=$(head -1 /root/pg-old-path.txt)
PGNEW=$(systemctl show postgresql -p ExecStart --value | grep -oE '/nix/store/[^ ]+/bin/postgres' | head -1 | xargs dirname | xargs dirname)
cd /var/lib/postgresql
sudo -u postgres "$PGNEW/bin/pg_upgrade" \
  --old-bindir "$PGOLD/bin" --new-bindir "$PGNEW/bin" \
  --old-datadir /var/lib/postgresql/17 --new-datadir /var/lib/postgresql/data \
  --socketdir=/tmp
```

不要用 `--link`（copy 模式更安全；`--link` 会让新旧目录绑定，之后删旧目录会毁掉新集群）。
迁移完成前不要 GC 或删旧代数（旧 PG 二进制与旧 `postgresql.conf` 的 store 路径都还在旧代数里）。

### 4. 起库、校验、统计信息

```sh
sudo systemctl start postgresql
sudo -u postgres psql -At -c "select version()"
sudo -u postgres psql -At -c "select datname, pg_size_pretty(pg_database_size(datname)) from pg_database where not datistemplate order by 1"
sudo -u postgres vacuumdb --all --analyze-in-stages --missing-stats-only
sudo -u postgres vacuumdb --all --analyze-only
```

### 5. collation 版本（glibc 升级后必做）

26.11 的 glibc 是 2.44，旧库是 2.42：先 reindex 再刷新版本号，否则每次连接都有
`collation version mismatch` 告警。

```sh
for db in postgres sub2api sub2api_pre_restore template1; do
  sudo -u postgres reindexdb -d "$db"
  sudo -u postgres psql -d "$db" -c "ALTER DATABASE \"$db\" REFRESH COLLATION VERSION;"
done
```

### 6. 收尾

确认新集群数据无误后再删旧目录与备份：

```sh
sudo rm -rf /var/lib/postgresql/17 /var/lib/postgresql/17.bak
```

### 回滚

`pg_upgrade` 失败时两个集群都完好（旧目录不动）。临时回退：把配置改成
`package = pkgs.postgresql_17;` + `dataDir = "/var/lib/postgresql/17";` 再 switch
（配置里已没有 `--no-data-checksums`，无需额外清理）。

## checksums 现状

现有集群 `/var/lib/postgresql/data` 是 **checksums off**（2026-12-06 迁移时为匹配
PG 17 旧集群而建）。`initdbArgs` 只在数据目录为空、真正 initdb 时生效，所以
**删掉 `--no-data-checksums` 对现有集群没有任何影响**，可以直接 switch。

后续两个选择：

- 保持现状：将来若目录丢失，新集群按 PG 18 默认（checksums **on**）初始化；若那时还要
  从当前 checksums-off 集群做 pg_upgrade，临时加回 `--no-data-checksums`。
- 彻底统一（可选，需停库）：给现有集群离线开启 checksums，之后任何新集群/迁移都一致。

  ```sh
  sudo systemctl stop postgresql
  sudo cp -a /var/lib/postgresql/data /var/lib/postgresql/data.bak   # 务必先备份
  sudo -u postgres "$(systemctl show postgresql -p ExecStart --value \
    | grep -oE '/nix/store/[^ ]+/bin/postgres' | head -1 | xargs dirname | xargs dirname)/bin/pg_checksums" \
    -D /var/lib/postgresql/data --enable --progress
  sudo systemctl start postgresql
  ```

  要求集群干净关闭（脏集群会被拒绝），会重写整个集群；开启后 `show data_checksums` 为 `on`。

## 备注

- `systemd.tmpfiles.rules` 里的 `d /var/lib/postgresql/data 0700 postgres postgres -` 是必需的：
  `postgresql.service` 用 `ProtectSystem=strict` + `ReadWritePaths=<dataDir>`，目录不存在时
  systemd 在 NAMESPACE 阶段就失败（226），负责 initdb 的 `ExecStartPre` 根本跑不到。
- `pg_hba` 仍是 `md5`；PG 18 对 SCRAM 口令会自动用 SCRAM，后续可迁到 `scram-sha-256`。
- 本机 `services.sub2api.enable = true` 且用本地 PG（`externalDatabase` 未设），
  迁移窗口内 sub2api 不可用。
