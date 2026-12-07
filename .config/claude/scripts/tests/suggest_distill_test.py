"""Tests for suggest_distill.py / 未蒸留ノートの候補を出す suggest_distill.py のテスト

Every case writes month indexes under a temporary directory and runs the script on
it with --sessions-dir. HOME also points at the temporary directory, so the real
vault ($HOME/Documents/Obsidian/AgentMemory) is never read or written, even when a
case leaves out --sessions-dir to try the default.
各ケースは一時ディレクトリの下に月別索引を書き、--sessions-dir でスクリプトを走らせる。
HOME も一時ディレクトリに向けるので、--sessions-dir を省いて既定を試すケースでも、
実物の vault には読みも書きもしない。

Usage / 使い方:
  python3 -I -B -m unittest discover -s .config/claude/scripts/tests -p '*_test.py'
"""

import datetime
import os
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, os.pardir, "suggest_distill.py")
BUILDER = os.path.join(HERE, os.pardir, "build_memory_index.py")
NONE_LINE = "蒸留の候補: 該当なし"

# Shaped like build_memory_index.py writes them / build_memory_index.py が書く形
OCTOBER = """# Sessions 2026-10

> generated

- 2026-10-03 [[ClaudeCodeSession-20261003-Nix]] — Nix flake の整理 · project/dotfiles, tech/nix · ⏳
- 2026-10-10 [[ClaudeCodeSession-20261010-Done]] — 蒸留済みの dotfiles の話 · project/dotfiles
- 2026-10-19 [[ClaudeCodeSession-20261019-Herdr]] — herdr の #729 を直す · tech/herdr · ⏳
- 2026-10-21 [[ClaudeCodeSession-20261021-NoTags]] — タグの無い Dotfiles メモ · ⏳
- 2026-10-25 [[ClaudeCodeSession-20261025-Dot]] — A · B の比較 · dotfiles · ⏳
"""

SEPTEMBER = """# Sessions 2026-09

- 2026-09-30 [[ClaudeCodeSession-20260930-Old]] — 先月の dotfiles · project/dotfiles · ⏳
"""


def line(note, date, *words):
    return f"- ⏳ [[{note}]]({date}) — 重なり: {', '.join(words)}"


def session_note(h1, date, tags, **fields):
    """A session note shaped like the real ones / 実物と同じ形のセッションノート"""
    lines = ["---", f"date: {date}", "tags:"] + [f"  - {tag}" for tag in tags]
    lines += [f"{key}: {value}" if value else f"{key}:" for key, value in fields.items()]
    return "\n".join(lines + ["---", "", f"# {h1}", "", "body", ""])


class SuggestDistillTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = tmp.name
        self.sessions = os.path.join(tmp.name, "sessions")
        os.makedirs(self.sessions)

    def write_month(self, month, text, sessions=None):
        directory = sessions or self.sessions
        os.makedirs(directory, exist_ok=True)
        with open(os.path.join(directory, f"{month}.md"), "w", encoding="utf-8") as f:
            f.write(text)

    def run_script(self, *args, sessions_dir=True):
        env = dict(os.environ, HOME=self.home)
        command = [sys.executable, "-I", "-B", SCRIPT]
        if sessions_dir:
            command += ["--sessions-dir", self.sessions]
        return subprocess.run(command + list(args), capture_output=True, text=True, env=env, check=False)

    def suggest(self, *args, **kwargs):
        result = self.run_script(*args, **kwargs)
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout.splitlines()

    def test_matches_title_or_tags_newest_first(self):
        self.write_month("2026-10", OCTOBER)
        out = self.suggest("--month", "2026-10", "--query", "nix", "--query", "#729")
        self.assertEqual(
            out,
            [
                line("ClaudeCodeSession-20261019-Herdr", "2026-10-19", "#729"),
                line("ClaudeCodeSession-20261003-Nix", "2026-10-03", "nix"),
            ],
        )

    def test_skips_lines_without_pending_mark(self):
        self.write_month("2026-10", OCTOBER)
        out = self.suggest("--month", "2026-10", "--query", "蒸留済み")
        self.assertEqual(out, [NONE_LINE])

    def test_tag_matches_by_last_level_and_title_ignores_case(self):
        self.write_month("2026-10", OCTOBER)
        out = self.suggest("--month", "2026-10", "--query", "dotfiles")
        self.assertEqual(
            out,
            [
                # tags "dotfiles"; the title "A · B の比較" keeps its " · " / タイトルの「 · 」は残る
                line("ClaudeCodeSession-20261025-Dot", "2026-10-25", "dotfiles"),
                # No tags, "Dotfiles" in the title / tags 無し、タイトルの「Dotfiles」に当たる
                line("ClaudeCodeSession-20261021-NoTags", "2026-10-21", "dotfiles"),
                # "project/dotfiles" ends with "dotfiles" / 最後の階層が同じ
                line("ClaudeCodeSession-20261003-Nix", "2026-10-03", "dotfiles"),
            ],
        )

    def test_hierarchical_query_matches_tag_without_levels(self):
        self.write_month("2026-10", OCTOBER)
        out = self.suggest("--month", "2026-10", "--query", "project/dotfiles", "--query", "tech/nix")
        self.assertEqual(out[0], line("ClaudeCodeSession-20261025-Dot", "2026-10-25", "project/dotfiles"))
        self.assertIn(line("ClaudeCodeSession-20261003-Nix", "2026-10-03", "project/dotfiles", "tech/nix"), out)

    def test_word_inside_a_tag_matches(self):
        # The whole text after " — " is searched, tags included / 「 — 」の後ろ全体を探すので tags の一部にも当たる
        self.write_month("2026-10", OCTOBER)
        self.assertEqual(
            self.suggest("--month", "2026-10", "--query", "tech"),
            [
                line("ClaudeCodeSession-20261019-Herdr", "2026-10-19", "tech"),
                line("ClaudeCodeSession-20261003-Nix", "2026-10-03", "tech"),
            ],
        )

    def test_title_with_middle_dot_and_no_tags_is_not_cut_short(self):
        # "flakes" after " · " reads like a tag, yet the title keeps it / 「 · 」の後ろの「flakes」もタイトルとして当たる
        self.write_month("2026-10", "- 2026-10-28 [[ClaudeCodeSession-20261028-Flakes]] — Nix · flakes · ⏳\n")
        out = self.suggest("--month", "2026-10", "--query", "flake")
        self.assertEqual(out, [line("ClaudeCodeSession-20261028-Flakes", "2026-10-28", "flake")])

    def test_overlap_lists_each_word_once_in_query_order(self):
        self.write_month("2026-10", OCTOBER)
        out = self.suggest(
            "--month", "2026-10", "--query", "tech/herdr", "--query", "#729", "--query", "herdr", "--query", "#729"
        )
        self.assertEqual(out, [line("ClaudeCodeSession-20261019-Herdr", "2026-10-19", "tech/herdr", "#729", "herdr")])

    def test_exclude_accepts_name_file_and_wikilink(self):
        self.write_month("2026-10", OCTOBER)
        for excluded in (
            "ClaudeCodeSession-20261019-Herdr",
            "ClaudeCodeSession-20261019-Herdr.md",
            "[[ClaudeCodeSession-20261019-Herdr]]",
        ):
            with self.subTest(excluded=excluded):
                out = self.suggest("--month", "2026-10", "--query", "herdr", "--exclude", excluded)
                self.assertEqual(out, [NONE_LINE])

    def test_limit_keeps_the_newest(self):
        self.write_month("2026-10", OCTOBER)
        self.write_month("2026-09", SEPTEMBER)
        months = ("--month", "2026-10", "--month", "2026-09")
        self.assertEqual(len(self.suggest(*months, "--query", "dotfiles")), 4)
        out = self.suggest(*months, "--query", "dotfiles", "--limit", "2")
        self.assertEqual(
            out,
            [
                line("ClaudeCodeSession-20261025-Dot", "2026-10-25", "dotfiles"),
                line("ClaudeCodeSession-20261021-NoTags", "2026-10-21", "dotfiles"),
            ],
        )

    def test_missing_month_file_is_skipped(self):
        self.write_month("2026-10", OCTOBER)
        out = self.suggest("--month", "2026-11", "--month", "2026-10", "--query", "nix")
        self.assertEqual(out, [line("ClaudeCodeSession-20261003-Nix", "2026-10-03", "nix")])

    def test_default_reads_this_month_and_the_previous_one(self):
        before = datetime.date.today()
        this_month = before.strftime("%Y-%m")
        previous = (before.replace(day=1) - datetime.timedelta(days=1)).strftime("%Y-%m")
        older = (before.replace(day=1) - datetime.timedelta(days=40)).strftime("%Y-%m")
        default_dir = os.path.join(self.home, "Documents", "Obsidian", "AgentMemory", "sessions")
        for month in (this_month, previous, older):
            self.write_month(
                month, f"- {month}-01 [[ClaudeCodeSession-{month}]] — topic · dotfiles · ⏳\n", sessions=default_dir
            )
        out = self.suggest("--query", "dotfiles", sessions_dir=False)
        if datetime.date.today() != before:
            self.skipTest("the date changed while the script ran / 実行中に日付が変わった")
        self.assertEqual(
            out,
            [
                line(f"ClaudeCodeSession-{this_month}", f"{this_month}-01", "dotfiles"),
                line(f"ClaudeCodeSession-{previous}", f"{previous}-01", "dotfiles"),
            ],
        )

    def test_missing_sessions_dir_exits_2(self):
        os.rmdir(self.sessions)
        result = self.run_script("--month", "2026-10", "--query", "nix")
        self.assertEqual(result.returncode, 2)
        self.assertEqual(result.stdout, "")
        self.assertIn("月別索引の置き場が無い", result.stderr)

    def test_bad_arguments_exit_2(self):
        for args in (
            ("--month", "2026-13", "--query", "nix"),
            ("--month", "2026-10", "--query", "nix", "--limit", "0"),
            ("--month", "2026-10", "--query", " "),
            ("--month", "2026-10",),
        ):
            with self.subTest(args=args):
                self.assertEqual(self.run_script(*args).returncode, 2)

    def test_reads_month_index_written_by_the_builder(self):
        """Guards the line format against build_memory_index.py / 索引ビルダーが書く行の形とずれないことを確かめる"""
        root = os.path.join(self.home, "AgentMemory")
        os.makedirs(os.path.join(root, "core"))
        notes = os.path.join(self.home, "Zettelkasten", "ResearchNotes")
        os.makedirs(notes)
        for name, text in (
            ("20261019-A", session_note("Pending · with a dot", "2026-10-19", ["project/dotfiles"], triage="candidate")),
            ("20261020-B", session_note("Distilled", "2026-10-20", ["dotfiles"], triage="candidate", distilled_to="x")),
            ("20261021-C", session_note("Reference", "2026-10-21", ["dotfiles"], triage="reference")),
        ):
            with open(os.path.join(notes, f"ClaudeCodeSession-{name}.md"), "w", encoding="utf-8") as f:
                f.write(text)
        built = subprocess.run(
            [sys.executable, "-I", "-B", BUILDER, "--root", root],
            capture_output=True,
            text=True,
            env=dict(os.environ, HOME=self.home),
            check=False,
        )
        self.assertEqual(built.returncode, 0, built.stdout + built.stderr)
        self.sessions = os.path.join(root, "sessions")
        out = self.suggest("--month", "2026-10", "--query", "dotfiles")
        self.assertEqual(out, [line("ClaudeCodeSession-20261019-A", "2026-10-19", "dotfiles")])


if __name__ == "__main__":
    unittest.main()
