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
      ../apps/radxa_linkr_debugger/tests/model_host/test_linkr_debugger_http_net.c'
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

  codexPackage = inputs.llm-agents.packages.${prev.stdenv.hostPlatform.system}.codex;
  # Codex client normalization: keep tool output adjacent to its call before
  # sending Responses requests, so strict providers tolerate hook-generated
  # developer messages in the same turn.
  codexPatchedSource = final.applyPatches {
    src = codexPackage.src;
    patches = [
      ./pkgs/codex-client-normalize-order.patch
      ./pkgs/codex-auth-status-openai.patch
    ];
  };
  codexPatched = codexPackage.override {
    srcOverride = codexPatchedSource;
    sourceRoot = "${codexPatchedSource.name}/codex-rs";
  };
in
{
  # opencode 不再用稳定通道 bun 重编译：nixpkgs PR #564101（rev 6774f7bc 起）
  # 已带 splitting:false 补丁规避 bun 1.4.x 编译产物启动崩溃（a.name TypeError）。
  unstable = import inputs.nixpkgs-unstable {
    system = prev.stdenv.hostPlatform.system;
    config = { allowUnfree = true; };
  };
  master = import inputs.nixpkgs-master {
    system = prev.stdenv.hostPlatform.system;
    config = {
      allowUnfree = true;
      permittedInsecurePackages = prev.config.permittedInsecurePackages or [ ];
    };
  };
  llm-agents = inputs.llm-agents.packages.${prev.stdenv.hostPlatform.system} // { codex = codexPatched; };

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
  codegraphcontext = final.callPackage ./pkgs/codegraphcontext {
    # 用 python313 套件：unstable 默认 3.14 会让 kuzu 0.11.3 源码构建失败
    # （上游已归档、无 3.14 支持），而 CGC 又要求 mcp>=2.2（stable 只有 1.26）
    python3Packages = final.unstable.python313Packages;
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
    postBuild = ''
      for desktop in $out/share/applications/*.desktop; do
        [ -e "$desktop" ] || continue
        if [ -L "$desktop" ]; then
          cp --remove-destination "$(readlink -f "$desktop")" "$desktop"
        fi
        substituteInPlace "$desktop" \
          --replace-fail "Exec=${prev.wpsoffice-cn}/bin/" "Exec=${final.coreutils}/bin/env QT_IM_MODULE=fcitx ${prev.wpsoffice-cn}/bin/"
      done

      ! grep -R "^Exec=${prev.wpsoffice-cn}/bin" "$out/share/applications"
    '';
  };

  codex-desktop-api-key = import ./pkgs/codex-desktop-api-key { inherit inputs final prev; };
  freedownloadmanager = import ./pkgs/freedownloadmanager { inherit inputs final prev; };
  ghidra-mcp-bridge = if ghidraMcpPackages != null then ghidraMcpPackages.bridge else null;
  ghidra-mcp-extension = if ghidraMcpPackages != null then ghidraMcpPackages.extension else null;
  ghidra-with-mcp = if ghidraMcpPackages != null then ghidraMcpPackages.ghidraWithExtension else null;
  inherit konnect konnect-addon kicad rea;
  llama-cpp-full = import ./pkgs/llama-cpp-full { inherit inputs final prev; };
  natfrp-service = import ./pkgs/natfrp-service { inherit inputs final prev; };
  pgyvisitor = import ./pkgs/pgyvisitor { inherit inputs final prev; };
  radxa-linkr-debuggerctl = radxaLinkrDebuggerCtl;
  rustty = inputs.rustty.packages.${prev.stdenv.hostPlatform.system}.rustty;
  sub2api = import ./pkgs/sub2api { inherit inputs final prev; };
  linkr-now-skill = linkrNowSkill;
  linkr-skills = linkrSkills;
  kiro-rs = import ./pkgs/kiro-rs { inherit inputs final prev; };
  mixed-proxy-rs = import ./pkgs/mixed-proxy-rs { inherit inputs final prev; };
  opencode-mem = import ./pkgs/opencode-mem { inherit inputs final prev; };
  opencode-approval = import ./pkgs/opencode-approval { inherit prev; };
  opencode-v2 = import ./pkgs/opencode-v2 { inherit prev; };
  oh-my-opencode-slim = import ./pkgs/oh-my-opencode-slim { inherit inputs final prev; };
  zeron = import ./pkgs/zeron { inherit inputs final prev; };
}
