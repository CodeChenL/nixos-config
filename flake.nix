{
  description = "ChenIdeaCentre NixOS 配置";

  inputs = {
    # 2026-12-06 升级到 release-26.11。上一轮（工作区未提交）把 nixpkgs 从 nixos-26.05
    # 改成 release-26.05@0f719c36e041，原因是 nixos-26.05 分支头撞上 deno 2.9.8 /
    # rusty-v8 150.4.0 的 GN "Assignment had no effect"，而官方修复只回合到 release-26.05。
    # 继续跟 release-*（回合并分支，比 nixos-26.11 多维护性回补）；要回到通道分支
    # 只需把 url 改成 nixos-26.11。
    nixpkgs.url = "github:NixOS/nixpkgs/release-26.11";

    home-manager = {
      url = "github:nix-community/home-manager/release-26.11";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    nixos-apple-silicon.url = "github:nix-community/nixos-apple-silicon";

    # Radxa 官方维护的 nixos-hardware fork（带 orion-o6、cix/sky1 等 Radxa/CIX SoC 模块）
    # 与上游 nixos-hardware 独立，避免污染 ChenIdeaCentre 用的稳定模块
    # 该 fork 的 flake 不声明 nixpkgs input（继承 host nixpkgs），无需 follows
    nixos-hardware-radxa.url = "github:RadxaYuntian/nixos-hardware/radxa-clean-up";

    # 补丁文件列表参与内核求值，直接读取锁定输入，不能先构建 ARM fetcher。
    cix-linux-main = {
      url = "github:cixtech/cix-linux-main/19f2947303670f2e5734d6a96ffc72a80fd9b942";
      flake = false;
    };

    # buildRustPackage 的 cargoLock 在求值期读取；与实际构建共用同一份锁定源码。
    kiro-rs-src = {
      url = "github:hank9999/kiro.rs/e09625c3e7dea40aa9463d517e63f916828ef92b";
      flake = false;
    };

    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    nixpkgs-unstable.url = "github:NixOS/nixpkgs/nixos-unstable";
    nixpkgs-master.url = "github:NixOS/nixpkgs/master";
    NUR.url = "github:nix-community/NUR";

    edl-ng = {
      url = "github:strongtz/edl-ng/main";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    nixos-wsl = {
      url = "github:nix-community/NixOS-WSL";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    llm-agents = {
      # Built against the unstable channel: the latest llm-agents packages
      # (t3code) need electron_44, which the stable channel does not have yet.
      url = "github:numtide/llm-agents.nix";
      inputs.nixpkgs.follows = "nixpkgs-unstable";
    };

    # HEX 本地优先语音听写（Rust）。自带 homeManagerModules，
    # 供桌面主机（ChenIdeaCentre / ChenXiaomiElish）声明式启用。
    # 上游按 nixos-unstable 构建：依赖链（oxc 0.156）要求 rustc ≥ 1.97，
    # 稳定 26.05 冻结在 1.95 会编译失败，故与 llm-agents 同走 unstable。
    hex = {
      url = "github:anomalyco/hex";
      inputs.nixpkgs.follows = "nixpkgs-unstable";
      inputs.home-manager.follows = "home-manager";
    };

    # OpenCode's provider/model metadata source. Codex catalogs project the
    # locked TOML entries from this input into Codex's model-info JSON shape.
    models-dev = {
      url = "github:anomalyco/models.dev/dev";
      flake = false;
    };

    radxa-linkr-debugger = {
      url = "github:xzl01/agent-debugboard/next";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    rustty = {
      url = "github:CodeChenL/rustty/dev";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      home-manager,
      nixos-apple-silicon,
      nixos-hardware-radxa,
      disko,
      edl-ng,
      llm-agents,
      ...
    }@inputs:
    let
      commonOverlay = import ./overlays inputs;

      mkHost =
        {
          system,
          hostModulesPath,
          homeConfig,
          insecurePackages ? [ ],
        }:
        nixpkgs.lib.nixosSystem {
          inherit system;
          specialArgs = { inherit inputs; };
          modules = [
            hostModulesPath

            home-manager.nixosModules.home-manager
            ./hosts/home-secrets.nix
            {
              home-manager.useGlobalPkgs = true;
              home-manager.useUserPackages = true;
              home-manager.backupFileExtension = "hm-bak";
              # 已有 .hm-bak 时 HM 默认直接报错中止（modules/files/check-link-targets.sh）：
              # 目标文件与 HM 管理版不同 → 想备份成 <file>.hm-bak → 该备份已存在 → 冲突。
              # 现实里 ~/.bashrc 这类文件常被程序自己改（如 reclaude setup 追加 PATH 块），
              # 每次都因此把 home-manager-chen.service 搞挂。允许覆盖旧备份即可，
              # 需要留档的旧备份在覆盖前手工改名保留。
              home-manager.overwriteBackup = true;
              home-manager.users.chen = homeConfig;
              home-manager.extraSpecialArgs = { inherit inputs; };
            }

            {
              nixpkgs.config.allowUnfree = true;
              nixpkgs.config.permittedInsecurePackages = insecurePackages;
              nixpkgs.overlays = [ commonOverlay ];
            }
          ];
        };

      # Xiaomi Elish (aarch64) 主机在 let 中绑定一次，
      # 供 nixosConfigurations 与 packages 共用，避免重复评估。
      chenXiaomiElish = mkHost {
        system = "aarch64-linux";
        hostModulesPath = ./hosts/ChenXiaomiElish;
        homeConfig = import ./home/chen/elish.nix;
      };
    in
    {
      nixosConfigurations.ChenIdeaCentre = mkHost {
        system = "x86_64-linux";
        hostModulesPath = ./hosts/ChenIdeaCentre;
        homeConfig = import ./home/chen;
        # openssl 1.1 / python2 已从 26.11 移除；ventoy 随通道升到 1.1.18。
        insecurePackages = [
          "ventoy-1.1.18"
        ];
      };

      nixosConfigurations.ChenWSL = mkHost {
        system = "x86_64-linux";
        hostModulesPath = ./hosts/ChenWSL;
        homeConfig = import ./home/chen/wsl.nix;
        # python2 已从 26.11 移除，WSL 不再需要任何 insecure 许可。
        insecurePackages = [ ];
      };

      # ── Radxa Orion O6N (CIX Sky1, aarch64) ────────────────────────────
      nixosConfigurations.Aliyun = mkHost {
        system = "x86_64-linux";
        hostModulesPath = ./hosts/Aliyun;
        homeConfig = import ./home/chen/server.nix;
      };

      nixosConfigurations.ChenRadxaOrionO6N = mkHost {
        system = "aarch64-linux";
        hostModulesPath = ./hosts/ChenRadxaOrionO6N;
        homeConfig = import ./home/chen/cli.nix;
        insecurePackages = [
          "ventoy-1.1.18"
        ];
      };

      # ── Apple M1 Mac mini (Asahi Linux, aarch64) ───────────────────────
      nixosConfigurations.ChenAsahiLinux = mkHost {
        system = "aarch64-linux";
        hostModulesPath = ./hosts/ChenAsahiLinux;
        homeConfig = import ./home/chen/asahi.nix;
        insecurePackages = [
          "openclaw-2026.10.5"
        ];
      };

      # ── Xiaomi Elish (elish, aarch64) ─────────────────────────────────
      nixosConfigurations.ChenXiaomiElish = chenXiaomiElish;

      packages.aarch64-linux = {
        chen-xiaomi-elish-bundle = chenXiaomiElish.config.system.build.elishBundle;
      };

      checks.x86_64-linux.mixed-proxy = import ./tests/mixed-proxy-vm.nix {
        pkgs = self.nixosConfigurations.Aliyun.pkgs;
      };
      checks.x86_64-linux.kiro-setup = import ./tests/kiro-setup-vm.nix {
        pkgs = self.nixosConfigurations.Aliyun.pkgs;
      };
      checks.x86_64-linux.runtime-secrets = import ./tests/runtime-secrets-vm.nix {
        pkgs = self.nixosConfigurations.Aliyun.pkgs;
        homeManager = home-manager.nixosModules.home-manager;
      };
    };
}
