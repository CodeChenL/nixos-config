# CodeGraphContext（CGC）：本地代码 → 图数据库的代码智能引擎，
# 提供 MCP server（25 个图查询工具）与 CLI（cgc）。
#
# 打包策略（声明式、零外部服务）：
#   - 仅内置 Kuzu 嵌入式后端（用上游 PyPI 官方 cp313 wheel，见下方 kuzuWheel；
#     不再走 nixpkgs kuzu 0.11.3 —— 它已从 nixpkgs 移除）。上游默认 FalkorDB Lite，
#     但 falkordb/falkordblite/redis 与 nixpkgs 的 redis-py 7.x / protobuf 7.x
#     存在硬性版本冲突（上游锁 redis>=5,<6、protobuf>=3.20,<3.21）；
#     代码在缺 falkordb 驱动时自动落到 kuzudb（core/__init__.py 隐式选择）。
#   - protobuf 仅供 SCIP 索引路径使用且为懒加载（scip_indexer.py 容错导入），
#     不启用 SCIP 索引时无需安装。
#   - tree-sitter-language-pack 随 nixpkgs（1.4.1）并 relax 上游 >=1.6 约束，
#     树解析冒烟验证；若将来需要 1.6+ 的语法再 override 升版。
#
# 使用：单进程架构优先——`cgc-gateway`（systemd 用户服务）常驻持有图库并暴露
# REST + MCP（streamable HTTP，opencode 远程 MCP 指向 /api/v1/mcp）；建图走 MCP
# 工具 add_code_to_graph。网关运行期间不要跑 CLI 数据库命令（Kuzu 单写锁，
# CGC 官方提示走 MCP/HTTP 接口）；无网关时才用 `cgc index <dir>`/`cgc query`。
# 大仓建议配 .cgcignore 裁剪。
{ lib, final, python3Packages, fetchFromGitHub, fetchurl }:

let
  # kuzu 已从 nixpkgs 移除（上游仓库归档、源码构建已坏），改用上游 PyPI 官方
  # 预编译 manylinux wheel：无需编译，顺带不再需要原先的 <cstdint> 垫片。
  # wheel 按 CPython ABI（cp313）选，平台 tag 覆盖 x86_64 与 aarch64。
  kuzuVersion = "0.11.3";
  # PyPI canonical 路径（/packages/<hash 前缀>/<文件名>，无 pname 子目录），
  # fetchPypi 的 URL 模板会多插一层 /<首字母>/<pname>/，故这里直接用 fetchurl。
  kuzuWheel = {
    x86_64-linux = {
      url = "https://files.pythonhosted.org/packages/79/c2/1ea8cdc05946cb5906a7ebb451d7268e501ebb51ebecc0437969f8c07450/kuzu-0.11.3-cp313-cp313-manylinux_2_27_x86_64.manylinux_2_28_x86_64.whl";
      hash = "sha256-VIv7MEXYm84fvon0qJDWNniWcav6gMveIFTGceYGkTM=";
    };
    aarch64-linux = {
      url = "https://files.pythonhosted.org/packages/0f/66/1a502700a7f2863f8f60621a412a7074d7eda9e92f18fd1d8d86905aa4d3/kuzu-0.11.3-cp313-cp313-manylinux_2_26_aarch64.manylinux_2_28_aarch64.whl";
      hash = "sha256-FDo38a44trQzfM/PQvpPd5qJciP/+cbCnxpaWoaREwA=";
    };
  };
  kuzuTarget =
    kuzuWheel.${final.stdenv.hostPlatform.system}
      or (throw "codegraphcontext: 不支持的平台 ${final.stdenv.hostPlatform.system}");
  kuzuFixed = python3Packages.buildPythonPackage rec {
    pname = "kuzu";
    version = kuzuVersion;
    format = "wheel";
    src = fetchurl {
      inherit (kuzuTarget) url hash;
    };
    # 官方 wheel 内含原生扩展 _kuzu，依赖 libstdc++；wheel 解包不做 patchelf，
    # 需显式加 autoPatchelfHook 修 RPATH，并在 buildInputs 提供运行时库
    # （同 nixpkgs manylinux 包的官方写法）。
    nativeBuildInputs = [ final.autoPatchelfHook ];
    buildInputs = [ final.stdenv.cc.cc.lib ];
    pythonImportsCheck = [ "kuzu" ];
  };in
# kuzu 0.11.3 官方 wheel 只提供 cp313（上游已归档，不再支持 3.14 源码构建）。
# 断言 python3Packages 确实是 3.13，防止将来 unstable 默认 python 变化后
# 静默装到 ABI 不匹配的 wheel（那会表现为 import 时找不到 _kuzu）。
assert lib.versions.majorMinor python3Packages.python.version == "3.13";

python3Packages.buildPythonApplication rec {
  pname = "codegraphcontext";
  version = "0.6.15";
  pyproject = true;

  src = fetchFromGitHub {
    owner = "CodeGraphContext";
    repo = "CodeGraphContext";
    # 0.6.15 尚未打 tag（上游 tag 止于 v0.5.7），按 main 提交钉住
    rev = "2148986db87ee15b8c718714d1ebd9251c4e73c2";
    hash = "sha256-hdtVjgZfrbCELFPcPED+Xuo88pT3zjL47CbNPzcfUBw=";
  };

  build-system = with python3Packages; [ setuptools ];

  dependencies = with python3Packages; [
    neo4j
    watchdog
    stdlibs
    typer
    rich
    inquirerpy
    python-dotenv
    jsonschema
    tree-sitter
    tree-sitter-language-pack
    tree-sitter-c-sharp
    pyyaml
    nbformat
    nbconvert
    pathspec
    requests
    kuzuFixed
    mcp
    fastapi
    uvicorn
    cryptography
  ];

  pythonRemoveDeps = [
    "falkordb"
    "falkordblite"
    "redis"
    "ladybug"
    "protobuf"
  ];

  pythonRelaxDeps = [ "tree-sitter-language-pack" ];

  doCheck = false;

  meta = {
    description = "MCP server and CLI that index local code into a graph database for AI assistants";
    homepage = "https://github.com/CodeGraphContext/CodeGraphContext";
    license = lib.licenses.mit;
    platforms = [
      "x86_64-linux"
      "aarch64-linux"
    ];
    mainProgram = "cgc";
  };
}
