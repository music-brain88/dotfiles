{ pkgs, ... }:

# claudia-memory の HTTP の口の常駐 (Issue #911)。native の構成だけが読み込む (home.nix)。
# 待つのは 127.0.0.1 だけで、読み出しのほかに有効にする書き込みは claudia_memory_remember (home/ だけ) である。
# トークンのファイルの作り方と確かめ方は tools/claudia-memory/README.md に書いてある。
# Resident HTTP endpoint of claudia-memory (Issue #911), imported by the native profile only (home.nix).
# It listens on 127.0.0.1 and, besides reading, enables claudia_memory_remember (home/ only).
# tools/claudia-memory/README.md covers creating the token file and checking the endpoint.
let
  # %h は systemd が home のパスに置き換える / systemd expands %h to the home directory
  agentMemory = "%h/Documents/Obsidian/AgentMemory";
  tokenFile = "%h/.config/claudia-memory/token";
in
{
  systemd.user.services.claudia-memory = {
    Unit = {
      Description = "claudia-memory serve: AgentMemory を HTTP (127.0.0.1) の MCP で読み書きさせる";
      # どちらかが無い機械と CI では、失敗にせず、起動を見送る。
      # On machines and CI lacking either one, the start is skipped rather than failed.
      ConditionPathExists = tokenFile;
      ConditionPathIsDirectory = agentMemory;
    };
    Service = {
      # トークンは LoadCredential で渡す。引数に出るのはパスだけで、値は出ない。
      # The token travels through LoadCredential; only its path shows up in the arguments.
      LoadCredential = "token:${tokenFile}";
      ExecStart = "${pkgs.claudia-memory}/bin/claudia-memory serve --root ${agentMemory} --port 7911 --token-file \${CREDENTIALS_DIRECTORY}/token --enable claudia_memory_remember";
      Restart = "on-failure";
      RestartSec = 10;
      # 終了コード 2 は、引数かトークンが正しくないことを表す。起動し直しても直らないので、繰り返さない。
      # Exit code 2 means bad arguments or a bad token; restarting cannot fix that, so do not loop.
      RestartPreventExitStatus = 2;

      # 以下の制限は、user service で実際に効くことを systemd-run --user で確かめたものだけである
      # (systemd 262)。IPAddressDeny は user service では効かなかったので、入れていない。
      # home は空に見せて、AgentMemory だけを見せる。ProtectSystem=strict だけでは、home は書けるままになる。
      # Only restrictions seen to take effect in a user service with systemd-run --user (systemd 262) are listed;
      # IPAddressDeny had no effect there and is left out. The home directory is presented empty except for
      # AgentMemory: ProtectSystem=strict on its own leaves the home directory writable.
      ProtectSystem = "strict";
      ProtectHome = "tmpfs";
      BindPaths = agentMemory;
      PrivateTmp = true;
      NoNewPrivileges = true;
      RestrictAddressFamilies = "AF_INET";
      RestrictNamespaces = true;
      LockPersonality = true;
      SystemCallFilter = "@system-service";
      SystemCallErrorNumber = "EPERM";
      MemoryMax = "256M";
      TasksMax = 64;
    };
    Install.WantedBy = [ "default.target" ];
  };
}
