#!/usr/bin/env python3
"""List undistilled session notes that share words with the current topic / 話題と重なる未蒸留のセッションノートを列挙する

The month indexes sessions/YYYY-MM.md, written by build_memory_index.py, list one
session note per line:

  - 2026-10-19 [[ClaudeCodeSession-20261019-ExampleTopic]] — Title · tag1, tag2 · ⏳

A line ending with " · ⏳" is an undistilled note (triage: candidate, distilled_to
empty). This script reads the lines with ⏳ in the chosen months and prints the
notes whose title or tags contain at least one --query word, newest first:

  - ⏳ [[ClaudeCodeSession-20261019-ExampleTopic]](2026-10-19) — 重なり: dotfiles, #729

A word matches when it appears anywhere in the text after " — ", which holds both the
title and the tags (case-insensitive). The line has no marker between the title and
the tags, so the script does not try to tell them apart for this: a title holding
" · " is never cut short. A word also matches a tag when the last level of both is
the same (case-insensitive), so "dotfiles" and "project/dotfiles" match each other:
older notes carry tags without levels.
When nothing matches, the script prints "蒸留の候補: 該当なし".
/wtclose and /session-log call this script to suggest /distill. It only reads the
month indexes and never opens the notes themselves.

build_memory_index.py が書く月別索引 sessions/YYYY-MM.md は、セッションノート 1 本を 1 行に載せる。
行末が「 · ⏳」の行は未蒸留(triage: candidate のまま distilled_to が空)のノートである。
このスクリプトは、指定した月の ⏳ の行を読み、--query の語がタイトルか tags に 1 つ以上
含まれるノートを、新しい順に上の形で出す。「 — 」の後ろの文字列(タイトルと tags)の
どこかに語が現れれば一致とする(大文字小文字は区別しない)。行にはタイトルと tags の境目の
印が無いので、この一致では両者を分けない。そのため「 · 」を含むタイトルも切り詰めずに探す。
加えて、tags は最後の階層どうしが同じなら一致とする。古いノートには階層の無いタグが
付いているので、「dotfiles」と「project/dotfiles」は一致する。候補が無いときは
「蒸留の候補: 該当なし」と出す。/wtclose と /session-log が /distill を提案するために呼ぶ。
読むのは月別索引だけで、ノートの本文は開かない。

Usage / 使い方:
  python3 -I suggest_distill.py --query WORD [--query WORD ...] [--sessions-dir PATH]
                                [--month YYYY-MM ...] [--exclude NOTE ...] [--limit N]

Exit status / 終了コード: 0 ok (candidates or "該当なし"), 2 the sessions directory is
missing or the arguments are wrong / 月別索引の置き場が無いか、引数が正しくない。
Standard library only / 標準ライブラリだけで動く。
"""

import argparse
import datetime
import os
import re
import sys

DEFAULT_SESSIONS_DIR = "~/Documents/Obsidian/AgentMemory/sessions"
PENDING_SUFFIX = " · ⏳"
SEPARATOR = " · "
NONE_LINE = "蒸留の候補: 該当なし"
MONTH = re.compile(r"^\d{4}-(0[1-9]|1[0-2])$")
# "- <date> [[<note>]] — <title>[ · <tags>]" without the trailing " · ⏳"
# 行末の「 · ⏳」を除いた「- <日付> [[<ノート名>]] — <タイトル>[ · <tags>]」
ENTRY = re.compile(r"^- (\d{4}-\d{2}-\d{2}) \[\[([^\]]+)\]\] — (.*)$")


def month_arg(value):
    if not MONTH.match(value):
        raise argparse.ArgumentTypeError(f"YYYY-MM の形ではない: {value}")
    return value


def positive_int(value):
    try:
        number = int(value)
    except ValueError:
        number = 0
    if number < 1:
        raise argparse.ArgumentTypeError(f"1 以上の整数ではない: {value}")
    return number


def default_months(today):
    """This month and the previous one / 今月と前月"""
    previous = (today.replace(day=1) - datetime.timedelta(days=1)).strftime("%Y-%m")
    return [today.strftime("%Y-%m"), previous]


def note_name(value):
    """Accept "Name", "Name.md" and "[[Name]]" / 「Name」「Name.md」「[[Name]]」のどれでも受ける"""
    name = value.strip()
    if name.startswith("[[") and name.endswith("]]"):
        name = name[2:-2]
    if name.endswith(".md"):
        name = name[: -len(".md")]
    return name


def trailing_tags(text):
    """Tags after the last " · " of "<title> · <tags>", when that part reads as a tag list.
    The line has no marker between the title and the tags, so a title holding " · " can
    be misread here; overlaps() therefore searches the whole text and uses these tags
    only for the last-level rule.
    「<タイトル> · <tags>」の最後の「 · 」の後ろがタグの並びに読めるとき、その tags を返す。
    行にはタイトルと tags の境目の印が無く、「 · 」を含むタイトルはここで読み違えうる。
    そのため overlaps() は文字列の全体を探し、この tags は最後の階層の決まりにだけ使う。
    """
    if SEPARATOR in text:
        tags = text.rsplit(SEPARATOR, 1)[1].split(", ")
        if all(tag and not any(ch.isspace() for ch in tag) for tag in tags):
            return tags
    return []


def parse_pending(line):
    """Return (date, note, text, tags) for a line with ⏳, else None; text is everything after " — ".
    ⏳ の行なら組を返す。text は「 — 」の後ろの全体(タイトルと tags)。
    """
    line = line.rstrip()
    if not line.endswith(PENDING_SUFFIX):
        return None
    match = ENTRY.match(line[: -len(PENDING_SUFFIX)])
    if not match:
        return None
    date, note, text = match.groups()
    return date, note, text, trailing_tags(text)


def last_level(word):
    return word.rstrip("/").rsplit("/", 1)[-1].casefold()


def overlaps(queries, text, tags):
    """Query words found anywhere in the title and tags, or matching the last level of a tag,
    in query order / タイトルと tags の文字列のどこかに現れるか、tag と最後の階層が同じ語
    """
    folded_text = text.casefold()
    tag_levels = {last_level(tag) for tag in tags}
    return [word for word in queries if word.casefold() in folded_text or last_level(word) in tag_levels]


def read_month(path):
    try:
        with open(path, encoding="utf-8") as f:
            return f.read().splitlines()
    except FileNotFoundError:
        return []
    except UnicodeDecodeError:
        print(f"suggest_distill.py: UTF-8 として読めないので飛ばす: {path}", file=sys.stderr)
        return []


def candidates(sessions_dir, months, queries, excluded):
    found = {}
    for month in months:
        for line in read_month(os.path.join(sessions_dir, f"{month}.md")):
            entry = parse_pending(line)
            if entry is None:
                continue
            date, note, text, tags = entry
            if note in excluded or note in found:
                continue
            words = overlaps(queries, text, tags)
            if words:
                found[note] = (date, note, words)
    return sorted(found.values(), key=lambda item: (item[0], item[1]), reverse=True)


def main(argv=None):
    parser = argparse.ArgumentParser(
        description="List undistilled session notes that share words with the topic / "
        "話題と重なる未蒸留のセッションノートを列挙する"
    )
    parser.add_argument(
        "--query",
        action="append",
        required=True,
        help="a word to look for in titles and tags; repeatable / タイトルと tags で探す語(複数指定可)",
    )
    parser.add_argument(
        "--sessions-dir",
        default=DEFAULT_SESSIONS_DIR,
        help=f"directory of the month indexes (default: {DEFAULT_SESSIONS_DIR}) / 月別索引の置き場",
    )
    parser.add_argument(
        "--month",
        action="append",
        type=month_arg,
        help="YYYY-MM to read; repeatable (default: this month and the previous one) / "
        "読む月(複数指定可。既定は今月と前月)",
    )
    parser.add_argument(
        "--exclude",
        action="append",
        default=[],
        help="a note to leave out, e.g. the one written today; repeatable / 候補から外すノート(複数指定可)",
    )
    parser.add_argument(
        "--limit",
        type=positive_int,
        help="print at most N candidates, newest first (default: all) / 出す件数の上限(既定は全件)",
    )
    args = parser.parse_args(argv)

    queries = list(dict.fromkeys(word.strip() for word in args.query if word.strip()))
    if not queries:
        parser.error("--query に空でない語が 1 つも無い")
    sessions_dir = os.path.expanduser(args.sessions_dir)
    if not os.path.isdir(sessions_dir):
        print(f"suggest_distill.py: 月別索引の置き場が無い: {sessions_dir}", file=sys.stderr)
        return 2
    months = list(dict.fromkeys(args.month or default_months(datetime.date.today())))
    excluded = {note_name(value) for value in args.exclude}

    found = candidates(sessions_dir, months, queries, excluded)
    if args.limit:
        found = found[: args.limit]
    if not found:
        print(NONE_LINE)
        return 0
    for date, note, words in found:
        print(f"- ⏳ [[{note}]]({date}) — 重なり: {', '.join(words)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
