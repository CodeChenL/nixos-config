{ stdenvNoCC, fetchFromGitHub, fetchurl, dshPackage, nodejs, esbuild, python3, lame, librsvg, potrace }:

let
  # 与上游字形轮廓和 Web 字体使用同一版静态明朝体。
  mincho = fetchurl {
    url = "https://raw.githubusercontent.com/notofonts/noto-cjk/Serif2.003/Serif/OTF/Japanese/NotoSerifCJKjp-Black.otf";
    hash = "sha256-eoyLbdcp7dxjsCEoTR60ramXTIRgnF60sj+VkXlejnY=";
  };
in
stdenvNoCC.mkDerivation {
  pname = "dsh-theme-eva";
  version = "0.3.0-unit00";
  src = fetchFromGitHub {
    owner = "nerv-base";
    repo = "dsh-theme-eva";
    rev = "63ab370cd573c220e710537ced4feb4dd26af439";
    hash = "sha256-e+Kj4eYvRR2lQmdYDAVXAR1PV6chfAiMLPZdG4XLSHg=";
  };

  patches = [ ./unit-00.patch ./perf.patch ];
  nativeBuildInputs = [
    nodejs
    esbuild
    lame
    librsvg
    potrace
    (python3.withPackages (ps: [ ps.fonttools ps.brotli ps.pyopenjtalk ps.numpy ps.scipy ps.pillow ]))
  ];

  # 仅重建主题主模块与语音包。上游的 3D 模块已经从调用方接收完整机体数据。
  buildPhase = ''
    runHook preBuild
    cp ${./unit-00.js} src/shared/unit-00.js
    # 初号机和弐号机已有分层数据，只从平涂底图生成零号机的 unit-00.json。
    rsvg-convert -o "$TMPDIR/u00.png" ${./unit-00.svg}
    EVA_ART_SRC="$TMPDIR" python scripts/trace-mech.py 00
    python ${./assets.py} ${mincho}
    esbuild src/client/index.js --bundle --minify --legal-comments=none \
      --platform=browser --target=chrome120,safari17 --format=cjs \
      --external:react --external:react-dom --loader:.css=text --loader:.svg=text \
      --banner:js='window.__ModuleLoader__.load({id:"dsh-theme-eva",factory:(require)=>{var __dshRequire=require; var module={exports:{}}; var exports=module.exports;' \
      --footer:js='return module.exports; }});' --outfile=lib/client.js
    runHook postBuild
  '';

  doCheck = true;
  checkPhase = ''
    node --check lib/client.js
    node --check lib/client.voice.js
    node --test tests/units.test.mjs
  '';

  installPhase = ''
    mkdir -p "$out/node_modules/@deepseek-ai"
    cp -r lib assets locale package.json cordis.patch.yml LICENSE* NOTICE.md README.md "$out/"
    ln -s ${dshPackage}/lib/node_modules/@deepseek-ai/dsh/node_modules/@deepseek-ai/schemastery \
      "$out/node_modules/@deepseek-ai/schemastery"
  '';
}
