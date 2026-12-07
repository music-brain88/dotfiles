#!/usr/bin/env python3
"""Gate the size of every SKILL.md / 全 SKILL.md の容量の検問

Every .config/skills/*/SKILL.md and .config/claude/skills/*/SKILL.md under the
repository root is measured: UTF-8 bytes as `wc -c` counts them and lines as
`wc -l` counts them (newline characters). The same limit applies to every skill;
there is no list of exceptions, no option to leave a skill out and no comment
that switches the gate off. The files under references/ and templates/ are read
on demand and carry no limit.
リポジトリのルートの下の .config/skills/*/SKILL.md と .config/claude/skills/*/SKILL.md を
すべて測る。バイト数は `wc -c` と同じ UTF-8 のバイト数、行数は `wc -l` と同じ改行の数で数える。
上限はどのスキルにも同じに掛け、特例の一覧・除外の引数・コメントでの無効化は持たない。
references/ と templates/ の下のファイルは必要なときに開くものなので、上限を掛けない。

- Over the target (15,000 bytes): a warning on stderr, the exit status stays 0.
  目標(15,000 バイト)を超えたら stderr に警告を出し、終了コードは 0 のまま。
- Over the limit (25,000 bytes or 300 lines): the path, lines and bytes, and the three
  largest sections (`##` / `###`, headings inside code blocks do not count) on stderr; exit 1.
  上限(25,000 バイトか 300 行)を超えたら、パス・行数・バイト数と、バイト数の大きい節
  (`##` / `###` の単位。コードブロックの中の `#` は見出しに数えない)の上位 3 件を stderr に並べて終了コード 1。
- No SKILL.md found: exit 2, so a wrong --root never reads as a pass.
  SKILL.md が 1 つも見つからなければ終了コード 2(--root の渡し間違いを「通った」と読まないため)。

Usage / 使い方:
  python3 -I -B nix/checks/skill_size_check.py [--root <repository root>]
"""

import argparse
import glob
import os
import re
import sys

# The same numbers for every skill / どのスキルにも同じ数字を掛ける
LIMIT_BYTES, LIMIT_LINES = 25000, 300
# Aim, warned about but never in the exit status / 目標。警告を出すだけで終了コードには効かせない
TARGET_BYTES = 15000
# How many of the largest sections to list / 上限を超えたときに並べる大きい節の数
TOP_SECTIONS = 3
# Relative to the repository root / リポジトリのルートからの相対パス
PATTERNS = (
    ".config/skills/*/SKILL.md",
    ".config/claude/skills/*/SKILL.md",
)

# A fence opens with three or more backticks or tildes, indented by up to three spaces (CommonMark)
# フェンスは 3 個以上のバッククォートかチルダで開く。字下げは 3 文字まで(CommonMark)
FENCE = re.compile(r"^ {0,3}(`{3,}|~{3,})")
# Only `##` and `###` start a section; `####` stays inside the one above it
# 節を始めるのは `##` と `###` だけ。`####` は直前の節の中に入る
HEADING = re.compile(r"^ {0,3}(#{2,3})(?=[ \t]|$)(.*)$")
PREAMBLE = "(最初の ## / ### より前)"


def default_root():
    """The repository this script lives in / このスクリプトが置かれたリポジトリのルート"""
    here = os.path.dirname(os.path.abspath(__file__))
    return os.path.normpath(os.path.join(here, os.pardir, os.pardir))


def find_targets(root):
    """Every SKILL.md the patterns match, as paths relative to root / パターンに合う全 SKILL.md(root からの相対パス)"""
    found = set()
    # Escape the root so `[`, `]`, `*` and `?` in its name are taken literally; only the pattern part is a pattern.
    # relpath and open below take root as a plain path, so they need no escaping.
    # ルートの名前の `[`・`]`・`*`・`?` を文字どおりに扱うため、ルートの部分だけを escape する。パターンとして読むのは後ろの部分だけ。
    # 下の relpath と open はルートを普通のパスとして扱うので、escape は要らない。
    pattern_root = glob.escape(root)
    for pattern in PATTERNS:
        for path in glob.glob(os.path.join(pattern_root, pattern)):
            if os.path.isfile(path):
                found.add(os.path.relpath(path, root))
    return sorted(found)


def split_lines(data):
    """Lines with their newline kept, so their lengths add up to len(data) / 改行を残した行。長さの和が len(data) になる"""
    start = 0
    while start < len(data):
        end = data.find(b"\n", start)
        end = len(data) if end < 0 else end + 1
        yield data[start:end]
        start = end


def closes(line, fence):
    """Whether line closes the fence: the same character, at least as many of it, nothing else.
    line がフェンスを閉じるか。同じ文字を同じ数以上並べ、ほかに何も無い行で閉じる。
    """
    stripped = line.strip()
    indent = len(line) - len(line.lstrip(" "))
    return indent <= 3 and len(stripped) >= len(fence) and set(stripped) == {fence[0]}


def sections(data):
    """(bytes, line number, heading) of each `##` / `###` section, outside code blocks.
    `##` / `###` の節ごとの (バイト数, 見出しの行番号, 見出し)。コードブロックの中の見出しは数えない。
    Text before the first heading is one more section, so every byte belongs to one.
    最初の見出しより前の部分も 1 つの節にして、どのバイトもどこかの節に入るようにする。
    """
    result = []
    current = [0, 1, PREAMBLE]
    fence = None
    for number, raw in enumerate(split_lines(data), start=1):
        line = raw.decode("utf-8", errors="replace").rstrip("\r\n")
        if fence is not None:
            if closes(line, fence):
                fence = None
        else:
            opened = FENCE.match(line)
            if opened:
                fence = opened.group(1)
            else:
                heading = HEADING.match(line)
                if heading:
                    if current[0] > 0:
                        result.append(tuple(current))
                    current = [0, number, line.strip()]
        current[0] += len(raw)
    if current[0] > 0:
        result.append(tuple(current))
    return result


def largest_sections(data, count=TOP_SECTIONS):
    """The count largest sections, largest first, earlier first on a tie / 大きい順に count 件。同じ大きさなら前にある方を先に"""
    return sorted(sections(data), key=lambda row: (-row[0], row[1]))[:count]


def measure(data):
    """(lines, bytes) as `wc -l` and `wc -c` count them / `wc -l` と `wc -c` と同じ (行数, バイト数)"""
    return data.count(b"\n"), len(data)


def check(root):
    """Gate every SKILL.md under root and return the exit status / root の下の全 SKILL.md を検問して終了コードを返す"""
    targets = find_targets(root)
    if not targets:
        print(
            f"error: {root} の下に SKILL.md が 1 つも無い({'、'.join(PATTERNS)})。"
            "--root の渡し間違いを疑う。検査していないので、通ったとは扱わない",
            file=sys.stderr,
        )
        return 2
    over_limit = over_target = 0
    for rel in targets:
        with open(os.path.join(root, rel), "rb") as handle:
            data = handle.read()
        lines, size = measure(data)
        if lines > LIMIT_LINES or size > LIMIT_BYTES:
            over_limit += 1
            print(
                f"error: {rel}: {lines} 行 / {size} バイトで、上限の "
                f"{LIMIT_LINES} 行 / {LIMIT_BYTES} バイトを超えている",
                file=sys.stderr,
            )
            for length, number, heading in largest_sections(data):
                print(f"  大きい節: {length} バイト: L{number} {heading}", file=sys.stderr)
        elif size > TARGET_BYTES:
            over_target += 1
            print(
                f"warning: {rel}: {size} バイトで、目標の {TARGET_BYTES} バイトを超えている"
                f"(上限の {LIMIT_LINES} 行 / {LIMIT_BYTES} バイトの内側なので通す)",
                file=sys.stderr,
            )
    print(
        f"skill-size: SKILL.md を {len(targets)} 本検査した。上限超え {over_limit} 本、目標超え {over_target} 本"
        f"(上限 {LIMIT_LINES} 行 / {LIMIT_BYTES} バイト、目標 {TARGET_BYTES} バイト)"
    )
    return 1 if over_limit else 0


def main(argv=None):
    parser = argparse.ArgumentParser(
        description="Gate every SKILL.md at 25,000 bytes / 300 lines and warn over 15,000 bytes "
        "/ 全 SKILL.md を 25,000 バイト・300 行で検問し、15,000 バイトを超えたら警告する"
    )
    parser.add_argument(
        "--root",
        default=default_root(),
        help="repository root to search (default: the repository this script lives in) "
        "/ 探すリポジトリのルート(既定はこのスクリプトが置かれたリポジトリ)",
    )
    args = parser.parse_args(argv)
    return check(args.root)


if __name__ == "__main__":
    sys.exit(main())
