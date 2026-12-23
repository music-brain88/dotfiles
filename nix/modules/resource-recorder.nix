{ lib, pkgs, ... }:

# 資源の使用量 (RAM・VRAM・cgroup・プロセス) を journal に記録する user service (Issue #985)。
# native の構成だけが読み込む (home.nix)。目的は、機械が固まって再起動した後に、前回の起動の記録から
# 原因のプロセスを特定できるようにすることである。固まる前に知らせる表示と通知は、ここでは扱わない。
# 記録の読み方は docs/how-to/investigate-resource-exhaustion.md に書いてある。
#
# User service that records resource usage (RAM, VRAM, cgroups, processes) in the journal (Issue #985),
# imported by the native profile only (home.nix). After a freeze and a reboot, the previous boot's records
# name the process responsible. Warning before a freeze is out of scope here. How to read the records:
# docs/how-to/investigate-resource-exhaustion.md.
let
  recorder = ../../tools/resource_recorder/resource_recorder.py;
in
{
  systemd.user.services.resource-recorder = {
    Unit.Description = "resource-recorder: RAM・VRAM・cgroup・プロセスの使用量を journal に記録する";
    Service = {
      # -I は、環境変数とカレントディレクトリからモジュールを読ませない。-B は __pycache__ を作らせない。
      # 間隔と閾値は、スクリプトの既定値を使う (ふだん 60 秒、閾値を超えている間は 5 秒)。
      # VRAM の閾値の既定値は 97% である。モデルを GPU に載せたままのサービスが動いていると、ふだんの使用率が
      # 94% 台になる機械で決めた。95% にすると、ふだんから短い間隔に入ったままになる。
      # -I keeps Python from loading modules through the environment or the current directory; -B writes no
      # __pycache__. Intervals and thresholds are the script's defaults (60s normally, 5s over a threshold).
      # The default VRAM threshold is 97%, chosen on a machine that idles around 94% while a service keeps its
      # model on the GPU: at 95% the recorder would stay in the fast interval all the time.
      ExecStart = "${pkgs.python3}/bin/python3 -I -B ${recorder}";
      # nvidia-smi は OS (pacman) の物を /usr/bin から使う。ドライバと版を揃えるために、Nix の物を使わない。
      # 見つからない機械では、スクリプトが VRAM の値を省いて動き続ける。
      # docker は、コンテナの ID を名前に直すのに使う。届かないときは、ID の先頭を記録する。
      # nvidia-smi is the OS (pacman) one from /usr/bin, so that it matches the driver; where it is missing the
      # script leaves VRAM out and keeps running. docker maps container IDs to names; when it cannot be
      # reached, the head of the ID is recorded instead.
      Environment = [ "PATH=${lib.makeBinPath [ pkgs.docker ]}:/usr/bin" ];
      # 記録を `journalctl --user -t resource-recorder` で引けるように、識別子を固定する。
      # A fixed identifier, so that `journalctl --user -t resource-recorder` finds the records.
      SyslogIdentifier = "resource-recorder";
      # 記録する係は、止まった理由に関わらず起こし直す。記録の無い時間を作らないためである。
      # Restart whatever the reason: a gap in the records is what this service exists to prevent.
      Restart = "always";
      RestartSec = 10;
    };
    Install.WantedBy = [ "default.target" ];
  };
}
