# reclaude —— reclaude.cat 官方 CLI（ReClaude 客户端）
#
# 上游不发布源码，只通过 https://www.recode.cat/install.sh 分发**预编译单文件
# 二进制**。读完 install.sh 源码，它实际做四件事：
#
#   1. 按 uname -s/-m 选资产：linux-amd64 / linux-arm64 / darwin-amd64 /
#      darwin-arm64，资产名 reclaude-<os>-<arch>，下载地址
#      https://dl.reclaude.ai/<version>/<asset>
#      （version 默认取 latest 这个滚动路径，也可用 --version v1.8.11 钉死）
#   2. 校验同目录下的 <asset>.sha256
#   3. 放进 ~/.local/bin/reclaude
#   4. 最后执行 `reclaude setup -y --base-url <站点>`：这一步会下载上游
#      Claude Code、建命令别名、改用户 PATH —— 需要 $HOME 与网络，
#      **不能在构建期执行**。
#
# 因此本包只提供 reclaude 本体（与 install.sh 第 1~3 步等价，hash 同样按官方
# .sha256 核对）。装好后需要在用户自己的机器上补跑一次 setup：
#
#     reclaude setup -y --base-url https://www.recode.cat
#
# 二进制是静态链接（file: ELF 64-bit, statically linked），无 glibc 依赖，
# 也不需要 patchelf 改解释器。
{ inputs, final, prev }:
let
  version = "1.8.11";
  # 钉死版本号：上游的 latest 是滚动路径，内容会漂移；具体版本目录是稳定的。
  targets = {
    x86_64-linux = {
      asset = "reclaude-linux-amd64";
      # 官方 .sha256 = 0d2cedefdee6659b265af5d3338a163dfac317a64ea9855454308e019b7190a8
      hash = "sha256-DSzt797mZZsmWvXTM4oWPfrDF6ZOqYVUVDCOAZtxkKg=";
    };
    aarch64-linux = {
      asset = "reclaude-linux-arm64";
      # 官方 .sha256 = 86c78ba316dfee96466f319fdb41d82d8671b79258c88db441b6923c86ab46e1
      hash = "sha256-hseLoxbf7pZGbzGf20HYLYZxt5JYyI20QbaSPIarRuE=";
    };
  };
  target =
    targets.${prev.stdenv.hostPlatform.system}
      or (throw "reclaude: 不支持的平台 ${prev.stdenv.hostPlatform.system}（上游只发布 linux-amd64 / linux-arm64）");
  src = prev.fetchurl {
    url = "https://dl.reclaude.ai/v${version}/${target.asset}";
    inherit (target) hash;
  };
in
prev.stdenv.mkDerivation {
  pname = "reclaude";
  inherit version src;

  # 单个二进制文件，没有压缩包可解 —— 跳过 unpack，直接装。
  dontUnpack = true;
  dontBuild = true;
  dontConfigure = true;

  installPhase = ''
    runHook preInstall
    install -Dm755 $src $out/bin/reclaude
    runHook postInstall
  '';

  passthru = {
    inherit version;
    # setup 需要 $HOME 与网络，只能在运行期由用户执行。
    setup = "reclaude setup -y --base-url https://www.recode.cat";
  };

  meta = with prev.lib; {
    description = "ReClaude 客户端 CLI（reclaude.cat 官方预编译二进制）";
    homepage = "https://www.recode.cat/";
    license = licenses.unfree;
    sourceProvenance = with sourceTypes; [ binaryNativeCode ];
    platforms = [
      "x86_64-linux"
      "aarch64-linux"
    ];
    mainProgram = "reclaude";
  };
}
