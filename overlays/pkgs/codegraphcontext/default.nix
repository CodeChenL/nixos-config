# CodeGraphContext（CGC）：本地代码 → 图数据库的代码智能引擎，
# 提供 MCP server（25 个图查询工具）与 CLI（cgc）。
#
# 打包策略（声明式、零外部服务）：
#   - 仅内置 Kuzu 嵌入式后端（nixpkgs kuzu 0.11.3）。上游默认 FalkorDB Lite，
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
{ lib, python3Packages, fetchFromGitHub }:

let
  # kuzu 0.11.3 源码普遍缺 <cstdint>（uint32_t/uint64_t 未声明），新 GCC 不再
  # 传递包含导致构建失败；用 C/C++ 通用垫片强制包含（nixpkgs 表达式无补丁，
  # 且单文件 sed 补不过来——thrift、src/include 等处成片缺失）。
  stdintShim = builtins.toFile "kuzu-stdint-shim.h" ''
    #pragma once
    #ifdef __cplusplus
    #include <cstdint>
    #else
    #include <stdint.h>
    #endif
  '';
  kuzuFixed = python3Packages.kuzu.overrideAttrs (old: {
    NIX_CFLAGS_COMPILE = "-include ${stdintShim}";
  });
in

python3Packages.buildPythonApplication rec {
  pname = "codegraphcontext";
  version = "0.6.13";
  pyproject = true;

  src = fetchFromGitHub {
    owner = "CodeGraphContext";
    repo = "CodeGraphContext";
    # 0.6.13 尚未打 tag（上游 tag 止于 v0.5.7），按 main 提交钉住
    rev = "6ed71a9f03f8eefec5bf7c38d638425efdf92ffe";
    hash = "sha256-S+D790hsJCq+A9JeL/qhEsKAaUcgAQTac/1jxqmBdKA=";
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
    mainProgram = "cgc";
  };
}
