{ final, prev }:

let
  version = "0.5.1";
  # Anomaly 发布服务稳定通道清单：https://anoma.ly/release/browse/cli/stable.json
  # 下载路径里带文件 sha256（清单同时给出 size/sha256，安装脚本会校验两者）。
  # 升级时按清单同步 version / sha256 / hash 三处；不要用 `browse update`
  # 自更新（store 路径只读，且包按方法 "other" 安装时自更新本就关闭）。
  sha256 = "d76643b59d07174939417155d450b0f3c74e140c6fdd7dc8f1172e33eb8bfda8";
in
prev.stdenvNoCC.mkDerivation {
  pname = "opencode-browse";
  inherit version;

  src = prev.fetchurl {
    url = "https://anoma.ly/release/browse/files/${sha256}/opencode-browse-linux-x64-${version}.tgz";
    hash = "sha256-12ZDtZ0HF0k5QXFV1FCw88dOFAxv3X3I8RcuM+uL/ag=";
  };

  # tarball 布局：package/{bin/browse,LICENSE,package.json}
  sourceRoot = "package";

  # 预编译 ELF（interpreter /lib64/ld-linux-x86-64.so.2，依赖仅 glibc）。
  nativeBuildInputs = [ prev.autoPatchelfHook ];

  dontConfigure = true;
  dontBuild = true;

  installPhase = ''
    runHook preInstall
    install -Dm755 bin/browse "$out/bin/browse"
    install -Dm644 LICENSE "$out/share/licenses/opencode-browse/LICENSE"
    runHook postInstall
  '';

  meta = {
    description = "CLI/MCP relay that lets coding agents drive a real browser (OpenCode Browse)";
    homepage = "https://github.com/anomalyco/browse";
    license = prev.lib.licenses.mit;
    platforms = [ "x86_64-linux" ];
    mainProgram = "browse";
  };
}
