{
  lib,
  stdenv,
  fetchurl,
  fetchFromGitHub,
  autoPatchelfHook,
  makeWrapper,
  makeDesktopItem,
  copyDesktopItems,
  dpkg,
  patchelf,
  prelink,
  cmake,
  ninja,
  pkg-config,
  alsa-lib,
  apr,
  aprutil,
  at-spi2-core,
  cairo,
  cups,
  curl,
  dbus,
  e2fsprogs,
  fontconfig,
  freetype,
  fribidi,
  gdk-pixbuf,
  glib,
  gnutls,
  graphite2,
  gtk3,
  harfbuzz,
  krb5,
  libdrm,
  libgcrypt,
  libGLU,
  libglvnd,
  libidn2,
  libinput,
  libjpeg,
  libpng,
  libpsl,
  libpulseaudio,
  libssh2,
  libthai,
  libxcrypt-legacy,
  libxkbcommon,
  mesa,
  mtdev,
  nghttp2,
  nspr,
  nss,
  opencv,
  openldap,
  pango,
  pcre2,
  pipewire,
  qt5,
  rtmpdump,
  udev,
  util-linux,
  zlib,
  libice,
  libsm,
  libx11,
  libxcb,
  libxcomposite,
  libxcursor,
  libxdamage,
  libxext,
  libxfixes,
  libxi,
  libxinerama,
  libxmu,
  libxrandr,
  libxrender,
  libxscrnsaver,
  libxt,
  libxtst,
  libxcb-image,
  libxcb-keysyms,
  libxcb-render-util,
  libxcb-wm,
  libportal,
}:
let
  # xddxdd 的钉钉包原先使用 openssl_1_1，但 nixpkgs 26.11 已移除该属性。
  # 新版钉钉 deb 自带 libssl/libcrypto 1.1 运行时，因此保留包内库，
  # 不再把 openssl_1_1 放进 buildInputs。
  dingtalk-wayland-screenshare = stdenv.mkDerivation {
    pname = "dingtalk-wayland-screenshare";
    version = "e15063310eb3251e4619345c8fad0059e8a0558a";
    src = fetchFromGitHub {
      owner = "lzl200110";
      repo = "dingtalk-wayland-screenshare";
      rev = "e15063310eb3251e4619345c8fad0059e8a0558a";
      fetchSubmodules = true;
      hash = "sha256-yCTb1gy6gzy1WzcetrRAsoG77ST1yf+zKtTD3fojKRw=";
    };

    nativeBuildInputs = [
      cmake
      ninja
      patchelf
      pkg-config
    ];

    buildInputs = [
      qt5.qtbase
      qt5.qtx11extras
      libportal
      pipewire
      opencv
      libx11
      libxcomposite
      libxdamage
      libxext
      libxfixes
      libxrandr
      libxtst
    ];

    dontWrapQtApps = true;

    installPhase = ''
      runHook preInstall
      mkdir -p $out/lib
      cp libdingtalkhook.so $out/lib/
      runHook postInstall
    '';

    # hook.hpp / hook_opencv.hpp 按无版本号的名字 dlopen 这几个库。
    postFixup = ''
      patchelf --add-rpath "${lib.makeLibraryPath [ libxdamage libxext opencv ]}" \
        "$out/lib/libdingtalkhook.so"
    '';

    meta = {
      description = "DingTalk screen sharing implementation under Wayland";
      homepage = "https://github.com/lzl200110/dingtalk-wayland-screenshare";
      license = lib.licenses.mit;
      platforms = [ "x86_64-linux" ];
    };
  };

  libraries = [
    alsa-lib
    apr
    aprutil
    at-spi2-core
    cairo
    cups
    curl
    dbus
    e2fsprogs
    fontconfig
    freetype
    fribidi
    gdk-pixbuf
    glib
    gnutls
    graphite2
    gtk3
    harfbuzz
    krb5
    libdrm
    libgcrypt
    libGLU
    libglvnd
    libidn2
    libinput
    libjpeg
    libpng
    libpsl
    libpulseaudio
    libssh2
    libthai
    libxcrypt-legacy
    libxkbcommon
    mesa
    mtdev
    nghttp2
    nspr
    nss
    opencv
    openldap
    pango
    pcre2
    pipewire
    qt5.qtbase
    qt5.qtmultimedia
    qt5.qtsvg
    qt5.qtx11extras
    rtmpdump
    udev
    util-linux
    zlib
    libice
    libsm
    libx11
    libxcb
    libxcomposite
    libxcursor
    libxdamage
    libxext
    libxfixes
    libxi
    libxinerama
    libxmu
    libxrandr
    libxrender
    libxscrnsaver
    libxt
    libxtst
    libxcb-image
    libxcb-keysyms
    libxcb-render-util
    libxcb-wm
  ];
in
stdenv.mkDerivation (finalAttrs: {
  pname = "dingtalk";
  version = "9.0.0.261201001";

  src = fetchurl {
    url = "https://dtapp-pub.dingtalk.com/dingtalk-desktop/xc_dingtalk_update/linux_deb/Release/com.alibabainc.dingtalk_${finalAttrs.version}_amd64.deb";
    hash = "sha256-tjuLR9EzbYPTAJXi3dn95RCL2cYDUTqEdFYByoMqr50=";
  };

  nativeBuildInputs = [
    autoPatchelfHook
    makeWrapper
    patchelf
    prelink
    qt5.wrapQtAppsHook
    copyDesktopItems
    dpkg
  ];
  buildInputs = libraries;

  # 官方 envlib.so 已剥离；再次 strip 会破坏 LOAD 段的页对齐，导致加载失败。
  stripExclude = [ "envlib.so" ];

  # 自己拼 wrapper，qtWrapperArgs 由 qt5.wrapQtAppsHook 生成
  dontWrapQtApps = true;

  unpackPhase = ''
    runHook preUnpack

    dpkg -x $src .
    mv opt/apps/com.alibabainc.dingtalk/files/version version
    mv opt/apps/com.alibabainc.dingtalk/files/*-Release.* release

    # Cleanup：移除会和系统库冲突或无需分发的文件；保留包内自带的
    # libssl/libcrypto 1.1（钉钉二进制依赖这两个 soname）。
    rm -f release/{*.a,*.la,*.prl,dingtalk_crash_report,dingtalk_updater,doctor,libapr*,libcurl.so.*}
    rm -f release/{libdouble-conversion.so.*,libEGL*,libfontconfig*,libfreetype*,libfribidi*,libgbm.*,libgdk*,libGLES*}
    rm -f release/{libgtk*,libgtk-x11-2.0.so.*,libharfbuzz*,libicu*,libidn2*,libjpeg*,libm.so.*,libnghttp2*}
    rm -f release/{libpango-1.0.*,libpangocairo-1.0.*,libpangoft2-1.0.*,libpcre2*,libpng*,libpsl*,libQt5*,libssh2*}
    rm -f release/{libstdc++.so.6,libstdc++*,libunistring*,libvk*,libvulkan*,libxcb*,libz*}
    rm -rf release/{engines-1_1,imageformats,platform*,swiftshader,xcbglintegrations}
    rm -rf release/Resources/{i18n/tool/*.exe,qss/mac}

    runHook postUnpack
  '';

  installPhase = ''
    runHook preInstall

    install -Dm644 version $out/version
    mv release $out/lib

    mkdir -p $out/bin
    cat > $out/bin/dingtalk <<'EOF'
    #!/usr/bin/env bash
    if [[ ''${XMODIFIERS} =~ fcitx ]]; then
      export QT_IM_MODULE=fcitx
      export GTK_IM_MODULE=fcitx
    elif [[ ''${XMODIFIERS} =~ ibus ]]; then
      export QT_IM_MODULE=ibus
      export GTK_IM_MODULE=ibus
      export IBUS_USE_PORTAL=1
    fi
    exec @out@/lib/com.alibabainc.dingtalk "$@"
    EOF
    substituteInPlace $out/bin/dingtalk --subst-var out
    chmod +x $out/bin/dingtalk

    wrapProgram $out/bin/dingtalk \
      "''${qtWrapperArgs[@]}" \
      --chdir $out/lib \
      --set QT_QPA_PLATFORM "xcb" \
      --set QT_AUTO_SCREEN_SCALE_FACTOR 1

    install -Dm644 $out/lib/Resources/image/common/about/logo.png $out/share/pixmaps/dingtalk.png

    runHook postInstall
  '';

  # 仅钉钉主程序加载屏幕共享库；子进程 exec 后不会继承 hook 和私有库搜索路径。
  # dtwebview 和部分会议模块使用 dlopen，交由 autoPatchelf 写入各自的 RUNPATH。
  preFixup = ''
    patchelf --add-needed "${dingtalk-wayland-screenshare}/lib/libdingtalkhook.so" \
      "$out/lib/com.alibabainc.dingtalk"
    # CEF 启动时 dlopen libudev.so.1；仅检查 NEEDED 无法发现缺库。
    appendRunpaths=("$out/lib" "$out/lib/plugins/dtwebview" "${lib.getLib udev}/lib")
  '';

  postFixup = ''
    execstack -c $out/lib/dingtalk_dll.so
    execstack -c $out/lib/libconference_new.so
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    ${stdenv.cc.bintools.dynamicLinker} --list "$out/lib/envlib.so" >/dev/null
    ${stdenv.cc.bintools.dynamicLinker} --list "$out/lib/com.alibabainc.dingtalk" >/dev/null
    runHook postInstallCheck
  '';

  desktopItems = [
    (makeDesktopItem {
      name = "dingtalk";
      desktopName = "DingTalk";
      genericName = "dingtalk";
      categories = [ "Chat" ];
      exec = "dingtalk %u";
      icon = "dingtalk";
      keywords = [ "dingtalk" ];
      mimeTypes = [ "x-scheme-handler/dingtalk" ];
      extraConfig = {
        "Name[zh_CN]" = "钉钉";
        "Name[zh_TW]" = "釘釘";
      };
    })
  ];

  passthru = { inherit dingtalk-wayland-screenshare; };

  meta = {
    description = "Enterprise communication and collaboration platform developed by Alibaba Group";
    homepage = "https://www.dingtalk.com/";
    platforms = [ "x86_64-linux" ];
    license = lib.licenses.unfreeRedistributable;
    sourceProvenance = with lib.sourceTypes; [ binaryNativeCode ];
    mainProgram = "dingtalk";
  };
})
