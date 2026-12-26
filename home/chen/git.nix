{ config, pkgs, lib, ... }:

{
  # ── Git commit 模板文件 ──────────────────────────────────────────
  home.file.".gitmessage.txt".text = ''

    Signed-off-by: Jiali Chen <chenjiali@radxa.com>
  '';

  # Git 签名私钥从运行时 secrets 导入，避免私钥进入 nix store。
  home.activation.importGitSigningKey = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    if [[ ! -v DRY_RUN ]]; then
      GPG_SECRET_KEY="$HOME/nixos-config/secrets/gpg-secret.key"
      GPG_OWNERTRUST="$HOME/nixos-config/secrets/gpg-ownertrust.txt"
      GPG_STATE_DIR="$HOME/.local/state/home-manager"
      GPG_STAMP="$GPG_STATE_DIR/git-signing-key.sha256"
      GPG_SIGNING_KEY="${config.programs.git.signing.key}"

      if [ ! -f "$GPG_SECRET_KEY" ]; then
        if ! ${pkgs.gnupg}/bin/gpg --list-secret-keys "$GPG_SIGNING_KEY" >/dev/null 2>&1; then
          builtin printf '%s\n' "git-signing：签名仍启用；GPG 无 $GPG_SIGNING_KEY 且缺少 $GPG_SECRET_KEY，请放置对应私钥后重新激活 Home Manager。" >&2
        fi
      else
        ${pkgs.coreutils}/bin/mkdir -p "$GPG_STATE_DIR"
        ${pkgs.coreutils}/bin/chmod 700 "$GPG_STATE_DIR"
        GPG_CURRENT_HASH=$(
          {
            ${pkgs.coreutils}/bin/sha256sum "$GPG_SECRET_KEY"
            if [ -f "$GPG_OWNERTRUST" ]; then
              ${pkgs.coreutils}/bin/sha256sum "$GPG_OWNERTRUST"
            fi
          } | ${pkgs.coreutils}/bin/sha256sum | ${pkgs.coreutils}/bin/cut -d ' ' -f1
        )
        GPG_PREVIOUS_HASH=""
        if [ -f "$GPG_STAMP" ]; then
          GPG_PREVIOUS_HASH=$(${pkgs.coreutils}/bin/cat "$GPG_STAMP")
        fi

        # 触发导入的两个条件：secrets 内容变化，或私钥不在 keyring
        # （2026-11-11 教训：~/.gnupg 密钥环文件被外部删除后 stamp 仍认为
        # 已导入，签名报"缺少私钥"永不自愈）。若此处 list 因 keyboxd 状态
        # 脱节误判，import 幂等无害；仍不自愈时手动 gpgconf --kill all。
        if [ "$GPG_CURRENT_HASH" != "$GPG_PREVIOUS_HASH" ] || \
           ! ${pkgs.gnupg}/bin/gpg --list-secret-keys "$GPG_SIGNING_KEY" >/dev/null 2>&1; then
          if ! ${pkgs.gnupg}/bin/gpg --batch --import "$GPG_SECRET_KEY"; then
            echo "git-signing: private-key import failed; signing remains enabled and no success stamp was written." >&2
            exit 1
          fi
          if [ -f "$GPG_OWNERTRUST" ]; then
            if ! ${pkgs.gnupg}/bin/gpg --batch --import-ownertrust "$GPG_OWNERTRUST"; then
              echo "git-signing: ownertrust import failed; signing remains enabled and no success stamp was written." >&2
              exit 1
            fi
          fi
          if ! ${pkgs.gnupg}/bin/gpg --list-secret-keys "$GPG_SIGNING_KEY" >/dev/null 2>&1; then
            echo "git-signing: imported material does not provide $GPG_SIGNING_KEY; signing remains enabled and no success stamp was written." >&2
            exit 1
          fi
          ${pkgs.coreutils}/bin/printf '%s\n' "$GPG_CURRENT_HASH" > "$GPG_STAMP"
          ${pkgs.coreutils}/bin/chmod 600 "$GPG_STAMP"
        fi
      fi
    fi
  '';

  # 所有含 Git 的配置都有可执行文件解析后的 CLI 编辑器；dev.nix 再覆盖为 VS Code。
  home.packages = [ pkgs.vim ];

  programs.git = {
    enable = true;

    signing = {
      key = "0CD0983EE24BB4F21897E92075B292EBF683FF87";
      signByDefault = true;
      format = "openpgp";
    };

    lfs.enable = true;

    settings = {
      user = {
        name = "Jiali Chen";
        email = "chenjiali@radxa.com";
      };

      core.editor = lib.mkDefault "${pkgs.vim}/bin/vim";

      pull.rebase = true;
      rebase = {
        autoStash = true;
        autoSquash = true;
      };

      commit = {
        signoff = true;
        template = "${config.home.homeDirectory}/.gitmessage.txt";
      };

      format.signoff = true;

      http.postBuffer = 2048576000;

      credential = {
        "https://github.com" = {
          helper = [
            ""
            "!/usr/bin/env gh auth git-credential"
          ];
        };
        "https://gist.github.com" = {
          helper = [
            ""
            "!/usr/bin/env gh auth git-credential"
          ];
        };
      };

      alias.commits = "commit -s";

      trailer.changeid.key = "Change-Id";
    };
  };
}
