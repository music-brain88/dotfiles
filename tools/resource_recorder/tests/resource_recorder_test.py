"""resource_recorder.py のテスト。一時ディレクトリに作った偽の /proc と cgroup だけを読み、実機の値は読まない。

Tests for resource_recorder.py. They read only a fake /proc and cgroup tree in a temporary directory.
"""

import argparse
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import resource_recorder as rr  # noqa: E402

CID = "ab" * 32
GPU_XML = """<nvidia_smi_log><gpu>
<fb_memory_usage><total>8192 MiB</total><reserved>396 MiB</reserved><used>7757 MiB</used><free>39 MiB</free></fb_memory_usage>
<bar1_memory_usage><total>256 MiB</total><used>33 MiB</used><free>223 MiB</free></bar1_memory_usage>
<processes>
<process_info><pid>10</pid><type>G</type><process_name>Hyprland</process_name><used_memory>113 MiB</used_memory></process_info>
<process_info><pid>20</pid><type>C</type><process_name>/usr/local/bin/python app.py --token s3cret</process_name><used_memory>6461 MiB</used_memory></process_info>
<process_info><pid>30</pid><type>G</type><process_name>gone</process_name><used_memory>N/A</used_memory></process_info>
</processes></gpu></nvidia_smi_log>"""


def write(path, text):
  path.parent.mkdir(parents=True, exist_ok=True)
  path.write_text(text)


class FakeNames:
  def label(self, unit):
    return unit


class ParseTest(unittest.TestCase):
  def test_meminfo_uses_available_not_free(self):
    ram = rr.parse_meminfo("MemTotal: 64000000 kB\nMemFree: 100 kB\nMemAvailable: 3200000 kB\nSwapTotal: 0 kB\n")
    self.assertEqual(ram, {"total_mb": 62500, "avail_mb": 3125, "used_pct": 95.0})

  def test_meminfo_reports_swap_only_when_present(self):
    ram = rr.parse_meminfo("MemTotal: 1024 kB\nMemAvailable: 512 kB\nSwapTotal: 4096 kB\nSwapFree: 1024 kB\n")
    self.assertEqual(ram["swap_used_mb"], 3)

  def test_meminfo_empty_does_not_divide_by_zero(self):
    self.assertEqual(rr.parse_meminfo("")["used_pct"], 0.0)

  def test_psi(self):
    text = "some avg10=12.50 avg60=1.00 avg300=0.10 total=1\nfull avg10=3.25 avg60=0.00 avg300=0.00 total=1\n"
    self.assertEqual(rr.parse_psi(text), {"some10": 12.5, "full10": 3.25})

  def test_gpu_percentage_counts_reserved_memory(self):
    (gpu,) = rr.parse_gpu_xml(GPU_XML)
    self.assertEqual((gpu["total_mb"], gpu["free_mb"], gpu["used_pct"]), (8192, 39, 99.5))

  def test_gpu_processes_sorted_and_stripped_of_arguments(self):
    (gpu,) = rr.parse_gpu_xml(GPU_XML)
    self.assertEqual(
      gpu["procs"],
      [
        {"pid": 20, "name": "python", "type": "C", "mb": 6461},
        {"pid": 10, "name": "Hyprland", "type": "G", "mb": 113},
        {"pid": 30, "name": "gone", "type": "G", "mb": 0},
      ],
    )


class ContainerNamesTest(unittest.TestCase):
  def make(self, outputs, clock):
    calls = []

    def run(cmd, **kwargs):
      calls.append(cmd)
      out = outputs.pop(0)
      if isinstance(out, Exception):
        raise out
      return subprocess.CompletedProcess(cmd, 0, stdout=out)

    return rr.ContainerNames("docker", min_refresh=30, run=run, clock=lambda: clock[0]), calls

  def test_resolves_name_and_passes_other_units_through(self):
    names, calls = self.make([f"{CID}\tweb\n"], [0])
    self.assertEqual(names.label(f"docker-{CID}.scope"), "docker:web")
    self.assertEqual(names.label("session-2.scope"), "session-2.scope")
    self.assertEqual(names.label(f"docker-{CID}.scope"), "docker:web")
    self.assertEqual(len(calls), 1)

  def test_unknown_id_falls_back_to_short_id_and_is_rate_limited(self):
    clock = [0]
    names, calls = self.make(["", f"{CID}\tweb\n"], clock)
    self.assertEqual(names.label(f"docker-{CID}.scope"), f"docker:{CID[:12]}")
    clock[0] = 29
    self.assertEqual(names.label(f"docker-{CID}.scope"), f"docker:{CID[:12]}")
    self.assertEqual(len(calls), 1)
    clock[0] = 30
    self.assertEqual(names.label(f"docker-{CID}.scope"), "docker:web")

  def test_docker_failure_keeps_recording(self):
    names, _ = self.make([subprocess.TimeoutExpired("docker", 5)], [0])
    self.assertEqual(names.label(f"docker-{CID}.scope"), f"docker:{CID[:12]}")

  def test_without_docker_never_runs_it(self):
    names = rr.ContainerNames(None, run=lambda *a, **k: self.fail("docker was run"))
    self.assertEqual(names.label(f"docker-{CID}.scope"), f"docker:{CID[:12]}")


class TreeTest(unittest.TestCase):
  def setUp(self):
    self.tmp = tempfile.TemporaryDirectory()
    self.addCleanup(self.tmp.cleanup)
    self.root = Path(self.tmp.name)

  def cgroup(self, rel, anon_mb, shmem_mb=0, cache_mb=0):
    base = self.root / "cg" / rel
    write(base / "memory.stat", f"anon {anon_mb * rr.MIB}\nfile {cache_mb * rr.MIB}\nshmem {shmem_mb * rr.MIB}\n")
    write(base / "memory.current", f"{(anon_mb + shmem_mb + cache_mb) * rr.MIB}\n")

  def proc(self, pid, comm, rss_pages, cgroup):
    base = self.root / "proc" / str(pid)
    write(base / "statm", f"999 {rss_pages} 1 1 0 1 0\n")
    write(base / "comm", comm + "\n")
    write(base / "cgroup", f"0::{cgroup}\n")

  def test_cgroups_ranked_by_unreclaimable_memory_at_fixed_levels(self):
    user = "user.slice/user-1000.slice"
    self.cgroup("system.slice/clamav-daemon.service", anon_mb=100, cache_mb=9000)
    self.cgroup(f"system.slice/docker-{CID}.scope", anon_mb=500, shmem_mb=2000)
    self.cgroup(f"{user}/session-2.scope", anon_mb=4000)
    self.cgroup(f"{user}/user@1000.service/app.slice/app-foo.scope", anon_mb=300)
    # 親と、対象でない利用者の cgroup は数えない。 / Parents and another user's cgroups are not counted.
    self.cgroup("system.slice", anon_mb=99999)
    self.cgroup(f"{user}/user@1000.service", anon_mb=99999)
    self.cgroup("user.slice/user-1001.slice/session-9.scope", anon_mb=99999)
    rows = rr.sample_cgroups(self.root / "cg", 1000, FakeNames(), top=3)
    self.assertEqual(
      [(r["name"], r["anon_mb"], r["shmem_mb"], r["cur_mb"]) for r in rows],
      [("session-2.scope", 4000, 0, 4000), (f"docker-{CID}.scope", 500, 2000, 2500), ("app-foo.scope", 300, 0, 300)],
    )

  def test_missing_cgroup_tree_yields_nothing(self):
    self.assertEqual(rr.sample_cgroups(self.root / "nowhere", 1000, FakeNames(), top=3), [])

  def test_procs_ranked_by_rss_with_unit_and_without_cmdline(self):
    self.proc(1, "small", 10, "/init.scope")
    self.proc(2, "python", 512, f"/system.slice/docker-{CID}.scope")
    self.proc(3, "claude", 256, "/user.slice/user-1000.slice/session-2.scope")
    write(self.root / "proc" / "4" / "statm", "0 0 0 0 0 0 0\n")  # カーネルスレッド / kernel thread
    write(self.root / "proc" / "meminfo", "MemTotal: 1 kB\n")
    rows = rr.sample_procs(self.root / "proc", FakeNames(), top=2, page_size=4096)
    self.assertEqual(
      rows,
      [
        {"pid": 2, "comm": "python", "rss_mb": 2, "unit": f"docker-{CID}.scope"},
        {"pid": 3, "comm": "claude", "rss_mb": 1, "unit": "session-2.scope"},
      ],
    )

  def test_unit_of_process_in_a_child_cgroup_of_a_container_is_the_container(self):
    self.proc(5, "worker", 1, f"/system.slice/docker-{CID}.scope/system.slice/worker.service")
    self.proc(6, "bash", 1, "/user.slice/user-1000.slice/session-2.scope")
    write(self.root / "proc" / "8" / "cgroup", "0::/\n")
    self.assertEqual(rr.unit_of(self.root / "proc", 5), f"docker-{CID}.scope")
    self.assertEqual(rr.unit_of(self.root / "proc", 6), "session-2.scope")
    self.assertEqual(rr.unit_of(self.root / "proc", 8), "")
    self.assertEqual(rr.unit_of(self.root / "proc", 999), "")

  def test_proc_name_that_is_not_utf8_does_not_stop_the_sample(self):
    self.proc(7, "x", 100, "/init.scope")
    # 15 バイトで切られて、多バイトの文字が途中で終わった comm。 / comm cut mid-character at 15 bytes.
    (self.root / "proc" / "7" / "comm").write_bytes("記録する係の名".encode()[:14] + b"\n")
    (row,) = rr.sample_procs(self.root / "proc", FakeNames(), top=1, page_size=4096)
    self.assertEqual(row["comm"], "記録する\ufffd")

  def args(self, nvidia_smi):
    return argparse.Namespace(
      proc_root=self.root / "proc", cgroup_root=self.root / "cg", uid=1000, top=1, page_size=4096,
      nvidia_smi=nvidia_smi,
    )

  def test_collect_without_gpu_omits_it(self):
    write(self.root / "proc" / "meminfo", "MemTotal: 1000 kB\nMemAvailable: 500 kB\n")
    sample = rr.collect(self.args(None), FakeNames(), run=lambda *a, **k: self.fail("nvidia-smi was run"))
    self.assertEqual(sample["ram"]["used_pct"], 50.0)
    self.assertNotIn("gpu", sample)
    self.assertNotIn("psi", sample)
    self.assertNotIn("err", sample)

  def test_collect_attributes_gpu_processes_to_units_and_trims_to_top(self):
    write(self.root / "proc" / "meminfo", "MemTotal: 1000 kB\nMemAvailable: 500 kB\n")
    self.proc(20, "python", 1, f"/system.slice/docker-{CID}.scope")
    run = lambda cmd, **k: subprocess.CompletedProcess(cmd, 0, stdout=GPU_XML)  # noqa: E731
    sample = rr.collect(self.args("nvidia-smi"), FakeNames(), run=run)
    self.assertEqual(
      sample["gpu"][0]["procs"],
      [{"pid": 20, "name": "python", "type": "C", "mb": 6461, "unit": f"docker-{CID}.scope"}],
    )

  def test_collect_records_the_rest_when_nvidia_smi_fails(self):
    write(self.root / "proc" / "meminfo", "MemTotal: 1000 kB\nMemAvailable: 500 kB\n")

    def run(cmd, **kwargs):
      raise subprocess.TimeoutExpired(cmd, 10)

    sample = rr.collect(self.args("nvidia-smi"), FakeNames(), run=run)
    self.assertEqual(sample["err"], ["gpu: TimeoutExpired"])
    self.assertIn("procs", sample)


class PolicyTest(unittest.TestCase):
  LIMITS = {"ram_pct": 90.0, "vram_pct": 95.0, "psi_some10": 10.0}

  def sample(self, ram=10.0, psi=None, vram=()):
    sample = {"ram": {"used_pct": ram}, "gpu": [{"used_pct": pct} for pct in vram]}
    if psi is not None:
      sample["psi"] = {"some10": psi}
    return sample

  def test_nothing_exceeded(self):
    self.assertEqual(rr.exceeded(self.sample(ram=89.9, psi=9.9, vram=[94.9]), self.LIMITS), [])

  def test_each_threshold_is_named(self):
    self.assertEqual(rr.exceeded(self.sample(ram=90.0, psi=10.0, vram=[10.0, 95.0]), self.LIMITS), ["ram", "psi", "vram"])

  def test_missing_psi_and_gpu_are_not_exceeded(self):
    self.assertEqual(rr.exceeded({"ram": {"used_pct": 1.0}}, self.LIMITS), [])

  def test_pacer_goes_fast_and_holds_before_returning_to_normal(self):
    pacer = rr.Pacer(normal=60, fast=5, hold=60)
    self.assertEqual(pacer.step([], 0), ("normal", 60))
    self.assertEqual(pacer.step(["vram"], 60), ("fast", 5))
    self.assertEqual(pacer.step([], 65), ("fast", 5))
    self.assertEqual(pacer.step([], 119.9), ("fast", 5))
    self.assertEqual(pacer.step([], 120), ("normal", 60))

  def test_pacer_hold_restarts_on_each_exceeded_sample(self):
    pacer = rr.Pacer(normal=60, fast=5, hold=60)
    pacer.step(["ram"], 0)
    pacer.step(["ram"], 50)
    self.assertEqual(pacer.step([], 105), ("fast", 5))
    self.assertEqual(pacer.step([], 110), ("normal", 60))


if __name__ == "__main__":
  unittest.main()
