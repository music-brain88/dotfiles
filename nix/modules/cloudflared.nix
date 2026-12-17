{ lib, pkgs, ... }:

# Cloudflare Tunnel のクライアントの常駐 (Issue #911)。native の構成だけが読み込む (home.nix)。
# claudia-memory の HTTP の口 (127.0.0.1:7911) の前段である。トンネルは Cloudflare の画面で管理し、
# ホスト名と転送先は画面の側が持つ。この機械に置くのは、トンネルのトークンのファイル 1 つだけである。
# 画面での作り方と、止め方と戻し方は tools/claudia-memory/README.md に書いてある。
# Resident Cloudflare Tunnel client (Issue #911), imported by the native profile only (home.nix). It fronts
# the HTTP endpoint of claudia-memory (127.0.0.1:7911). The tunnel is remotely managed: the dashboard holds
# the hostname and the origin, and this machine holds nothing but the tunnel token file.
# tools/claudia-memory/README.md covers creating, stopping and restoring the tunnel.
let
  # %h は systemd が home のパスに置き換える / systemd expands %h to the home directory
  tokenFile = "%h/.config/cloudflared/claudia-memory-token";
  minVersion = "2026.10.2";
in
{
  assertions = [
    {
      # これより前の版は、鍵の弱い eMudhra の中間証明書を信頼する (Issue #911)。
      # Older versions trust an eMudhra intermediate certificate with a weak key (Issue #911).
      assertion = lib.versionAtLeast pkgs.cloudflared.version minVersion;
      message = "cloudflared ${pkgs.cloudflared.version} is older than ${minVersion}, the minimum set in Issue #911.";
    }
  ];

  systemd.user.services.cloudflared = {
    Unit = {
      Description = "cloudflared: claudia-memory の HTTP の口へ要求を運ぶ Cloudflare Tunnel";
      # トークンのファイルが無い機械と CI では、失敗にせず、起動を見送る。
      # On machines and CI without the token file, the start is skipped rather than failed.
      ConditionPathExists = tokenFile;
    };
    Service = {
      # トークンは LoadCredential で渡す。引数に出るのはパスだけで、値は出ない。
      # The token travels through LoadCredential; only its path shows up in the arguments.
      LoadCredential = "token:${tokenFile}";
      # --loglevel を debug にしない。debug は要求のヘッダーを全部記録するので、Authorization の値が
      # ジャーナルに残る。版は Nix が決めるので、自動更新は切る。
      # Never set --loglevel to debug: it logs every request header, which would leave the Authorization
      # value in the journal. Nix pins the version, so self-updating is off.
      ExecStart = "${pkgs.cloudflared}/bin/cloudflared tunnel --no-autoupdate --loglevel info run --token-file \${CREDENTIALS_DIRECTORY}/token";
      Restart = "on-failure";
      RestartSec = 10;

      # 以下の制限の下で、cloudflared の起動時の接続の検査が、トークン無しで本物のエッジまで QUIC と HTTP/2 で
      # 届くことを、systemd-run --user で確かめた (systemd 262, cloudflared 2026.11.1)。トンネルの登録と、要求が
      # 流れている間の動きは確かめていないので、メモリとタスク数の上限は入れていない。
      # home は空に見せる。トークンは LoadCredential が渡すので、home を読む必要は無い。
      # Under these restrictions, the connectivity pre-checks of cloudflared reached the real edge over both QUIC
      # and HTTP/2 without a token (systemd-run --user, systemd 262, cloudflared 2026.11.1). Registering a tunnel
      # and carrying live traffic were not tested, so no memory or task limits are set. The home directory is
      # presented empty: LoadCredential delivers the token, so nothing there needs to be read.
      ProtectSystem = "strict";
      ProtectHome = "tmpfs";
      PrivateTmp = true;
      NoNewPrivileges = true;
      RestrictAddressFamilies = "AF_INET AF_INET6";
      RestrictNamespaces = true;
      LockPersonality = true;
      SystemCallFilter = "@system-service";
      SystemCallErrorNumber = "EPERM";
    };
    Install.WantedBy = [ "default.target" ];
  };
}
