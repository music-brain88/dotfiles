{ pkgs, lib, ... }:

# claudia-memory の HTTP の口の常駐 (Issue #911)。native の構成だけが読み込む (home.nix)。
# 待つのは 127.0.0.1 だけで、読み出しのほかに有効にする書き込みは claudia_memory_remember (home/ だけ) と、
# 下書きの置き場に新しいファイルを作るだけの claudia_memory_draft である。
# AgentMemory の外のノートは、Zettelkasten の決めたフォルダの直下だけを読ませる。
# トークンのファイルの作り方と確かめ方は tools/claudia-memory/README.md に書いてある。
# Resident HTTP endpoint of claudia-memory (Issue #911), imported by the native profile only (home.nix).
# It listens on 127.0.0.1 and, besides reading, enables claudia_memory_remember (home/ only) and
# claudia_memory_draft, which only creates new files in the drafts folder.
# Notes outside AgentMemory are served only from directly inside the chosen Zettelkasten folders.
# tools/claudia-memory/README.md covers creating the token file and checking the endpoint.
let
  # %h は systemd が home のパスに置き換える / systemd expands %h to the home directory
  agentMemory = "%h/Documents/Obsidian/AgentMemory";
  tokenFile = "%h/.config/claudia-memory/token";
  # 読ませるノートの親フォルダと、その直下の読ませるフォルダ (探す順)。下書きの置き場も同じ親の下に置く。
  # The parent of the served notes and the folders under it that are served (in lookup order); the drafts
  # folder sits under the same parent.
  zettelkasten = "%h/Documents/Obsidian/Zettelkasten";
  noteFolders = [
    "ResearchNotes"
    "LiteratureNotes"
    "PermanentNotes"
    "ProjectNotes"
  ];
  draftsDir = "${zettelkasten}/FleetingNotes";
  notesArgs = lib.concatMapStringsSep " " (folder: "--notes-folder ${folder}") noteFolders;
  # サービスに見せる、AgentMemory の外のフォルダ (読ませるフォルダと下書きの置き場)。
  # The folders outside AgentMemory shown to the service (the served folders and the drafts folder).
  servedPaths = map (folder: "${zettelkasten}/${folder}") noteFolders ++ [ draftsDir ];
in
{
  systemd.user.services.claudia-memory = {
    Unit = {
      Description = "claudia-memory serve: AgentMemory を HTTP (127.0.0.1) の MCP で読み書きさせる";
      # どちらかが無い機械と CI では、失敗にせず、起動を見送る。
      # On machines and CI lacking either one, the start is skipped rather than failed.
      ConditionPathExists = tokenFile;
      ConditionPathIsDirectory = agentMemory;
      # 読ませるフォルダと下書きの置き場が 1 つでもシンボリックリンクなら、起動を見送る。systemd の bind は
      # リンクを辿ってリンクの先を見せるので、サーバーの中のリンクの検査には、リンクだったことが届かないためである。
      # 無いフォルダはリンクでないので、この条件を通る (bind の `-` で見せないだけになる)。
      # Skip the start when any served folder or the drafts folder is a symlink: the bind follows the link and
      # shows its target, so the server's own symlink check never learns it was a link. A missing folder is not
      # a link, so it passes here (and the `-` on its bind just leaves it out).
      ConditionPathIsSymbolicLink = map (folder: "!${folder}") servedPaths;
    };
    Service = {
      # トークンは LoadCredential で渡す。引数に出るのはパスだけで、値は出ない。
      # The token travels through LoadCredential; only its path shows up in the arguments.
      LoadCredential = "token:${tokenFile}";
      ExecStart = lib.concatStringsSep " " [
        "${pkgs.claudia-memory}/bin/claudia-memory serve --root ${agentMemory} --port 7911"
        "--token-file \${CREDENTIALS_DIRECTORY}/token"
        "--enable claudia_memory_remember --enable claudia_memory_draft"
        "--notes-root ${zettelkasten} ${notesArgs} --drafts-dir ${draftsDir}"
      ];
      Restart = "on-failure";
      RestartSec = 10;
      # 終了コード 2 は、引数かトークンが正しくないことを表す。起動し直しても直らないので、繰り返さない。
      # Exit code 2 means bad arguments or a bad token; restarting cannot fix that, so do not loop.
      RestartPreventExitStatus = 2;

      # 以下の制限は、user service で実際に効くことを systemd-run --user で確かめたものだけである
      # (systemd 262)。IPAddressDeny は user service では効かなかったので、入れていない。
      # home は空に見せて、AgentMemory と、読ませるノートのフォルダ (読み出し専用) と、下書きの置き場だけを見せる。
      # ProtectSystem=strict だけでは、home は書けるままになる。
      # ノートのフォルダと下書きの置き場には `-` を付ける。付けないと、フォルダが無い機械では bind に失敗して
      # (226/NAMESPACE)、Restart=on-failure で起動し直しを繰り返す。付ければ、無いフォルダは見せないだけで起動する。
      # Only restrictions seen to take effect in a user service with systemd-run --user (systemd 262) are listed;
      # IPAddressDeny had no effect there and is left out. The home directory is presented empty except for
      # AgentMemory, the served note folders (read-only) and the drafts folder: ProtectSystem=strict on its own
      # leaves the home directory writable. The note folders and the drafts folder carry `-`: without it a machine
      # lacking a folder fails the bind (226/NAMESPACE) and Restart=on-failure loops; with it the folder is
      # simply not shown and the service starts.
      ProtectSystem = "strict";
      ProtectHome = "tmpfs";
      BindPaths = [
        agentMemory
        "-${draftsDir}"
      ];
      BindReadOnlyPaths = map (folder: "-${zettelkasten}/${folder}") noteFolders;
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
