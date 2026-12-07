"""Tests for skill_size_check.py / 全 SKILL.md の容量の検問 skill_size_check.py のテスト

Every case writes SKILL.md fixtures of an exact size under a temporary directory
and runs the script on it with --root, so the SKILL.md files of the repository
are never read. The cases pin the boundaries: 25,000 bytes and 300 lines pass,
25,001 bytes and 301 lines fail, 15,000 bytes is quiet and 15,001 bytes warns.
各ケースは一時ディレクトリの下にちょうどの大きさの SKILL.md を書き、--root でスクリプトを
走らせる。リポジトリの SKILL.md は読まない。境界(25,000 バイト・300 行は通り、25,001 バイト・
301 行は落ち、15,000 バイトは何も言わず、15,001 バイトは警告する)をケースで固定する。

Usage / 使い方:
  python3 -I -B -m unittest discover -s nix/checks/tests -p '*_test.py'
"""

import os
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, os.pardir, "skill_size_check.py")
SHARED = ".config/skills/{}/SKILL.md"
CLAUDE = ".config/claude/skills/{}/SKILL.md"


def exact(lines, size):
    """Text of `lines` lines (each ending in a newline) padded to exactly `size` UTF-8 bytes.
    `lines` の各行に改行を付け、最後の行を x で埋めて、ちょうど `size` バイトにした文字列。
    """
    body = "".join(line + "\n" for line in lines)
    pad = size - len(body.encode("utf-8"))
    if pad < 0:
        raise ValueError(f"the lines already take {size - pad} bytes, more than {size}")
    return "".join(line + "\n" for line in lines[:-1]) + lines[-1] + "x" * pad + "\n"


def filler(count):
    """`count` short lines for a fixture / fixture の短い行を count 行"""
    return ["---", "name: fixture", "description: fixture", "---", "# Fixture"] + ["text"] * (count - 5)


class SkillSizeCheckTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = tmp.name

    def write(self, rel, text, root=None):
        path = os.path.join(root or self.root, rel)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w", encoding="utf-8", newline="") as handle:
            handle.write(text)
        return path

    def run_check(self, root=None):
        return subprocess.run(
            [sys.executable, "-I", "-B", SCRIPT, "--root", root or self.root],
            capture_output=True,
            text=True,
            check=False,
        )

    def assert_passes_quietly(self, result):
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stderr, "")

    # --- the fixture helper itself / fixture を作る関数そのもの ---

    def test_exact_gives_the_bytes_and_lines_wc_would_count(self):
        """exact() matches `wc -c` and `wc -l` / exact() の大きさは `wc -c` と `wc -l` に合う"""
        text = exact(filler(10) + ["日本語"], 200)
        self.assertEqual(len(text.encode("utf-8")), 200)
        self.assertEqual(text.count("\n"), 11)

    # --- the limit on bytes / バイト数の上限 ---

    def test_exactly_25000_bytes_passes(self):
        """25,000 bytes is inside the limit (and over the target) / 25,000 バイトは上限の内側(目標は超える)"""
        self.write(SHARED.format("edge"), exact(filler(100), 25000))
        result = self.run_check()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn("error:", result.stderr)
        self.assertIn("warning: .config/skills/edge/SKILL.md: 25000 バイト", result.stderr)

    def test_25001_bytes_fails_with_path_lines_bytes(self):
        """25,001 bytes fails and names the path, lines and bytes / 25,001 バイトは落ち、パス・行数・バイト数を出す"""
        self.write(SHARED.format("edge"), exact(filler(100), 25001))
        result = self.run_check()
        self.assertEqual(result.returncode, 1)
        self.assertIn("error: .config/skills/edge/SKILL.md: 100 行 / 25001 バイト", result.stderr)

    def test_bytes_are_utf8_bytes_not_characters(self):
        """Japanese text counts three bytes a character / 日本語は 1 文字 3 バイトで数える"""
        # 9,000 characters take 27,000 bytes: under the limit in characters, over it in bytes
        # 9,000 文字は 27,000 バイト。文字数では上限の内側、バイト数では外側
        # "# 見出し\n" is 12 bytes and the last newline 1 / "# 見出し\n" は 12 バイト、最後の改行は 1 バイト
        self.write(CLAUDE.format("kana"), "# 見出し\n" + "あ" * 9000 + "\n")
        result = self.run_check()
        self.assertEqual(result.returncode, 1)
        self.assertIn(".config/claude/skills/kana/SKILL.md: 2 行 / 27013 バイト", result.stderr)

    # --- the limit on lines / 行数の上限 ---

    def test_exactly_300_lines_passes(self):
        """300 lines is inside the limit / 300 行は上限の内側"""
        self.write(SHARED.format("edge"), exact(filler(300), 3000))
        self.assert_passes_quietly(self.run_check())

    def test_301_lines_fails(self):
        """301 lines fails even when small / 301 行は小さくても落ちる"""
        self.write(SHARED.format("edge"), exact(filler(301), 3000))
        result = self.run_check()
        self.assertEqual(result.returncode, 1)
        self.assertIn("error: .config/skills/edge/SKILL.md: 301 行 / 3000 バイト", result.stderr)

    def test_lines_count_newlines_like_wc(self):
        """A last line without a newline is not counted, as `wc -l` does / 改行の無い最後の行は `wc -l` と同じく数えない"""
        text = exact(filler(300), 3000) + "no newline at the end"
        self.write(SHARED.format("edge"), text)
        self.assert_passes_quietly(self.run_check())
        self.write(SHARED.format("edge"), text + "\n")
        self.assertEqual(self.run_check().returncode, 1)

    # --- the target / 目標 ---

    def test_exactly_15000_bytes_has_no_warning(self):
        """15,000 bytes is at the target, so nothing is said / 15,000 バイトは目標ちょうどなので何も言わない"""
        self.write(SHARED.format("edge"), exact(filler(50), 15000))
        self.assert_passes_quietly(self.run_check())

    def test_15001_bytes_warns_and_passes(self):
        """15,001 bytes warns on stderr and still exits 0 / 15,001 バイトは stderr に警告し、終了コードは 0"""
        self.write(SHARED.format("edge"), exact(filler(50), 15001))
        result = self.run_check()
        self.assertEqual(result.returncode, 0)
        self.assertIn("warning: .config/skills/edge/SKILL.md: 15001 バイト", result.stderr)
        self.assertNotIn("warning", result.stdout)

    # --- the largest sections / 大きい節 ---

    def test_lists_the_three_largest_sections_largest_first(self):
        """Over the limit, the three largest sections are listed largest first / 上限を超えたら大きい節を大きい順に 3 件並べる"""
        text = "".join(
            [
                "---\nname: big\n---\n# Big\n",
                "## small\n" + "s" * 1000 + "\n",
                "## largest\n" + "a" * 12000 + "\n",
                "### third\n" + "c" * 5000 + "\n",
                "## second\n" + "b" * 8000 + "\n",
                "#### inside second\n" + "d" * 1000 + "\n",
            ]
        )
        self.write(CLAUDE.format("big"), text)
        result = self.run_check()
        self.assertEqual(result.returncode, 1)
        listed = [line for line in result.stderr.splitlines() if "大きい節" in line]
        self.assertEqual(len(listed), 3, result.stderr)
        self.assertIn("12012 バイト", listed[0])
        self.assertIn("## largest", listed[0])
        # `####` stays inside `## second`, so that section takes its bytes too
        # `####` は `## second` の中に入るので、その節のバイト数に足される
        self.assertIn("## second", listed[1])
        self.assertIn(f"{10 + 8001 + 19 + 1001} バイト", listed[1])
        self.assertIn("### third", listed[2])
        self.assertNotIn("## small", result.stderr)

    def test_headings_inside_code_blocks_do_not_count(self):
        """A `##` inside a code block stays in its section / コードブロックの中の `##` は見出しに数えない"""
        block = "```bash\n## not a heading\n" + "echo x\n" * 3000 + "```\n"
        tilde = "~~~~\n### not either\n```\n~~~\n" + "y" * 500 + "\n~~~~\n"
        text = "# Code\n## real\n" + block + tilde + "## after\n" + "z" * 100 + "\n"
        self.write(SHARED.format("code"), text)
        result = self.run_check()
        self.assertEqual(result.returncode, 1)
        listed = [line for line in result.stderr.splitlines() if "大きい節" in line]
        self.assertIn("L2 ## real", listed[0])
        self.assertNotIn("not a heading", result.stderr)
        self.assertNotIn("not either", result.stderr)

    # --- what is searched / 検査の対象 ---

    def test_both_directories_are_searched(self):
        """Both the shared and the Claude-only skills are gated / 共有のスキルと Claude 専用のスキルの両方を検問する"""
        self.write(SHARED.format("ok"), exact(filler(10), 1000))
        self.write(CLAUDE.format("ok"), exact(filler(10), 1000))
        result = self.run_check()
        self.assert_passes_quietly(result)
        self.assertIn("SKILL.md を 2 本検査した", result.stdout)
        self.write(SHARED.format("big"), exact(filler(10), 25001))
        self.write(CLAUDE.format("big"), exact(filler(10), 25001))
        result = self.run_check()
        self.assertEqual(result.returncode, 1)
        self.assertIn(".config/skills/big/SKILL.md", result.stderr)
        self.assertIn(".config/claude/skills/big/SKILL.md", result.stderr)

    def test_no_skill_is_exempt(self):
        """The largest skill of the repository gets no exception / いちばん大きいスキルにも特例は無い"""
        self.write(CLAUDE.format("wt"), exact(filler(10), 25001))
        result = self.run_check()
        self.assertEqual(result.returncode, 1)
        self.assertIn("error: .config/claude/skills/wt/SKILL.md", result.stderr)

    def test_references_and_templates_carry_no_limit(self):
        """Files read on demand are not gated / 必要なときに開くファイルは検問しない"""
        self.write(CLAUDE.format("wt"), exact(filler(10), 1000))
        self.write(".config/claude/skills/wt/references/constraints.md", exact(filler(400), 90000))
        self.write(".config/claude/skills/wt/templates/worker-brief.md", exact(filler(400), 90000))
        self.write(".config/skills/formal/references/SKILL.md", exact(filler(400), 90000))
        result = self.run_check()
        self.assert_passes_quietly(result)
        self.assertIn("SKILL.md を 1 本検査した", result.stdout)

    # --- a root whose name glob would read as a pattern / glob がパターンと読む文字を名前に含むルート ---

    def test_root_with_brackets_passes_inside_the_limit(self):
        """`[` and `]` in the root are taken literally / ルートの `[` と `]` は文字どおりに扱う"""
        root = os.path.join(self.root, "dotfiles[review]")
        self.write(SHARED.format("ok"), exact(filler(10), 1000), root)
        result = self.run_check(root)
        self.assert_passes_quietly(result)
        self.assertIn("SKILL.md を 1 本検査した", result.stdout)

    def test_root_with_brackets_fails_over_the_limit(self):
        """Over the limit under a bracketed root still fails / `[` と `]` を含むルートでも上限超えは落ちる"""
        root = os.path.join(self.root, "dotfiles[review]")
        self.write(CLAUDE.format("big"), exact(filler(10), 25001), root)
        result = self.run_check(root)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("error: .config/claude/skills/big/SKILL.md: 10 行 / 25001 バイト", result.stderr)

    def test_no_skill_found_stops_with_2(self):
        """No SKILL.md under the root is exit 2, never a pass / ルートの下に SKILL.md が無ければ終了コード 2 で、通さない"""
        result = self.run_check()
        self.assertEqual(result.returncode, 2)
        self.assertIn("--root", result.stderr)
        result = self.run_check(os.path.join(self.root, "missing"))
        self.assertEqual(result.returncode, 2)


if __name__ == "__main__":
    unittest.main()
