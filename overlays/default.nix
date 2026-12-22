# 自定义 Overlay：注入 unstable / master / NUR 通道包
#
# 约定：
#   - pkgs/<name>/default.nix: 直接返回包或包函数
#   - 子目录其他文件（patch、lock 等）放在 pkgs/<name>/ 内
#   - kernel/、cix-* 等独立 overlay 子目录继续保留为 callPackage
#   - 包需要在最终 attrset 中显式列出

inputs: final: prev:
let
  # 上游 nix/package.nix 的 fileset 漏了 apps/ 下的 HIL 测试 fixture，
  # 导致 cmd-ng 的 include_str! 在 checkPhase 编译失败。复制源码后补进 fileset；
  # 上游修复后可删除这里的 patch 步骤。
  radxaLinkrDebuggerSrc = prev.runCommand "agent-debugboard-src-patched" { } ''
    cp -a ${inputs.radxa-linkr-debugger} $out
    chmod -R u+w "$out"
    substituteInPlace "$out/nix/package.nix" \
      --replace-fail '      ../cmd-ng' '      ../cmd-ng
      ../apps/radxa_linkr_debugger/tests/model_host/test_linkr_debugger_http_net.c' \
      --replace-fail ', wasm-bindgen-cli_0_2_121' ', wasm-bindgen-cli_0_2_121
, aws-lc' \
      --replace-fail '    buildInputs = [
      cacert
      gtk3
      udev
    ];' '    buildInputs = [
      aws-lc
      cacert
      gtk3
      udev
    ];' \
      --replace-fail '    buildInputs = [
      cacert
      udev
    ];' '    buildInputs = [
      aws-lc
      cacert
      udev
    ];'
  '';

  radxaLinkrDebuggerCtl = prev.callPackage "${radxaLinkrDebuggerSrc}/nix/package.nix" { };

  linkrNowSkill = prev.callPackage ./pkgs/linkr-now-skill { };

  linkrSkills = prev.callPackage ./pkgs/linkr-skills { };

  konnect =
    if prev.stdenv.hostPlatform.system == "x86_64-linux"
    then import ./pkgs/konnect { inherit inputs final prev; }
    else null;

  rea = import ./pkgs/rea {
    inherit final prev;
    ghidra =
      if prev.stdenv.hostPlatform.system == "x86_64-linux"
      then final.unstable.ghidra
      else null;
  };

  ghidraMcpPackages =
    if prev.stdenv.hostPlatform.system == "x86_64-linux"
    then import ./pkgs/ghidra-mcp { inherit inputs final prev; }
    else null;

  konnect-addon =
    if prev.stdenv.hostPlatform.system == "x86_64-linux"
    then prev.kicad.callPackage ./pkgs/konnect-addon { inherit konnect; }
    else null;

  kicad =
    if konnect-addon != null
    then prev.kicad.override { addons = [ konnect-addon ]; }
    else prev.kicad;

  llmAgents = inputs.llm-agents.packages.${prev.stdenv.hostPlatform.system};
  dsh = import ./pkgs/dsh { upstream = llmAgents.dsh; };

  claude-skills = final.runCommand "claude-skills" { } ''
    mkdir -p "$out"
    cp -r ${../skills}/. "$out/"

    packaged_skill="${radxaLinkrDebuggerCtl}/share/radxa-linkr-debugger/skills/radxa-linkr-debugger"
    if [ -e "$packaged_skill" ]; then
      ln -s "$packaged_skill" "$out/radxa-linkr-debugger"
    else
      echo "error: packaged radxa-linkr-debugger skill not found at $packaged_skill" >&2
      exit 1
    fi
    packaged_linkr="${linkrNowSkill}/share/linkr-now-skill/skills/linkr-now-skill"
    if [ -e "$packaged_linkr" ]; then
      ln -s "$packaged_linkr" "$out/linkr-now-skill"
    else
      echo "error: packaged linkr-now-skill not found at $packaged_linkr" >&2
      exit 1
    fi
    packaged_control="${linkrSkills}/share/linkr-skills/skills/linkr-skills"
    if [ -e "$packaged_control" ]; then
      ln -s "$packaged_control" "$out/linkr-skills"
    else
      echo "error: packaged linkr-skills not found at $packaged_control" >&2
      exit 1
    fi
    ${final.lib.optionalString (konnect != null) ''
      cp -r "${konnect}/share/agents/skills/." "$out/"
    ''}
    cp -r ${final.rea.skills}/. "$out/"
  '';

  ngrLibraries = final.lib.unique (with final; [
    stdenv.cc.cc.lib
    libGL
    libGLU
    libgbm
    mesa
    vulkan-loader
    wayland
    glib
    nss
    nspr
    dbus
    atk
    at-spi2-core
    cups
    libdrm
    gtk3
    pango
    cairo
    expat
    alsa-lib
    libxkbcommon
    libx11
    libxcomposite
    libxcursor
    libxdamage
    libxext
    libxfixes
    libxi
    libxrandr
    libxcb
  ]);
in
{
  # opencode 不再用稳定通道 bun 重编译：nixpkgs PR #564101（rev 6774f7bc 起）
  # 已带 splitting:false 补丁规避 bun 1.4.x 编译产物启动崩溃（a.name TypeError）。
  unstable = import inputs.nixpkgs-unstable {
    system = prev.stdenv.hostPlatform.system;
    config = { allowUnfree = true; };
    overlays = [
      (_: unstablePrev: {
        # nixpkgs 的 wechat 固定到 Wayback 20261120 快照，但该快照当前被重定向到
        # 旧版 4.1.13.26（hash 不匹配）；直接抓官方 CDN 上仍可用的同版文件。
        wechat = unstablePrev.wechat.overrideAttrs (_old: {
          src = unstablePrev.fetchurl (
            if unstablePrev.stdenv.hostPlatform.isAarch64
            then {
              url = "https://dldir1.qq.com/weixin/Universal/Linux/WeChatLinux_arm64.deb";
              hash = "sha256-ue4SukF/9ohA1XAg73AUq7I8e09MAM6AdnKxAMkLyFM=";
            }
            else {
              url = "https://dldir1.qq.com/weixin/Universal/Linux/WeChatLinux_x86_64.deb";
              hash = "sha256-1bIcbiEYaliywv1BcSpO+Q+UUnNZMaa4UA6FxbCROws=";
            }
          );
        });
      })
    ];
  };
  master = import inputs.nixpkgs-master {
    system = prev.stdenv.hostPlatform.system;
    config = {
      allowUnfree = true;
      permittedInsecurePackages = prev.config.permittedInsecurePackages or [ ];
    };
    overlays = [
      (_: masterPrev: {
        chatgpt = import ./pkgs/chatgpt { inherit masterPrev; };

        # 桌面账号接口显示 ChatGPT 登录信息，供应商仍使用自己的凭据。
        codex = masterPrev.codex.overrideAttrs (old: {
          version = "0.179.0";
          buildCommit = "def35dcf1e9d26e96d542cbe87d9db15d088cb6b";
          src = masterPrev.fetchFromGitHub {
            owner = "openai";
            repo = "codex";
            rev = "rust-v0.179.0";
            hash = "sha256-TXyJ7yfTp+hUZq0/7djwULjuhhJlfwqnyLkERGzMG1s=";
          };
          cargoHash = "sha256-eiAMnE6RaK460fMjfj/slbeb/56I/XfQ2gDLvv2NGE0=";
          patches = (old.patches or [ ]) ++ [
            ./pkgs/codex-auth-status-openai.patch
            # Models.dev 生成的代理模型仍使用 JSON function 风格的 exec。
            ./pkgs/codex-code-mode-function.patch
            # 修复 pending tool call 被 Goal/自动压缩消息插队后的 call/output 顺序。
            ./pkgs/codex-tool-output-order.patch
          ];
        });
      })
    ];
  };
  llm-agents = llmAgents // {
    inherit dsh;
  };

  nur =
    let
      baseNur = import inputs.NUR {
        pkgs = prev;
        nurpkgs = prev;
      };
      xddxddSrc = final.fetchFromGitHub {
        owner = "xddxdd";
        repo = "nur-packages";
        rev = "9f0cbc66157a3564f336712b93af8eb67d89fc31";
        hash = "sha256-m6rnRqqEbjZTvqeq8qOD5eCVxmKzFDIyuNaC/4irYBU=";
      };
      helperDeps = import (xddxddSrc + "/helpers/group.nix") {
        pkgs = final;
        lib = final.lib;
        mode = null;
        inputs = null;
      };
      fixedDingtalk = (helperDeps.createCallPackage { }) (xddxddSrc + "/pkgs/uncategorized/dingtalk") {
        inherit (helperDeps) sources;
        libICE = final.libice;
        libSM = final.libsm;
        libX11 = final.libx11;
        libxcb = final.libxcb;
        libXcomposite = final.libxcomposite;
        libXcursor = final.libxcursor;
        libXdamage = final.libxdamage;
        libXext = final.libxext;
        libXfixes = final.libxfixes;
        libXi = final.libxi;
        libXinerama = final.libxinerama;
        libXmu = final.libxmu;
        libXrandr = final.libxrandr;
        libXrender = final.libxrender;
        libXScrnSaver = final.libxscrnsaver;
        libXt = final.libxt;
        libXtst = final.libxtst;
        xcbutilimage = final.libxcb-image;
        xcbutilkeysyms = final.libxcb-keysyms;
        xcbutilrenderutil = final.libxcb-render-util;
        xcbutilwm = final.libxcb-wm;
      };
    in
    baseNur
    // {
      repos = baseNur.repos // {
        xddxdd = baseNur.repos.xddxdd // {
          dingtalk = fixedDingtalk;
        };
      };
    };

  inherit ngrLibraries claude-skills;

  # CodeGraphContext（CGC）：本地代码图谱 MCP/CLI，Kuzu 嵌入式后端
  # （打包裁剪策略见 pkgs/codegraphcontext/default.nix 注释）。
  # 整个包（含 autoPatchelfHook / stdenv.cc.cc.lib）都走 **unstable** 通道：
  # kuzu 是预编译 wheel（上游已归档、无 3.14 源码构建），只能用
  # unstable 的 python313 套件；若仍用 release-26.05 的 patchelf/gcc 去给
  # unstable 的 python 打 RPATH，两条通道的 glibc/libstdc++ 版本一旦错位，
  # 同一进程里加载 _kuzu 与其它 unstable 原生扩展就会 ABI 冲突。
  # kuzu 官方 wheel 按平台选（x86_64 / aarch64），需要宿主平台标识 → 传 final。
  codegraphcontext = final.unstable.callPackage ./pkgs/codegraphcontext {
    python3Packages = final.unstable.python313Packages;
    final = final.unstable;
  };

  gleam = prev.gleam.overrideAttrs (oldAttrs: {
    checkFlags = (oldAttrs.checkFlags or [ ]) ++ [
      "--skip=tests::escript_success_with_dependency"
    ];
  });

  applyDebianPatches = import ./apply-debian-patches.nix { inherit (final) lib; };
  linux-cix-main = final.callPackage ./linux-cix-main { };
  linuxPackages-cix-main = (final.linuxKernel.packagesFor final.linux-cix-main).extend (lfinal: lprev: {
    cix-vpu-driver = final.callPackage ./cix-vpu-driver { kernel = final.linux-cix-main; };
    cix-npu-driver = final.callPackage ./cix-npu-driver { kernel = final.linux-cix-main; };
  });
  linux-sm8250-elish = final.callPackage ./linux-sm8250-elish { };
  linuxPackages-sm8250-elish = final.linuxKernel.packagesFor final.linux-sm8250-elish;
  xiaomi-elish-firmware = final.callPackage ./xiaomi-elish-firmware { };
  cix-dsp-firmware = final.callPackage ./cix-dsp-firmware { };
  cix-vpu-firmware = final.callPackage ./cix-vpu-firmware { };
  cix-vpu-headers = final.callPackage ./cix-vpu-headers { };

  # WPS Office: 上游包已经自带匹配私有 Qt 的 fcitx platform plugin，
  # 只在桌面入口注入输入法环境，保持命令行启动行为不变。
  wpsoffice-cn = final.symlinkJoin {
    name = "wpsoffice-cn-fcitx-desktop";
    paths = [ prev.wpsoffice-cn ];
    # platforms meta 必须透传：symlinkJoin 自带的 meta 不含 platforms，下游
    # 按 lib.meta.availableOn 过滤会误判成"全平台可用"，而底层包在 aarch64
    # 上是**求值期**就抛 "Unsupported system"（home/chen/packages.nix 的包
    # 过滤依赖这个 meta，见那里的说明）。
    meta = prev.wpsoffice-cn.meta;
    postBuild = ''
      for desktop in $out/share/applications/*.desktop; do
        [ -e "$desktop" ] || continue
        if [ -L "$desktop" ]; then
          cp --remove-destination "$(readlink -f "$desktop")" "$desktop"
        fi
        # 上游 desktop 项有两种形态，都要归一化成
        # Exec=<coreutils>/bin/env QT_IM_MODULE=fcitx <store>/bin/<命令> …：
        #   1) 26.05 及以前：绝对路径  Exec=<store>/bin/et %F
        #   2) 26.11 起：裸命令      Exec=et %F（包内 bin/ 下有同名可执行）
        # 两条 -e 按顺序作用于同一行：第 1 条命中后结果以 / 开头，第 2 条不会再命中。
        sed -i -E \
          -e "s|^Exec=${prev.wpsoffice-cn}/bin/|Exec=${final.coreutils}/bin/env QT_IM_MODULE=fcitx ${prev.wpsoffice-cn}/bin/|" \
          -e "s|^Exec=([^/[:space:]][^[:space:]]*)|Exec=${final.coreutils}/bin/env QT_IM_MODULE=fcitx ${prev.wpsoffice-cn}/bin/\1|" \
          "$desktop"
      done

      # 断言（覆盖裸命令与旧绝对路径两种形态；上游若改成第三种形态会失败）：
      #   1) 至少有一条 Exec 行；
      #   2) 每条 Exec 都必须已注入 fcitx 环境；
      #   3) 注入后的命令必须在包内 bin/ 下存在（否则注入的是 wrapper 而不是真命令，
      #      例如 `Exec=env FOO=1 et %F` 会被注入成 …/bin/env 而不是 …/bin/et）。
      execs=$(grep -REh "^Exec=" "$out/share/applications" || true)
      if [ -z "$execs" ]; then
        echo "wpsoffice-cn: 没有找到任何 Exec 行" >&2
        exit 1
      fi
      prefix="Exec=${final.coreutils}/bin/env QT_IM_MODULE=fcitx ${prev.wpsoffice-cn}/bin/"
      if printf '%s\n' "$execs" | grep -vF "$prefix" | grep -q .; then
        echo "wpsoffice-cn: 存在未注入 fcitx 环境的 Exec 行" >&2
        printf '%s\n' "$execs" >&2
        exit 1
      fi
      for prog in $(printf '%s\n' "$execs" | sed -n "s|^''${prefix}||p" | awk '{print $1}' | sort -u); do
        if [ ! -x "${prev.wpsoffice-cn}/bin/$prog" ]; then
          echo "wpsoffice-cn: 注入的命令在包内 bin/ 下不存在：$prog" >&2
          exit 1
        fi
      done
    '';
  };

  antigravity-cli = import ./pkgs/antigravity-cli { inherit final prev; };
  freedownloadmanager = import ./pkgs/freedownloadmanager { inherit inputs final prev; };
  ghidra-mcp-bridge = if ghidraMcpPackages != null then ghidraMcpPackages.bridge else null;
  ghidra-mcp-extension = if ghidraMcpPackages != null then ghidraMcpPackages.extension else null;
  ghidra-with-mcp = if ghidraMcpPackages != null then ghidraMcpPackages.ghidraWithExtension else null;
  inherit konnect konnect-addon kicad rea;
  llama-cpp-full = import ./pkgs/llama-cpp-full { inherit inputs final prev; };
  natfrp-service = import ./pkgs/natfrp-service { inherit inputs final prev; };
  pgyvisitor = import ./pkgs/pgyvisitor { inherit inputs final prev; };
  radxa-linkr-debuggerctl = radxaLinkrDebuggerCtl;
  reclaude = import ./pkgs/reclaude { inherit inputs final prev; };
  rustty = inputs.rustty.packages.${prev.stdenv.hostPlatform.system}.rustty;
  sub2api = import ./pkgs/sub2api { inherit inputs final prev; };
  linkr-now-skill = linkrNowSkill;
  linkr-skills = linkrSkills;
  kiro-rs = import ./pkgs/kiro-rs { inherit inputs final prev; };
  mixed-proxy-rs = import ./pkgs/mixed-proxy-rs { inherit inputs final prev; };
  opencode-mem = import ./pkgs/opencode-mem { inherit inputs final prev; };
  opencode-antigravity-acp = import ./pkgs/opencode-antigravity-acp { inherit inputs final prev; };
  opencode-quota = import ./pkgs/opencode-quota { inherit inputs final prev; };
  opencode-approval = import ./pkgs/opencode-approval { inherit prev; };
  # OpenCode Browse（agent 侧 CLI/MCP relay）：官方只发布 linux-x64 等预编译包，
  # 非 x86_64-linux 主机置 null（home 侧按此判定是否启用）。
  opencode-browse =
    if prev.stdenv.hostPlatform.system == "x86_64-linux"
    then import ./pkgs/opencode-browse { inherit final prev; }
    else null;
  opencode-v2 = import ./pkgs/opencode-v2 { inherit inputs prev final; };
  oh-my-opencode-slim = import ./pkgs/oh-my-opencode-slim { inherit inputs final prev; };
  zeron = import ./pkgs/zeron { inherit inputs final prev; };
}
