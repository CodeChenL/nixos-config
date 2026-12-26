{
  lib,
  pkgs,
  config,
  ...
}:

let
  cfg = config.o6n.openwrt;
  containerName = "o6n-openwrt";
  readDirectoryFiles = directory:
    builtins.mapAttrs (
      name: _: builtins.readFile (directory + "/${name}")
    ) (lib.filterAttrs (_: type: type == "regular") (builtins.readDir directory));

  # distrobuilder 需要 root 权限（chroot/mknod），无法在 Nix 沙盒中运行。
  # 镜像构建在 systemd 阶段完成（o6n-openwrt-ensure.service，以 root 运行）。
  # 首次构建可能需数分钟，已构建后幂等跳过，后续 switch 秒级完成。
  # 镜像配置哈希：当 image.yaml 或 distrobuilder 版本变更时自动触发重建
  imageConfigHash = builtins.hashString "sha256" (
    builtins.readFile ./openwrt-image.yaml
    + "${pkgs.distrobuilder}"
  );
  imageStampFile = "${secretDir}/.image-config-hash";

  openwrtConfigSources =
    readDirectoryFiles ./openwrt/config
    // readDirectoryFiles ./openwrt/plugins;
  # OpenClash 自定义覆写脚本（直连规则等）；UCI /etc/config/openclash 只保存插件参数，
  # 该脚本负责在生成配置时注入代理和规则。
  openclashCustomOverwrite = ./openwrt/custom/openclash_custom_overwrite.sh;
  openwrtConfigDir = pkgs.runCommandLocal "o6n-openwrt-config" { } (
    "mkdir -p $out\n"
    + lib.concatMapStringsSep "\n" (name: ''
      cat > "$out/${name}" <<'EOF'
      ${openwrtConfigSources.${name}}EOF
    '') (builtins.attrNames openwrtConfigSources)
  );
  secretDir = "/var/lib/o6n-openwrt";
  secretSourceFile = "${config.users.users.chen.home}/nixos-config/secrets/o6n-openwrt.env";
  legacySecretSourceFile = "/etc/nixos/secrets/o6n-openwrt.env";
  secretFile = "${secretDir}/secrets.env";
  openwrtConfigFiles = builtins.attrNames openwrtConfigSources;
  managedConfigManifest = pkgs.writeText "o6n-openwrt-managed-config-files" ''
    ${lib.concatStringsSep "\n" openwrtConfigFiles}
  '';
  pushConfigCommands = lib.concatMapStringsSep "\n" (
    name:
    let
      target = "${containerName}/etc/config/.${name}.o6n-new";
    in
    "incus file push \"$render_dir/${name}\" ${lib.escapeShellArg target}"
  ) openwrtConfigFiles;
  renderOpenWrtConfig = pkgs.writeText "o6n-openwrt-render-config.py" ''
    import base64
    import os
    import re
    import stat
    import sys
    from pathlib import Path

    source_dir = Path(sys.argv[1])
    output_dir = Path(sys.argv[2])
    secret_file = Path(sys.argv[3])
    placeholder = re.compile(r"@@OWRT_SECRET:([A-Z0-9_]+)@@")

    templates = {
        path.name: path.read_text(errors="surrogateescape")
        for path in source_dir.iterdir()
        if path.is_file()
    }
    required = sorted({
        name
        for content in templates.values()
        for name in placeholder.findall(content)
    })

    secrets = {}
    if required:
        if not secret_file.exists():
            print(f"Missing OpenWrt secrets file: {secret_file}", file=sys.stderr)
            print("Required secret keys: " + ", ".join(required), file=sys.stderr)
            sys.exit(1)

        metadata = secret_file.lstat()
        if not stat.S_ISREG(metadata.st_mode):
            raise SystemExit(f"OpenWrt secrets must be a regular file: {secret_file}")
        mode = stat.S_IMODE(metadata.st_mode)
        if mode & 0o077:
            print(f"OpenWrt secrets file must not be readable by group/others: {secret_file}", file=sys.stderr)
            print("Fix with: chmod 600 " + str(secret_file), file=sys.stderr)
            sys.exit(1)

        snapshot = secret_file.read_bytes()
        for line_number, raw in enumerate(snapshot.decode(errors="surrogateescape").splitlines(), 1):
            line = raw.strip()
            if not line or line.startswith("#"):
                continue
            if "=" not in line:
                print(f"Invalid OpenWrt secret line {line_number}: expected NAME=value", file=sys.stderr)
                sys.exit(1)
            key, value = line.split("=", 1)
            key = key.strip()
            if not re.fullmatch(r"[A-Z0-9_]+", key):
                print(f"Invalid OpenWrt secret name at line {line_number}: {key}", file=sys.stderr)
                sys.exit(1)
            if value.startswith("base64:"):
                value = base64.b64decode(value[len("base64:"):]).decode()
            secrets[key] = value

    missing = [name for name in required if not secrets.get(name)]
    if missing:
        print("Missing OpenWrt secret keys: " + ", ".join(missing), file=sys.stderr)
        sys.exit(1)

    # Both LuCI and root use this value. Reject truncated records before
    # pushing any part of the configuration to the container.
    root_hash = secrets.get("RPCD_ROOT_PASSWORD_HASH", "")
    if not re.fullmatch(r"\$6\$(?:rounds=[1-9][0-9]{3,8}\$)?[./0-9A-Za-z]{1,16}\$[./0-9A-Za-z]{86}", root_hash):
        raise SystemExit("RPCD_ROOT_PASSWORD_HASH must be a complete SHA-512 crypt record")

    output_dir.mkdir(parents=True, exist_ok=True)
    os.chmod(output_dir, 0o700)
    if required:
        (output_dir / ".secrets.env").write_bytes(snapshot)

    for name, content in templates.items():
        rendered = placeholder.sub(lambda match: secrets[match.group(1)], content)
        if name == "rpcd" and re.findall(r"(?m)^\s*option\s+password\s+'([^']+)'[ \t]*$", rendered) != [root_hash]:
            raise SystemExit("Expected exactly one managed rpcd password")
        unresolved = sorted(set(placeholder.findall(rendered)))
        if unresolved:
            print(f"Unresolved OpenWrt placeholders in {name}: " + ", ".join(unresolved), file=sys.stderr)
            sys.exit(1)
        target = output_dir / name
        target.write_text(rendered, errors="surrogateescape")
        os.chmod(target, 0o600)
  '';

  applyScript = pkgs.writeText "o6n-openwrt-apply.sh" ''
    set -eu
    old=/etc/o6n-managed-config-files
    new=/etc/.o6n-managed-config-files.o6n-new
    pending=/etc/o6n-openwrt-pending
    openclash_marker=/tmp/o6n-openclash-overwrite.ok
    openclash_quick_start=/tmp/openclash.change
    cron_state=/etc/o6n-managed-cron
    cron_live=/etc/crontabs/root
    cron_begin='# BEGIN O6N MANAGED CRON'
    cron_end='# END O6N MANAGED CRON'

    command -v cmp >/dev/null || { echo "OpenWrt requires cmp for reconciliation" >&2; exit 1; }
    is_pending() {
      [ -f "$pending/$1" ]
    }
    mark_pending() {
      mkdir -p "$pending"
      chmod 0700 "$pending"
      : > "$pending/$1"
    }
    clear_pending() {
      rm -f "$pending/$1"
    }
    get_openclash_enable() {
      if value="$(uci -q get openclash.config.enable 2>/dev/null)"; then
        printf '%s\n' "$value"
      else
        printf '0\n'
      fi
    }
    invalidate_openclash_quick_start() {
      rm -f "$openclash_quick_start" "$openclash_marker"
    }
    mark_openclash_restart() {
      if [ "$openclash_was_running" -eq 1 ]; then
        mark_pending openclash
      fi
    }
    restart_pending_service() {
      if is_pending "$1"; then
        if [ -x "/etc/init.d/$1" ]; then
          "/etc/init.d/$1" restart
        else
          echo "WARNING: /etc/init.d/$1 is absent; skipping reload for unmanaged package" >&2
        fi
        clear_pending "$1"
      fi
    }
    note_change() {
      case "$1" in
        network) mark_pending network; mark_pending firewall ;;
        firewall) mark_pending firewall ;;
        dhcp) mark_pending dnsmasq; mark_pending odhcpd ;;
        root) mark_pending cron; return ;;
        openclash)
          invalidate_openclash_quick_start
          mark_openclash_restart
          return
          ;;
        luci) return 0 ;;
        dropbear|rpcd|system|uhttpd|ttyd) mark_pending "$1"; return ;;
        upnpd) mark_pending miniupnpd; return ;;
        natfrp) mark_pending natfrp; return ;;
        *) return 0 ;;
      esac
      mark_openclash_restart
    }
    activate_file() {
      # The staging file is adjacent to its destination for atomic rename.
      if [ -f "$2" ] && cmp -s "$1" "$2"; then
        rm -f "$1"
        chmod "$3" "$2"
      else
        note_change "$4"
        chmod "$3" "$1"
        mv -f "$1" "$2"
      fi
    }
    rebuild_managed_cron() {
      mkdir -p /etc/crontabs
      cron_tmp="$(mktemp /etc/crontabs/.o6n-root.XXXXXX)"
      if [ -f "$cron_live" ]; then
        if grep -qF "$cron_begin" "$cron_live"; then
          awk -v begin="$cron_begin" -v end="$cron_end" '
            $0 == begin { skip = 1; next }
            $0 == end { skip = 0; next }
            !skip { print }
          ' "$cron_live" > "$cron_tmp"
        elif [ -f "$cron_state" ]; then
          awk '
            FILENAME == ARGV[1] { managed[$0]++; next }
            {
              if (managed[$0] > 0) {
                managed[$0]--
                next
              }
              print
            }
          ' "$cron_state" "$cron_live" > "$cron_tmp"
        else
          cat "$cron_live" > "$cron_tmp"
        fi
      fi
      if [ -f /etc/config/root ]; then
        {
          printf '%s\n' "$cron_begin"
          awk '{ print }' /etc/config/root
          printf '%s\n' "$cron_end"
        } >> "$cron_tmp"
      fi
      if [ -s "$cron_tmp" ]; then
        if [ -f "$cron_live" ] && cmp -s "$cron_tmp" "$cron_live"; then
          rm -f "$cron_tmp"
          chmod 0600 "$cron_live"
        else
          mark_pending cron
          chmod 0600 "$cron_tmp"
          mv -f "$cron_tmp" "$cron_live"
        fi
      else
        if [ -f "$cron_live" ]; then
          mark_pending cron
        fi
        rm -f "$cron_tmp" "$cron_live"
      fi
    }
    update_cron_state() {
      if [ -f /etc/config/root ]; then
        cp /etc/config/root "$cron_state.o6n-new"
        chmod 0600 "$cron_state.o6n-new"
        if [ -f "$cron_state" ] && cmp -s "$cron_state.o6n-new" "$cron_state"; then
          rm -f "$cron_state.o6n-new"
        else
          mv -f "$cron_state.o6n-new" "$cron_state"
        fi
      else
        rm -f "$cron_state"
      fi
    }

    # Validate every staged input before changing live configuration.
    while IFS= read -r name; do
      [ -n "$name" ] || continue
      case "$name" in *[!A-Za-z0-9_.-]*) exit 1 ;; esac
      [ -f "/etc/config/.$name.o6n-new" ]
    done < "$new"
    [ -f /etc/openclash/custom/.openclash_custom_overwrite.sh.o6n-new ]

    # Capture desired-state transitions and runtime state before replacing UCI.
    openclash_was_enabled="$(get_openclash_enable)"
    openclash_was_running=0
    if [ -x /etc/init.d/openclash ] && /etc/init.d/openclash running >/dev/null 2>&1; then
      openclash_was_running=1
    fi

    # Bootstrap legacy cron removal state before the old managed input is replaced.
    if [ ! -f "$cron_state" ] && [ -f /etc/config/root ]; then
      cp /etc/config/root "$cron_state.o6n-new"
      chmod 0600 "$cron_state.o6n-new"
      mv -f "$cron_state.o6n-new" "$cron_state"
    fi

    if [ -f "$old" ]; then
      while IFS= read -r name; do
        [ -n "$name" ] || continue
        case "$name" in *[!A-Za-z0-9_.-]*) exit 1 ;; esac
        if ! grep -qxF "$name" "$new"; then
          note_change "$name"
          rm -f "/etc/config/$name"
        fi
      done < "$old"
    fi

    # Stage beside each target so mv is an atomic rename, including on OpenWrt.
    while IFS= read -r name; do
      [ -n "$name" ] || continue
      activate_file "/etc/config/.$name.o6n-new" "/etc/config/$name" 0600 "$name"
    done < "$new"
    activate_file /etc/openclash/custom/.openclash_custom_overwrite.sh.o6n-new \
      /etc/openclash/custom/openclash_custom_overwrite.sh 0755 openclash

    openclash_enabled="$(get_openclash_enable)"
    if [ "$openclash_was_enabled" != 1 ] && [ "$openclash_enabled" = 1 ]; then
      # Explicit enable, including the first enabled configuration, may start OpenClash.
      mark_pending openclash
    fi
    if [ "$openclash_enabled" != 1 ] && {
      [ "$openclash_was_enabled" = 1 ] || [ "$openclash_was_running" = 1 ] || is_pending openclash
    }; then
      mark_pending openclash-stop
    fi

    restart_pending_service network
    restart_pending_service firewall
    restart_pending_service dnsmasq
    restart_pending_service odhcpd
    restart_pending_service dropbear
    restart_pending_service rpcd
    restart_pending_service system
    restart_pending_service uhttpd
    restart_pending_service ttyd
    restart_pending_service miniupnpd
    restart_pending_service natfrp

    rebuild_managed_cron
    if is_pending cron; then
      /etc/init.d/cron restart
      clear_pending cron
    fi
    update_cron_state

    if [ "$openclash_enabled" = 1 ]; then
      clear_pending openclash-stop
    fi
    if is_pending openclash-stop; then
      [ -x /etc/init.d/openclash ] || { echo "Cannot stop OpenClash: init script is absent" >&2; exit 1; }
      /etc/init.d/openclash stop
      attempt=0
      while /etc/init.d/openclash running >/dev/null 2>&1; do
        attempt=$((attempt + 1))
        if [ "$attempt" -ge 10 ]; then
          echo "OpenClash is still running after stop" >&2
          exit 1
        fi
        sleep 1
      done
      rm -f "$openclash_marker"
      clear_pending openclash
      clear_pending openclash-stop
    fi

    if is_pending openclash; then
      if [ "$openclash_enabled" = 1 ]; then
        invalidate_openclash_quick_start
        if [ "$openclash_was_running" -eq 1 ]; then
          /etc/init.d/openclash restart
        else
          /etc/init.d/openclash start
        fi
        attempt=0
        until /etc/init.d/openclash running >/dev/null 2>&1; do
          attempt=$((attempt + 1))
          if [ "$attempt" -ge 10 ]; then
            echo "OpenClash did not return to running state after start/restart" >&2
            exit 1
          fi
          sleep 1
        done
        [ -s "$openclash_marker" ] || {
          echo "OpenClash is running without a successful custom overwrite marker" >&2
          exit 1
        }
      fi
      clear_pending openclash
    fi

    activate_file "$new" "$old" 0600 manifest
  '';

  setRootPasswordScript = pkgs.writeText "o6n-openwrt-set-root-password.sh" ''
    set -eu
    tmp="$(mktemp /etc/.o6n-shadow.XXXXXX)"
    trap 'rm -f "$tmp"' EXIT
    # awk reads the root-only UCI file itself: the hash appears neither in
    # argv nor in the environment of any host or container process.
    awk -F: -v OFS=: '
      BEGIN {
        quote = sprintf("%c", 39)
        while ((getline line < "/etc/config/rpcd") > 0) {
          if (line ~ /^[[:space:]]*option[[:space:]]+password[[:space:]]/) {
            start_quote = index(line, quote)
            if (start_quote > 0) {
              line = substr(line, start_quote + 1)
              end_quote = index(line, quote)
              if (end_quote > 0) {
                hash = substr(line, 1, end_quote - 1)
                break
              }
            }
          }
        }
        close("/etc/config/rpcd")
        n = split(hash, fields, /[$]/)
        if (fields[1] != "" || fields[2] != "6" ||
            !(n == 4 || (n == 5 && fields[3] ~ /^rounds=[1-9][0-9]+$/ &&
                         length(fields[3]) >= 11 && length(fields[3]) <= 16)) ||
            fields[n-1] !~ /^[.\/0-9A-Za-z]+$/ || length(fields[n-1]) > 16 ||
            fields[n] !~ /^[.\/0-9A-Za-z]+$/ || length(fields[n]) != 86) {
          print "Refusing to set root password from an invalid SHA-512 crypt record" > "/dev/stderr"
          exit 1
        }
      }
      $1 == "root" {
        $2 = hash
        found = 1
      }
      { print }
      END {
        if (!found) {
          exit 1
        }
      }
    ' /etc/shadow > "$tmp"
    chmod 0600 "$tmp"
    mv -f "$tmp" /etc/shadow
    trap - EXIT
  '';

  ensureOpenWrt = pkgs.writeShellApplication {
    name = "o6n-openwrt-ensure";
    runtimeInputs = with pkgs; [
      coreutils
      distrobuilder
      gnugrep
      gnused
      gzip
      incus
      squashfsTools
      xz
    ];
    text = ''
      set -eu
      export LC_ALL=C
      PATH="$PATH:${pkgs.xz}/bin:${pkgs.gzip}/bin"

      install -d -m 0700 ${secretDir}

      incus_cfg=/root/.config/incus/config.yml
      if [ -f "$incus_cfg" ] && [ ! -s "$incus_cfg" ]; then
        rm -f "$incus_cfg"
      fi

      need_rebuild=0
      if ! incus image list --format csv | grep -q "openwrt-custom"; then
        need_rebuild=1
      elif [ ! -f ${imageStampFile} ] || [ "$(cat ${imageStampFile})" != "${imageConfigHash}" ]; then
        echo "Image configuration changed, rebuilding..." >&2
        need_rebuild=1
      fi

      if [ "$need_rebuild" = 1 ]; then
        echo "Building openwrt-custom image (this may take several minutes)..." >&2
        TMP=$(mktemp -d)
        # shellcheck disable=SC2064
        trap "rm -rf $TMP" EXIT
        sed 's/armsr-armv8/aarch64/' ${./openwrt-image.yaml} > "$TMP/o6n-image.yaml"
        distrobuilder build-incus "$TMP/o6n-image.yaml" "$TMP/image" \
          --sources-dir "$TMP/sources" --cache-dir "$TMP/cache"
        # --reuse imports first, then replaces the old alias; a failed build or
        # import leaves the previous image available for retry and recovery.
        incus image import "$TMP/image/incus.tar.xz" "$TMP/image/rootfs.squashfs" \
          --alias openwrt-custom --reuse
        printf '%s\n' "${imageConfigHash}" > ${imageStampFile}.o6n-new
        mv -f ${imageStampFile}.o6n-new ${imageStampFile}
        echo "Image imported as openwrt-custom" >&2
      fi

      if ! incus info ${containerName} >/dev/null 2>&1; then
        incus launch openwrt-custom ${containerName} --profile o6n-openwrt
      fi
      target_fingerprint="$(incus image info openwrt-custom | sed -n 's/^Fingerprint: //p')"
      case "$target_fingerprint" in
        ""|*[!0-9a-f]*) target_fingerprint= ;;
      esac
      if [ "''${#target_fingerprint}" -ne 64 ]; then
        echo "WARNING: cannot determine the openwrt-custom fingerprint; existing container image drift is not applied" >&2
      else
        base_fingerprint=
        if value="$(incus config get ${containerName} volatile.base_image 2>/dev/null)"; then
          base_fingerprint="$value"
        fi
        if [ "$base_fingerprint" != "$target_fingerprint" ]; then
          cat >&2 <<EOF
WARNING: ${containerName} uses base image ''${base_fingerprint:-unknown}, but openwrt-custom is $target_fingerprint.
WARNING: The imported image is NOT applied to the existing stateful container.
WARNING: Keeping the old container; normal configuration reconciliation will continue.
WARNING: Migrate explicitly during a maintenance window as documented in openwrt/README.md.
EOF
        fi
      fi

      incus config set ${containerName} boot.autostart true

      if ! incus info ${containerName} | grep -q '^Status: RUNNING$'; then
        incus start ${containerName}
      fi
      incus info ${containerName} | grep -q '^Status: RUNNING$'
    '';
  };
  reconcileOpenWrt = pkgs.writeShellApplication {
    name = "o6n-openwrt-reconcile";
    runtimeInputs = with pkgs; [
      coreutils
      incus
      python3
    ];
    text = ''
      set -eu
      umask 077

      render_dir="$(mktemp -d /run/o6n-openwrt-rendered.XXXXXX)"
      cleanup() {
        rm -rf "$render_dir"
      }
      trap cleanup EXIT

      secret_input=${secretFile}
      if [ -e ${secretSourceFile} ] || [ -L ${secretSourceFile} ]; then
        secret_input=${secretSourceFile}
      elif [ -e ${legacySecretSourceFile} ] || [ -L ${legacySecretSourceFile} ]; then
        # Upgrade compatibility for the previous absolute location.
        secret_input=${legacySecretSourceFile}
      else
        echo "No OpenWrt secret source found; using the last validated runtime copy" >&2
      fi

      python3 ${renderOpenWrtConfig} ${openwrtConfigDir} "$render_dir" "$secret_input"

      # Requires/After 已完成 ensure；同一次 switch 只检查一次镜像和容器。
      incus file push ${applyScript} ${containerName}/tmp/o6n-apply.sh
      incus file push ${setRootPasswordScript} ${containerName}/tmp/o6n-set-root-password.sh
      incus file push ${managedConfigManifest} ${containerName}/etc/.o6n-managed-config-files.o6n-new

      ${pushConfigCommands}

      incus exec ${containerName} -- mkdir -p /etc/openclash/custom
      incus file push ${openclashCustomOverwrite} \
        ${containerName}/etc/openclash/custom/.openclash_custom_overwrite.sh.o6n-new

      incus exec ${containerName} -- sh /tmp/o6n-apply.sh
      incus exec ${containerName} -- sh /tmp/o6n-set-root-password.sh

      # 只保存实际渲染且成功下发的快照，不二次读取可能已经变动的源。
      if [ "$secret_input" != ${secretFile} ] && [ -f "$render_dir/.secrets.env" ]; then
        install -m 0600 "$render_dir/.secrets.env" ${secretFile}.o6n-new
        mv -f ${secretFile}.o6n-new ${secretFile}
      fi
    '';
  };
in
{
  virtualisation.incus = {
    enable = true;
    preseed = {
      storage_pools = [
        {
          name = "o6n-openwrt";
          driver = "dir";
        }
      ];
      networks = [ ];
      profiles = [
        {
          name = "o6n-openwrt";
          config = {
            "security.privileged" = "true";
            "raw.lxc" = "lxc.cap.drop=";
          };
          devices = {
            root = {
              type = "disk";
              path = "/";
              pool = "o6n-openwrt";
            };
            ppp = {
              type = "unix-char";
              path = "/dev/ppp";
            };
          }
          // {
            eth0 = {
              type = "nic";
              name = "eth0";
              nictype = "bridged";
              parent = cfg.lanBridge;
            };
            eth1 = {
              type = "nic";
              name = "eth1";
              nictype = "bridged";
              parent = cfg.wanBridge;
              hwaddr = "88:c3:97:9b:92:03";
            };
          };
        }
      ];
    };
  };

  networking.nftables.enable = true;

  environment.systemPackages = [
    ensureOpenWrt
    reconcileOpenWrt
  ];

  systemd.tmpfiles.rules = [
    "d ${secretDir} 0700 root root -"
  ];

  systemd.services.o6n-openwrt-ensure = {
    description = "Ensure the O6N OpenWrt Incus container exists";
    wantedBy = [ "multi-user.target" ];
    after = [
      "incus.service"
      "incus-preseed.service"
      "network-online.target"
    ];
    wants = [
      "incus-preseed.service"
      "network-online.target"
    ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${ensureOpenWrt}/bin/o6n-openwrt-ensure";
      RemainAfterExit = false;
      TimeoutStartSec = 900;
    };
  };

  systemd.services.o6n-openwrt-reconcile = {
    description = "Replay Nix-owned OpenWrt UCI settings into the O6N container";
    wantedBy = [ "multi-user.target" ];
    after = [ "o6n-openwrt-ensure.service" ];
    requires = [ "o6n-openwrt-ensure.service" ];
    restartTriggers = [
      openwrtConfigDir
      openclashCustomOverwrite
    ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${reconcileOpenWrt}/bin/o6n-openwrt-reconcile";
      UMask = "0077";
      RemainAfterExit = false;
    };
  };
}
