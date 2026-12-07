{ final, prev, ... }:

let
  # 3.0.10 = commit d78adcea1dc4（2026-11-29，上游未打 tag，沿用"版本=commit"惯例；
  # 含 config hook 去 Bun global 修复、skills autoinvoke_skills 配置项、zellij 堆叠修复）。
  version = "3.0.10";
  bun = final.unstable.bun;
  # 宿主（opencode-v2）编译期 catalog：github.com/anomalyco/opencode 的
  # package.json → workspaces.catalog。@opentui/* 与 solid-js 由 TUI 宿主与插件
  # 共享进程全局状态（OPENTUI_* 环境变量注册表），必须与宿主内嵌版本完全一致，
  # 否则 TUI 插件加载时报 "already registered with different configuration"。
  # 当前对应 nixpkgs 官方 opencode 2.4.4 的 catalog（@opentui 0.9.12 / solid-js
  # 1.9.17）。注意：hostCatalog 必须与实际宿主版本一致——2.4.5 是 0.9.13、
  # 2.4.4 是 0.9.12、2.4.3 是 0.9.9；solid-js 三版未动。
  # 升级宿主版本时须按对应 tag 的 package.json 同步更新这三个值。
  hostCatalog = {
    "@opentui/core" = "0.9.12";
    "@opentui/solid" = "0.9.12";
    "solid-js" = "1.9.17";
  };
  src = prev.fetchzip {
    url = "https://codeload.github.com/alvinunreal/oh-my-opencode-slim/tar.gz/d78adcea1dc4";
    extension = "tar.gz";
    hash = "sha256-CRjNOriVrzQQ8smx42zubOF72TwhtGA8rATgKENAC3g=";
  };
  # OpenCode v2's session inbox admits ONE queued entry per turn boundary, so
  # each queued internal initiator (task_report updates, terminal notices) costs
  # its own model turn / cached-prefix reread. Coalesce them per session at
  # submission: while the parent is busy they accumulate and flush as one
  # combined wake after idle — one entry, one model request per batch.
  patches = [ ./internal-initiator-coalescing.patch ];
  nodeModules = prev.stdenvNoCC.mkDerivation {
    pname = "oh-my-opencode-slim-deps";
    inherit version src;
    nativeBuildInputs = [ bun prev.cacert ];
    dontConfigure = true;
    dontFixup = true;
    buildPhase = ''
      export HOME="$TMPDIR/home"
      mkdir -p "$HOME"
      # Keep the dependency closure identical on the Linux x86_64 and aarch64 hosts.
      bun install --frozen-lockfile --ignore-scripts --os=linux --cpu='*'
    '';
    installPhase = ''
      mkdir -p "$out"
      cp -r node_modules "$out/"
    '';
    outputHashMode = "recursive";
    outputHashAlgo = "sha256";
    outputHash = "sha256-TjIX01IZyvGNhs/vwjhmZfLFHTXjDit+HX7/mcQ2i+w=";
  };
  package = prev.stdenvNoCC.mkDerivation {
    pname = "oh-my-opencode-slim";
    inherit version src patches;
    patchFlags = [ "-p1" "--fuzz=0" ];
    nativeBuildInputs = [ bun prev.nodejs prev.jq ];
    dontConfigure = true;
    dontFixup = true;
    preBuild = ''
      export HOME="$TMPDIR/home"
      export XDG_CONFIG_HOME="$HOME/.config"
      export XDG_DATA_HOME="$HOME/.local/share"
      export XDG_CACHE_HOME="$HOME/.cache"
      mkdir -p "$HOME"
      cp -r ${nodeModules}/node_modules node_modules
      chmod -R u+w node_modules
      patchShebangs --build node_modules
    '';
    buildPhase = ''
      runHook preBuild
      bun run build
      runHook postBuild
    '';
    postBuild = ''
      # 宿主（opencode-v2）的 TUI 运行时会重写「本地插件」的 @opentui/*、solid-js
      # 导入为 opentui:runtime-module:* 虚拟模块，让插件复用宿主内嵌实例（共享 Solid
      # RendererContext）。但 npm 安装的插件（node_modules ESM）不走该重写：插件自带的
      # @opentui/solid 实例拿不到宿主渲染上下文，侧栏渲染时报 "No renderer found"，
      # 只弹一次 toast 后静默空白（表现为「加载不报错、界面不显示」）。
      # 这里把产物里的裸导入改写为宿主虚拟模块 id（3.0.9 起闭包内 3 处：
      # @opentui/solid 的双导入已合并为单处）；3.0.6 起
      # --splitting 将其拆入 chunks，故从 tui2.js 追踪相对导入闭包逐文件改写），
      # 宿主大版本升级导致虚拟模块机制变化时需同步调整；tui.js 是 v1 入口、
      # index.js/server 是 v2 服务端入口，均不走虚拟模块，必须保持裸导入。
      node - <<'NODE'
      const fs = require("node:fs");
      const path = require("node:path");
      const esc = (s) => s.replace(/[^a-zA-Z0-9]/g, (c) => "\\" + c);
      const specRe = /(?:from|import)\s*\(?\s*["']([^"']+)["']/g;
      const closure = new Set();
      const queue = [path.resolve("dist/tui2.js")];
      while (queue.length > 0) {
        const file = queue.pop();
        if (closure.has(file)) continue;
        closure.add(file);
        const code = fs.readFileSync(file, "utf8");
        for (const match of code.matchAll(specRe)) {
          if (match[1].startsWith(".")) queue.push(path.resolve(path.dirname(file), match[1]));
        }
      }
      const rewrite = (from, to, min) => {
        const pattern = new RegExp("((?:from|import)\\s*\\(?\\s*[\"'])" + esc(from) + "([\"'])", "g");
        let total = 0;
        for (const file of closure) {
          const code = fs.readFileSync(file, "utf8");
          const next = code.replace(pattern, (m, pre, q) => { total += 1; return pre + to + q; });
          if (next !== code) fs.writeFileSync(file, next);
        }
        if (total < min) {
          const found = [...closure].map((f) => path.relative("dist", f) + ": " +
            [...fs.readFileSync(f, "utf8").matchAll(specRe)].map((m) => m[1]).join(", ")).join(" | ");
          throw new Error("tui2.js runtime-module patch: " + from + " found " + total + " < " + min + " | closure: " + found);
        }
      };
      rewrite("@opentui/core", "opentui:runtime-module:%40opentui%2Fcore", 1);
      rewrite("@opentui/solid", "opentui:runtime-module:%40opentui%2Fsolid", 1);
      rewrite("solid-js", "opentui:runtime-module:solid-js", 1);
      for (const file of closure) {
        const code = fs.readFileSync(file, "utf8");
        for (const leftover of ['@opentui/', '"solid-js', "'solid-js"]) {
          if (code.includes(leftover)) throw new Error("tui2.js runtime-module patch: leftover " + leftover + " in " + file);
        }
        console.log("tui2 runtime-module patch: " + path.relative("dist", file));
      }
      for (const untouched of ["dist/tui.js", "dist/index.js", "dist/server/index.js"]) {
        if (fs.existsSync(untouched) && fs.readFileSync(untouched, "utf8").includes("opentui:runtime-module")) {
          throw new Error("tui2.js runtime-module patch leaked into " + untouched);
        }
      }
      NODE
      for f in dist/tui2.js dist/chunks/*.js; do node --check "$f"; done
    '';
    doCheck = true;
    checkPhase = ''
      runHook preCheck
      bun test src/hooks/foreground-fallback/index.test.ts
      bun test src/index.test.ts -t "host"
      bun test src/v2/client-shim.test.ts
      bun test src/config/schema.test.ts src/config/model-resolution.test.ts src/agents/index.test.ts src/utils/background-task-concurrency.test.ts
      node --check dist/index.js
      node --check dist/server/index.js
      runHook postCheck
    '';
    installPhase = ''
      runHook preInstall
      mkdir -p "$out/src"
      cp -r dist src/skills "$out/"
      mv "$out/skills" "$out/src/skills"
      cp package.json oh-my-opencode-slim.schema.json LICENSE README*.md "$out/"
      # 注：@opentui/* 必须声明为普通 dependencies 而非 optionalDependencies。
      # opencode v2 插件安装器用 npm 安装本包；npm 对 engines 不满足的 optional
      # 依赖会静默跳过——@opentui/core@0.5.14 声明 "node": ">=26.4.0"（安装侧 node
      # 为 24.x），导致 TUI 插件运行时报 "Cannot find package '@opentui/core'"。
      # 作为普通依赖时 npm 仅告警仍会安装（运行期是 Bun，满足 bun>=1.3 约束）。
      # oh-my-openagent 上游亦采用该布局（@opentui/* 在 dependencies）。
      jq --arg core ${prev.lib.escapeShellArg hostCatalog."@opentui/core"} \
        --arg solid ${prev.lib.escapeShellArg hostCatalog."@opentui/solid"} \
        --arg js ${prev.lib.escapeShellArg hostCatalog."solid-js"} \
        '.dependencies["@opentui/core"] = $core |
         .dependencies["@opentui/solid"] = $solid |
         .dependencies["solid-js"] = $js |
         del(.optionalDependencies["@opentui/core"],
             .optionalDependencies["@opentui/solid"],
             .optionalDependencies["solid-js"])' \
        "$out/package.json" > "$out/package.json.tmp"
      mv "$out/package.json.tmp" "$out/package.json"
      runHook postInstall
    '';
  };
in
prev.runCommand "oh-my-opencode-slim-${version}.tgz"
  {
    nativeBuildInputs = [ prev.gnutar prev.gzip ];
    passthru = {
      inherit version src patches nodeModules package;
      skills = "${package}/src/skills";
    };
  }
  ''
    cp -r ${package} package
    tar --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner -cf - package | gzip -n > "$out"
  ''
