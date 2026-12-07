{
  lib,
  stdenv,
  fetchFromGitHub,
  kernel,
  ...
}:

let
  rev = "a81c3edc876bd8a89c120f392c3837815e5a667e";
in
stdenv.mkDerivation {
  pname = "ch347-vcp";
  version = "0-unstable-${lib.substring 0 7 rev}";

  src = fetchFromGitHub {
    owner = "ayStarik";
    repo = "ch347_vcp";
    inherit rev;
    hash = "sha256-aD00ZP0Cs/DhW7jawOAW9qJ04KyBxYd3S0ktv1zWZBA=";
  };

  patches = [
    ./linux-6.17-gpio-set-return-value.patch
    ./linux-55de-device-id.patch
  ];

  nativeBuildInputs = kernel.moduleBuildDependencies;
  hardeningDisable = [ "pic" ];

  makeFlags = [
    "KERNEL_SRC=${kernel.dev}/lib/modules/${kernel.modDirVersion}/build"
  ];

  installPhase = ''
    runHook preInstall

    install -Dm644 mfd-ch347.ko $out/lib/modules/${kernel.modDirVersion}/kernel/drivers/mfd/mfd-ch347.ko
    install -Dm644 i2c-ch347.ko $out/lib/modules/${kernel.modDirVersion}/kernel/drivers/i2c/busses/i2c-ch347.ko
    install -Dm644 gpio-ch347.ko $out/lib/modules/${kernel.modDirVersion}/kernel/drivers/gpio/gpio-ch347.ko
    install -Dm644 spi-ch347.ko $out/lib/modules/${kernel.modDirVersion}/kernel/drivers/spi/spi-ch347.ko

    # 26.11 新增的模块树聚合器（pkgs/os-specific/linux/kmod/aggregator.nix）会执行
    #   sed "1,$(wc -l < modules.order)d; s/\.ko.*/.ko.cer/" modules.dep | xargs cat >> modules.cer
    # 即先用 `1,Nd` 删掉 modules.dep 的前 N 行（N = modules.order 行数），再把**剩余**每一行
    # 的模块路径改写成 `<模块>.ko.cer` 并逐个 cat 进 modules.cer —— 也就是要求这些模块旁边
    # 都有签名证书。内核自带模块与已签名的 nvidia-open 都有；本模块未签名，缺文件会让聚合
    # 失败（xargs 退出码 123，2026-12-06 升级 26.11 时实测）。给空证书即可：不向 modules.cer
    # 贡献任何内容，depmod 也不看 .cer。
    for cer in \
      kernel/drivers/mfd/mfd-ch347.ko.cer \
      kernel/drivers/i2c/busses/i2c-ch347.ko.cer \
      kernel/drivers/gpio/gpio-ch347.ko.cer \
      kernel/drivers/spi/spi-ch347.ko.cer
    do
      : > "$out/lib/modules/${kernel.modDirVersion}/$cer"
    done

    runHook postInstall
  '';

  meta = with lib; {
    description = "WCH CH347 USB bridge I2C, SPI, and GPIO kernel modules";
    homepage = "https://github.com/ayStarik/ch347_vcp";
    license = licenses.gpl2Only;
    platforms = platforms.linux;
    maintainers = [ ];
  };
}
