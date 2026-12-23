#!/usr/bin/env python3
"""資源の使用量 (RAM・VRAM・cgroup・プロセス) を一定の間隔で 1 行の JSON にして標準出力へ書く (Issue #985)。

systemd の user service として動かし、標準出力を journal に流す (nix/modules/resource-recorder.nix)。
目的は、機械が固まって再起動した後に、前回の起動の記録から原因のプロセスを特定できるようにすることである。
標準ライブラリだけを使う。1 回の記録で起動する外部のコマンドは nvidia-smi の 1 回だけで、コンテナの名前を
引き直すときにだけ docker を足す。メモリが足りないときほど fork は失敗しやすいので、/proc と cgroup は直に読む。

Records resource usage (RAM, VRAM, cgroups, processes) as one JSON line per sample on stdout (Issue #985).
Runs as a systemd user service whose stdout goes to the journal (nix/modules/resource-recorder.nix), so that
after a freeze and a reboot the previous boot's records name the process responsible. Standard library only:
a sample spawns nvidia-smi once, plus docker only when container names must be looked up again. /proc and the
cgroup tree are read directly because forking is what fails first when memory runs out.
"""

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import time
import xml.etree.ElementTree as ET
from pathlib import Path

SCHEMA_VERSION = 1
MIB = 1024 * 1024
DOCKER_SCOPE = re.compile(r"docker-([0-9a-f]{64})\.scope")


def parse_meminfo(text):
  """/proc/meminfo から RAM の合計・空き・使用率を取る。 / RAM total, available and used percentage."""
  kb = {}
  for line in text.splitlines():
    key, _, rest = line.partition(":")
    fields = rest.split()
    if fields and fields[0].isdigit():
      kb[key] = int(fields[0])
  total = kb.get("MemTotal", 0)
  avail = kb.get("MemAvailable", 0)
  ram = {
    "total_mb": total // 1024,
    "avail_mb": avail // 1024,
    "used_pct": round(100 * (total - avail) / total, 1) if total else 0.0,
  }
  if kb.get("SwapTotal"):
    ram["swap_used_mb"] = (kb["SwapTotal"] - kb.get("SwapFree", 0)) // 1024
  return ram


def parse_psi(text):
  """/proc/pressure/memory から、直近 10 秒の some と full を取る。 / The 10-second some and full averages."""
  psi = {}
  for line in text.splitlines():
    kind, _, rest = line.partition(" ")
    found = re.search(r"avg10=([0-9.]+)", rest)
    if kind in ("some", "full") and found:
      psi[f"{kind}10"] = float(found.group(1))
  return psi


def _mib(node, tag):
  """`<tag>123 MiB</tag>` の数を返す。値が無いか N/A なら None。 / None when missing or N/A."""
  text = (node.findtext(tag) or "").split()
  return int(text[0]) if text and text[0].isdigit() else None


def parse_gpu_xml(text):
  """`nvidia-smi -q -x` の出力から、GPU ごとの VRAM と、プロセスごとの VRAM を取る。

  使用率は total - free で数える。used はドライバが予約した分を含まないので、used だけで数えると、
  プロセスが実際に確保できる量より空きが多く見える。
  Per-GPU and per-process VRAM from `nvidia-smi -q -x`. The percentage is total - free: `used` leaves out
  what the driver reserves, so it overstates how much a process can still allocate.
  """
  gpus = []
  for index, gpu in enumerate(ET.fromstring(text).iter("gpu")):
    usage = gpu.find("fb_memory_usage")
    if usage is None:
      continue
    total, free = _mib(usage, "total"), _mib(usage, "free")
    if not total or free is None:
      continue
    procs = []
    for info in gpu.iter("process_info"):
      pid = info.findtext("pid") or ""
      if not pid.isdigit():
        continue
      name = (info.findtext("process_name") or "").split(" ")[0]
      procs.append({
        "pid": int(pid),
        "name": os.path.basename(name)[:40],
        "type": info.findtext("type") or "",
        "mb": _mib(info, "used_memory") or 0,
      })
    procs.sort(key=lambda p: -p["mb"])
    gpus.append({
      "idx": index,
      "total_mb": total,
      "free_mb": free,
      "used_pct": round(100 * (total - free) / total, 1),
      "procs": procs,
    })
  return gpus


def read_text(path):
  """読めないファイルは空として扱う。プロセスと cgroup は、読んでいる間に消える。

  UTF-8 として読めないバイトは置き換える。comm は 15 バイトで切られるので、多バイトの名前は途中で切れる。
  そこで例外を出すと、そのプロセスが上位に居る間、記録が 1 行も出なくなる。
  Vanished files read as empty. Undecodable bytes are replaced: comm is cut at 15 bytes, which can split a
  multibyte name, and raising there would stop every sample while that process stays in the top list.
  """
  try:
    return Path(path).read_text(encoding="utf-8", errors="replace")
  except OSError:
    return ""


def unit_of(proc_root, pid):
  """プロセスが属する cgroup の名前 (ユニットの名前) を返す。

  パスの途中に Docker のコンテナの scope が在れば、それを返す。コンテナの中のプロセスは、scope の下の子の
  cgroup に居ることがある。末尾の名前だけを返すと、コンテナの名前に直せない。それ以外は末尾の名前を返す。
  The cgroup (unit) a process belongs to: the Docker container scope when one appears anywhere in the path,
  since a process in a container can sit in a child cgroup below the scope and the last component alone
  could not be mapped to the container name; otherwise the last path component.
  """
  for line in read_text(Path(proc_root) / str(pid) / "cgroup").splitlines():
    if line.startswith("0::"):
      parts = line[3:].rstrip("/").split("/")
      scopes = [part for part in parts if DOCKER_SCOPE.fullmatch(part)]
      return scopes[-1] if scopes else parts[-1]
  return ""


class ContainerNames:
  """Docker のコンテナの ID を名前に直す。知らない ID を見たときだけ、間を空けて docker に聞き直す。

  Maps Docker container IDs to names, asking docker again only on an unknown ID and not more often than
  `min_refresh` seconds.
  """

  def __init__(self, docker, min_refresh=30.0, run=subprocess.run, clock=time.monotonic):
    self.docker, self.min_refresh, self.run, self.clock = docker, min_refresh, run, clock
    self.names, self.refreshed_at = {}, None

  def refresh(self):
    self.refreshed_at = self.clock()
    try:
      out = self.run(
        [self.docker, "ps", "--no-trunc", "--format", "{{.ID}}\t{{.Names}}"],
        capture_output=True, text=True, timeout=5, check=True,
      ).stdout
    except (OSError, subprocess.SubprocessError):
      return
    self.names = dict(line.split("\t", 1) for line in out.splitlines() if "\t" in line)

  def label(self, unit):
    """`docker-<id>.scope` を `docker:<名前>` に直す。それ以外の名前はそのまま返す。 / Other names pass through."""
    found = DOCKER_SCOPE.fullmatch(unit)
    if not found:
      return unit
    cid = found.group(1)
    stale = self.refreshed_at is None or self.clock() - self.refreshed_at >= self.min_refresh
    if cid not in self.names and self.docker and stale:
      self.refresh()
    return f"docker:{self.names.get(cid, cid[:12])}"


def cgroup_candidates(cgroup_root, uid):
  """RAM を名指す単位にする cgroup を列挙する。親と子を両方数えないように、決めた階層だけを見る。

  system のサービス、ログインのセッション、user manager の下のアプリが対象である。
  The cgroups that RAM is attributed to, at fixed levels so that a parent and its children are never both
  counted: system services, login sessions and the apps under the user manager.
  """
  root = Path(cgroup_root)
  user = root / "user.slice" / f"user-{uid}.slice"
  manager = user / f"user@{uid}.service"
  patterns = [(root / "system.slice", "*"), (root / "machine.slice", "*"), (user, "session-*.scope")]
  patterns += [(manager / slice_name, "*") for slice_name in ("app.slice", "session.slice", "background.slice")]
  for parent, pattern in patterns:
    try:
      children = sorted(parent.glob(pattern))
    except OSError:
      continue
    for child in children:
      if (child / "memory.current").is_file():
        yield child


def sample_cgroups(cgroup_root, uid, names, top):
  """cgroup を、追い出せないメモリ (anon + shmem) の多い順に並べる。

  memory.current はページキャッシュを含む。キャッシュは追い出せるので、それで並べると原因でない cgroup が上に来る。
  cgroups ordered by memory that cannot be dropped (anon + shmem). memory.current includes the page cache,
  which is reclaimable and would put innocent cgroups on top.
  """
  rows = []
  for path in cgroup_candidates(cgroup_root, uid):
    stat = dict(line.split(" ", 1) for line in read_text(path / "memory.stat").splitlines() if " " in line)
    current = read_text(path / "memory.current").strip()
    try:
      anon, shmem = int(stat.get("anon", 0)), int(stat.get("shmem", 0))
      rows.append({
        "name": names.label(path.name),
        "anon_mb": anon // MIB,
        "shmem_mb": shmem // MIB,
        "cur_mb": int(current or 0) // MIB,
      })
    except ValueError:
      continue
  rows.sort(key=lambda r: -(r["anon_mb"] + r["shmem_mb"]))
  return rows[:top]


def sample_procs(proc_root, names, top, page_size):
  """プロセスを RSS の多い順に並べる。コマンドラインは、引数に秘密が入ることがあるので記録しない。

  Processes ordered by RSS. Command lines are not recorded because arguments can carry secrets.
  """
  rss = []
  for entry in os.scandir(proc_root):
    if entry.name.isdigit():
      fields = read_text(Path(entry.path) / "statm").split()
      if len(fields) > 1 and fields[1].isdigit() and int(fields[1]):
        rss.append((int(fields[1]), int(entry.name)))
  rss.sort(reverse=True)
  return [
    {
      "pid": pid,
      "comm": read_text(Path(proc_root) / str(pid) / "comm").strip(),
      "rss_mb": pages * page_size // MIB,
      "unit": names.label(unit_of(proc_root, pid)),
    }
    for pages, pid in rss[:top]
  ]


def exceeded(sample, limits):
  """閾値を超えた値の名前を返す。 / Names of the values over their thresholds."""
  why = []
  if sample["ram"]["used_pct"] >= limits["ram_pct"]:
    why.append("ram")
  if sample.get("psi", {}).get("some10", 0.0) >= limits["psi_some10"]:
    why.append("psi")
  if any(gpu["used_pct"] >= limits["vram_pct"] for gpu in sample.get("gpu", [])):
    why.append("vram")
  return why


class Pacer:
  """記録の間隔を決める。閾値を超えたら短い間隔にし、下回ってからも hold 秒は短いままにする。

  hold は、値が閾値の前後を行き来するときに、間隔の切り替えが続くのを防ぐ。
  Chooses the interval: fast while any threshold is exceeded and for `hold` seconds afterwards, so that a
  value hovering around its threshold does not flip the interval back and forth.
  """

  def __init__(self, normal, fast, hold):
    self.normal, self.fast, self.hold = normal, fast, hold
    self.last_exceeded_at = None

  def step(self, why, now):
    """(間隔の種類, 次の記録までの秒数) を返す。 / Returns (mode, seconds until the next sample)."""
    if why:
      self.last_exceeded_at = now
    holding = self.last_exceeded_at is not None and now - self.last_exceeded_at < self.hold
    return ("fast", self.fast) if why or holding else ("normal", self.normal)


def collect(args, names, run=subprocess.run):
  """1 回の記録を組み立てる。取れなかった値は省き、理由を err に入れて、残りを記録する。

  Builds one sample. A value that cannot be read is left out with its reason in `err`; the rest is recorded.
  """
  sample = {"v": SCHEMA_VERSION, "ram": parse_meminfo(read_text(Path(args.proc_root) / "meminfo"))}
  errors = []
  psi = parse_psi(read_text(Path(args.proc_root) / "pressure" / "memory"))
  if psi:
    sample["psi"] = psi
  if args.nvidia_smi:
    try:
      xml = run([args.nvidia_smi, "-q", "-x"], capture_output=True, text=True, timeout=10, check=True).stdout
      sample["gpu"] = parse_gpu_xml(xml)
      for gpu in sample["gpu"]:
        for proc in gpu["procs"]:
          proc["unit"] = names.label(unit_of(args.proc_root, proc["pid"]))
        del gpu["procs"][args.top:]
    except (OSError, subprocess.SubprocessError, ET.ParseError) as error:
      errors.append(f"gpu: {type(error).__name__}")
  for key, read in (
    ("cg", lambda: sample_cgroups(args.cgroup_root, args.uid, names, args.top)),
    ("procs", lambda: sample_procs(args.proc_root, names, args.top, args.page_size)),
  ):
    try:
      sample[key] = read()
    except OSError as error:
      errors.append(f"{key}: {type(error).__name__}")
  if errors:
    sample["err"] = errors
  return sample


def parse_args(argv):
  parser = argparse.ArgumentParser(description=__doc__.split("\n", 1)[0])
  parser.add_argument("--normal-interval", type=float, default=60.0, help="ふだんの間隔 (秒)")
  parser.add_argument("--fast-interval", type=float, default=5.0, help="閾値を超えている間の間隔 (秒)")
  parser.add_argument("--hold", type=float, default=60.0, help="閾値を下回ってから短い間隔を続ける秒数")
  parser.add_argument("--ram-pct", type=float, default=90.0, help="RAM の使用率の閾値 (%%)")
  parser.add_argument("--vram-pct", type=float, default=97.0, help="VRAM の使用率の閾値 (%%)")
  parser.add_argument("--psi-some10", type=float, default=10.0, help="メモリの PSI (some avg10) の閾値")
  parser.add_argument("--top", type=int, default=8, help="cgroup とプロセスを上位の何件まで記録するか")
  parser.add_argument("--once", action="store_true", help="1 回だけ記録して終わる")
  parser.add_argument("--nvidia-smi", default=shutil.which("nvidia-smi"), help="無ければ VRAM を省く")
  parser.add_argument("--docker", default=shutil.which("docker"), help="無ければコンテナを ID で記録する")
  parser.add_argument("--proc-root", default="/proc")
  parser.add_argument("--cgroup-root", default="/sys/fs/cgroup")
  args = parser.parse_args(argv)
  args.uid = os.getuid()
  args.page_size = os.sysconf("SC_PAGE_SIZE")
  return args


def main(argv=None):
  args = parse_args(argv)
  limits = {"ram_pct": args.ram_pct, "vram_pct": args.vram_pct, "psi_some10": args.psi_some10}
  names = ContainerNames(args.docker)
  pacer = Pacer(args.normal_interval, args.fast_interval, args.hold)
  while True:
    sample = collect(args, names)
    why = exceeded(sample, limits)
    sample["mode"], interval = pacer.step(why, time.monotonic())
    if why:
      sample["why"] = why
    # 行の先頭の <N> は、journald が優先度として読む (sd-daemon の形式)。閾値を超えた記録は warning にする。
    # journald reads the leading <N> as the priority (sd-daemon format); samples over a threshold are warnings.
    print(f"<{4 if why else 6}>" + json.dumps(sample, ensure_ascii=False, separators=(",", ":")), flush=True)
    if args.once:
      return 0
    time.sleep(interval)


if __name__ == "__main__":
  sys.exit(main())
