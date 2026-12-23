{ pkgs, ... }:

# 非公開のリポジトリに置いた Docker Compose のサービスを常駐させる、テンプレートのユニット (Issue #980)。
# native の構成だけが読み込む (home.nix)。ここに置くのは起動の仕掛けだけである。どのインスタンスを有効に
# したかは Nix の外に残るので、サービスの側の手順書に書く。
# compose の定義は `restart: "no"` にしておく。起こし直す係は systemd だけにする。
#
# インスタンスを有効にするには、機械の上で、探索パスの中のテンプレートを相対パスで指すリンクを作る。
#   ln -s ../compose-service@.service ~/.config/systemd/user/default.target.wants/compose-service@<フォルダの名前>.service
#   systemctl --user daemon-reload && systemctl --user start compose-service@<フォルダの名前>
# 無効にするには `systemctl --user disable --now compose-service@<フォルダの名前>` を実行する。
# `systemctl --user enable` は使わない。[Install] も、わざと書いていない (理由はユニットの末尾のコメントにある)。
#
# Template unit that keeps Docker Compose services from a private repository running (Issue #980), imported by
# the native profile only (home.nix). Only the start-up mechanism lives here: which instances are enabled stays
# outside Nix and belongs in the runbook of the services. The compose files keep `restart: "no"`: systemd is
# the only thing that restarts a service.
#
# To enable an instance, create on the machine a link that points at the template inside the unit search path
# with a relative path (the two commands above); to disable it, run
# `systemctl --user disable --now compose-service@<folder name>`. Do not use `systemctl --user enable`, and there
# is deliberately no [Install] section (see the comment at the end of the unit).
let
  # %h は home のパスに、%i はインスタンスの名前に、systemd が置き換える。
  # systemd expands %h to the home directory and %i to the instance name.
  serviceDir = "%h/workspace/hexagon-services/%i";
  compose = "${pkgs.docker}/bin/docker compose";
  # tailscale は OS (pacman) が入れる。system の tailscaled と版を揃えるために、Nix の物を使わない。
  # tailscale comes from the OS (pacman); the Nix one is not used so that it matches the system tailscaled.
  tailscale = "/usr/bin/tailscale";
  # 待つ回数と間隔。上限は waitTries × waitInterval 秒になる。
  # Number of tries and the interval; the ceiling is waitTries × waitInterval seconds.
  waitTries = 60;
  waitInterval = 2;

  # user service は、system の docker.service と tailscaled.service に After= で順番を付けられない。
  # サービスは tailnet の IP で待ち受けるので、IP が付く前に起動するとコンテナの起動に失敗する。
  # そこで、Docker のデーモンが応答し、tailnet の IPv4 が付くまで、ここで待つ。
  # A user service cannot order itself after the system docker.service and tailscaled.service. The services
  # listen on the tailnet IP, and a container fails to start while that IP is missing, so wait here until
  # the Docker daemon answers and the tailnet IPv4 address is assigned.
  waitReady = pkgs.writeShellScript "compose-service-wait-ready" ''
    n=0
    while :; do
      missing=""
      ${pkgs.docker}/bin/docker info >/dev/null 2>&1 || missing="the Docker daemon"
      ${tailscale} ip -4 >/dev/null 2>&1 || missing="''${missing:+$missing and }the tailnet IPv4 address"
      [ -z "$missing" ] && exit 0
      n=$((n + 1))
      if [ "$n" -ge ${toString waitTries} ]; then
        echo "compose-service: gave up waiting for $missing after ${toString (waitTries * waitInterval)}s" >&2
        exit 1
      fi
      ${pkgs.coreutils}/bin/sleep ${toString waitInterval}
    done
  '';

  # ExecStopPost は、ExecStartPre が失敗した回にも走る。その回は up を試みていないので、片付けない。片付けると、
  # 手で起動した同じプロジェクトのコンテナを、このユニットが何もしていないのに消してしまう。
  # systemd は、メインのプロセス (up) が始まった回にだけ EXIT_CODE を渡した (systemd 262 で確かめた)。
  # ExecStopPost also runs when ExecStartPre failed. `up` was never attempted then, so nothing is cleaned up:
  # otherwise containers of the same project started by hand would be removed by a unit that did nothing.
  # systemd passed EXIT_CODE only when the main process (`up`) had started (observed with systemd 262).
  cleanUp = pkgs.writeShellScript "compose-service-clean-up" ''
    [ -n "''${EXIT_CODE:-}" ] || exit 0
    exec ${compose} down
  '';
in
{
  systemd.user.services."compose-service@" = {
    Unit = {
      Description = "compose-service: 非公開のリポジトリに置いた compose のサービス (%i) を常駐させる";
      # compose のファイルが無い機械と CI では、失敗にせず、起動を見送る。
      # On machines and CI without the compose file, the start is skipped rather than failed.
      ConditionPathExists = "${serviceDir}/compose.yaml";
    };
    Service = {
      WorkingDirectory = serviceDir;
      ExecStartPre = "${waitReady}";
      # 起動の上限は ExecStartPre の待ちにだけ掛かる (Type=simple)。既定の 90 秒は待ちの上限より短いので、延ばす。
      # The start timeout only covers the wait in ExecStartPre (Type=simple); the default of 90s is shorter
      # than the wait ceiling, so it is raised.
      TimeoutStartSec = waitTries * waitInterval + 30;

      # 前面で動かして、systemd にクライアントの終了を見張らせる。以下は、使い捨ての compose のプロジェクトで
      # 確かめたことである (systemd 262, Docker 29.10.1, Compose 5.8.1)。
      # --abort-on-container-failure: これが無いと、サービスが 1 本の定義では、コンテナが 0 でない終了コードで
      #   落ちても up が 0 で終わり、Restart=on-failure が働かなかった。付けると、up はコンテナの終了コードで
      #   終わる。サービスが複数の定義でも、1 本が落ちた時点で残りを止めて終わる。
      # --no-build: イメージが在るとき、up は Dockerfile を変えた後でも作り直さなかった。イメージが無いときは
      #   up がビルドを始めるので、それを止める。起動の仕掛けはビルドをしない。イメージは手で作る。
      # Run in the foreground so that systemd watches the client exit. The following was checked with throwaway
      # compose projects (systemd 262, Docker 29.10.1, Compose 5.8.1).
      # --abort-on-container-failure: without it, a single-service project whose container exited non-zero made
      #   `up` exit 0, so Restart=on-failure never fired. With it, `up` exits with the container's exit code,
      #   and in a multi-service project it stops the rest as soon as one fails.
      # --no-build: with the image present, `up` did not rebuild even after the Dockerfile changed; with the
      #   image missing it starts a build, which this flag prevents. Starting never builds; images are built
      #   by hand.
      ExecStart = "${compose} up --no-build --abort-on-container-failure";

      # 止めるとき、systemd は up に SIGTERM を送る。up はコンテナを全部止めてから、130 で終わった。
      # 130 を成功に数えないと、止めるたびにユニットが失敗の状態になる。
      # ExecStop に down を書かない。書くと、SIGTERM を無視して 137 で終わるコンテナが在るときに、上の旗が
      # 137 を up の終了コードにして、止めるたびにユニットが失敗の状態になった。
      # 止まった後のコンテナとネットワークは、ExecStopPost の down が消す (up を試みた回だけ。cleanUp を参照)。先頭の `-` は、Docker のデーモンが
      # 先に止まった場合などに、片付けの失敗でユニットを失敗の状態にしないためである。
      # On stop, systemd sends SIGTERM to `up`, which stopped every container and then exited 130; unless 130
      # counts as success, every stop leaves the unit failed. There is deliberately no `down` in ExecStop: with
      # the flag above, a container that ignores SIGTERM and exits 137 made `up` exit 137, failing the unit on
      # every stop. ExecStopPost removes the stopped containers and the network afterwards (only when `up` was
      # attempted, see cleanUp); the leading `-`
      # keeps a failed clean-up (for example when the Docker daemon is already gone) from failing the unit.
      SuccessExitStatus = 130;
      # 130 を成功に数えると、コンテナ自身が 130 で終わったときも成功になり、Restart=on-failure が働かなかった。
      # RestartForceExitStatus を足すと、そのときは起こし直し、`systemctl --user stop` のときは起こし直さなかった。
      # Counting 130 as success also covers a container that itself exits 130, and Restart=on-failure did not
      # fire then. With RestartForceExitStatus that case restarts, while `systemctl --user stop` does not.
      RestartForceExitStatus = 130;
      ExecStopPost = "-${cleanUp}";

      Restart = "on-failure";
      RestartSec = 10;

      # cloudflared.nix と claudia-memory.nix のような制限 (ProtectHome など) は入れていない。Docker のソケットに
      # 届くクライアントはホストの root と同じ力を持つので、クライアントの側を絞っても守れる物が無い。
      # No sandboxing (ProtectHome and the like) as in cloudflared.nix and claudia-memory.nix: a client that can
      # reach the Docker socket is as powerful as root on the host, so restricting the client protects nothing.
    };
    # [Install] を書かない。理由は 2 つで、どちらも確かめた (systemd 262)。
    # 1. home-manager は、WantedBy が在ると default.target.wants/ にテンプレートそのものへのリンクを置く。
    #    systemd はそれを compose-service@default として扱い、`default` という名前のフォルダが在れば、
    #    頼んでいないインスタンスを起動した。
    # 2. このユニットのファイルは Nix のストアへのリンクである。[Install] が在ると、`systemctl --user enable` は
    #    リンクを辿って、ストアのパスを直に指すリンクを 2 本 (インスタンスの名前のユニットと、wants) 作った。
    #    そのインスタンスは、設定を切り替えた後も古い版のユニットを読み続け、古い世代が消されるとリンクが切れる。
    # [Install] が無くても、enable は警告を出しながら、インスタンスの名前のリンクを 1 本作った。wants のリンクは
    # 作らないので起動はしないが、版は古いまま固定される。このユニットに enable を使わない。使ってしまったら、
    # `systemctl --user disable compose-service@<フォルダの名前>` で消す。
    # No [Install] section, for two reasons, both observed (systemd 262).
    # 1. With WantedBy, home-manager links the template itself into default.target.wants/; systemd treats that
    #    as compose-service@default and started that unrequested instance once a folder named `default` existed.
    # 2. The unit file is a link into the Nix store. With [Install], `systemctl --user enable` followed it and
    #    created two links straight to the store path (the instance unit and the wants entry), so the instance
    #    kept reading the old unit after a switch and would dangle once the old generation is collected.
    # Even without [Install], enable warns and still creates the one instance link: nothing starts, since there
    # is no wants entry, but the instance is pinned to the old unit. Do not use enable on this unit; if it was
    # used, remove the link with `systemctl --user disable compose-service@<folder name>`.
  };
}
