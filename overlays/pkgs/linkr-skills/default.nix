# linkr-skills：Radxa Linkr 输入输出控制 skill（屏幕截图/键鼠/文本输入，
# 走 /api/public/snapshot 与 /api/public/control 标准 HTTP 接口）。
# 即原 ipkvm skill 的正统后继（上游首版 commit "rename ipkvm to linkr-skills"），
# 2026-11-10 替代手动克隆的 ~/.claude/skills/ipkvm（origin: dev.linkr.guru/skyli/ipkvm）。
# 上游无 tag，按 main 提交钉住；运行时需环境变量 Linkr_IP / Linkr_TOKEN
# （灵控 Web「系统设置 → 访问令牌」创建）。
{ stdenvNoCC, fetchzip }:
stdenvNoCC.mkDerivation {
  pname = "linkr-skills";
  version = "unstable-2026-11-10";

  src = fetchzip {
    url = "https://codeload.github.com/radxa-linkr/linkr-skills/tar.gz/2e3cb7fe025f364ac3cb017d2884c3b50e444240";
    extension = "tar.gz";
    hash = "sha256-Sx6AeYuhI6z9h7SNNdyiWvi2unRVlYV/57HnHzpXjCM=";
  };

  dontConfigure = true;
  dontBuild = true;
  installPhase = ''
    runHook preInstall
    mkdir -p "$out/share/linkr-skills/skills/linkr-skills"
    cp -r . "$out/share/linkr-skills/skills/linkr-skills/"
    runHook postInstall
  '';
}
