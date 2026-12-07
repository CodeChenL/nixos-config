{ ... }:

{
  # Orion O6N 的显示控制器更适合走 KMS/DRM 用户态控制台，优先使用
  # kmscon 代替传统 framebuffer VT / autovt。
  services.kmscon = {
    enable = true;
    # 26.11 起 hwRender 已改名为 config.hwaccel（旧名是 mkRenamedOptionModule，
    # 继续用会在每次求值打印 evaluation warning）。
    config.hwaccel = true;
  };

  # kmscon 的硬件加速（hwaccel）要求显式打开 hardware.graphics，否则模块断言失败。
  hardware.graphics.enable = true;
}
