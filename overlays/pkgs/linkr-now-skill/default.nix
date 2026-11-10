# Linkr.now 设备发现/监控 skill（原生 linkr-now 可执行文件随 zip 内置）。
# 上游按平台发布 skill 整包（SKILL.md/VERSION/scripts/bin/），此处按 hostPlatform
# 选 linux-{amd64,arm64} zip 整包安装，替代手动克隆的 ~/.claude/skills/ipkvm
# （2026-11-10；旧目录 origin: dev.linkr.guru/skyli/ipkvm）。
# 注意：新 skill 只有发现/监控/固件对比，无键鼠 HID 控制（旧 ipkvm 有）。
{ stdenvNoCC, fetchzip }:
let
  version = "0.1.0";
  arch = if stdenvNoCC.hostPlatform.isAarch64 then "arm64" else "amd64";
  hashes = {
    amd64 = "sha256-AnQA4RgZ1eJCYK13G+ReF1kydzoqZLg9o3ju4FkTUrA=";
    arm64 = "sha256-+slgv/gZuhOZxAUTojqfMF5dUurVOQCbT7sLjFW481o=";
  };
in
stdenvNoCC.mkDerivation {
  pname = "linkr-now-skill";
  inherit version;

  src = fetchzip {
    url = "https://github.com/radxa-linkr/linkr-now-skill/releases/download/v${version}/linkr-now-skill-v${version}-linux-${arch}.zip";
    hash = hashes.${arch};
  };

  dontConfigure = true;
  dontBuild = true;
  installPhase = ''
    runHook preInstall
    mkdir -p "$out/share/linkr-now-skill/skills/linkr-now-skill"
    cp -r . "$out/share/linkr-now-skill/skills/linkr-now-skill/"
    chmod +x "$out/share/linkr-now-skill/skills/linkr-now-skill/bin/"*
    runHook postInstall
  '';
}
