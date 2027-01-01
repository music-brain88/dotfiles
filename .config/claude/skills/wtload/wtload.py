#!/usr/bin/env python3
"""Resume check for the /wt commander / /wt の司令塔が続きを始めるときの突き合わせ

The /wt commander runs this script at the start of a new session that continues
the previous one (#842). It reads the state file that /wtclose wrote, checks it
against the real state (git, GitHub, herdr) and fills the time since the state
file with the atuin history. It prints, per unit of work (a worktree and its
branch), what the unit is waiting for and whose turn it is, in the order the
commander should act.
/wt の司令塔が、前のセッションの続きを新しいセッションで始めるときに呼ぶ(#842)。
/wtclose が書いた状態ファイルを読み、現物(git・GitHub・herdr)と突き合わせ、状態
ファイルより後の時間を atuin の履歴で埋める。作業単位(worktree とそのブランチの
1 組)ごとに、何を待っていて、だれの番かを、司令塔が手を打つ順に出す。

What each source answers / 情報源の役割:
  git worktree list : does the unit still exist      / その作業単位は、いまも在るか
  atuin history     : what happened there, and when  / そこで何が起きたか、いつ止まったか
  gh pr list        : what became of the PR          / PR はどうなったか
  herdr agent list  : who is alive now               / いま居る agent はだれか

Steps / 手順 (#842, the second comment, "5"):
  1. name the commander (the shared commander_rename.sh) / 司令塔の名前を付け直す
     and check its auto-compact window (#865)            / 自動の要約の窓を確かめる
  2. run "atuin sync" once                               / atuin sync を 1 回実行する
  3. read the state file                                 / 状態ファイルを読む
     and name the units whose quorum review is off      / 合議を外した作業単位を注意に出す
     (the "--no-quorum" lines of "next entry", #1021)
  4. build the state of each unit                        / 作業単位ごとの現況を作る
  5. check GPG and ssh                                   / GPG と ssh を確かめる
  6. take the unread bells (claude_mail.sh list)         / 未読の呼び鈴を取る
  7. count the items of "ユーザー待ち" and "next entry"   / 「ユーザー待ち」と「次の入口」の行を
     by goal tag and print the goal table (#1025)        ゴールの印で数え、ゴールの表を出す
  8. copy "next entry" of the state file                 / 状態ファイルの「次の入口」を写す
With --goal, only step 3 runs, and the lines of that tag are copied.
--goal を付けたときは、手順 3 だけを実行し、その印の行を写す。

The script changes nothing but the commander's herdr name (step 1) and the atuin
sync (step 2, and the sync inside claude_mail.sh list). It never writes the state
file, never touches worktrees, branches or PRs, and never runs "git fetch". The
atuin history database is opened read-only (mode=ro).
このスクリプトが変えるのは、司令塔の herdr の名前(手順 1)と atuin の同期(手順 2
と、claude_mail.sh list の中の同期)だけである。状態ファイルを書かず、worktree・
ブランチ・PR に触らず、git fetch を実行しない。atuin の履歴の DB は読むだけで開く
(mode=ro)。

Usage / 使い方:
  python3 -I ~/.claude/skills/wtload/wtload.py [--full] [--no-rename] [--cwd <dir>] [--goal <印>]
    --full       name every unit instead of folding them / 畳まずに全部の作業単位を出す
    --no-rename  skip step 1 (for a check by a worker) / 手順 1 を飛ばす(worker の確認用)
    --cwd <dir>  run as if called in <dir> / <dir> で呼ばれたものとして動く
    --goal <印>  read the state file only and copy the lines of the goal tag <印>
                 of "今やっているゴール", "ユーザー待ち" and "next entry"; <印> may
                 be written with its "[" and "]", and a tag without a line prints
                 the tags that have one
                 状態ファイルだけを読み、「今やっているゴール」「ユーザー待ち」
                 「次の入口」の、印 <印> の行を写す。<印> は「[」と「]」で囲んで
                 書いてもよい。行の無い印では、行の在る印の一覧を出す

Exit codes / 終了コード:
  0  printed the report, also when a source was missing (each gap is one line)
     出せた(情報源が欠けたときも、欠けた理由を 1 行ずつ出して 0 で終わる)
  1  a step failed unexpectedly; the other steps were still printed
     ある手順が想定外に失敗した(ほかの手順の結果は出してある)
  64 wrong usage / 使い方の誤り

Overrides (mainly for tests) / 差し替え(主にテスト用):
  WTLOAD_NOW      current time, epoch seconds / 現在時刻(エポック秒)
  WTLOAD_HOST     this machine's host name / この機械のホスト名
  WTLOAD_ATUIN    atuin command (default: atuin) / atuin の代わりに呼ぶコマンド
  WTLOAD_RENAME   commander_rename.sh   WTLOAD_GATE  close_gate.sh
  WTLOAD_GPG      gpg_cache_check.sh    WTLOAD_MAIL  claude_mail.sh
  WTLOAD_CLAUDE_CMDLINE  a NUL-separated file read instead of /proc/$CLAUDE_PID/cmdline
                         /proc/$CLAUDE_PID/cmdline の代わりに読む、NUL 区切りのファイル
  WTLOAD_CLAUDE_SETTINGS  the user settings read instead of $CLAUDE_CONFIG_DIR/settings.json
                          (~/.claude/settings.json without CLAUDE_CONFIG_DIR)
                          $CLAUDE_CONFIG_DIR/settings.json(無ければ ~/.claude/settings.json)の
                          代わりに読むユーザー設定
  WTLOAD_SYNC_TIMEOUT, WTLOAD_INFO_TIMEOUT, WTLOAD_SSH_TIMEOUT, WTLOAD_GH_TIMEOUT (seconds / 秒)
  history.db is looked up as ATUIN_DB_PATH, then the "client db path" line of
  atuin info (only without ATUIN_DB_PATH, after atuin sync; it applies db_path
  of the atuin config), then the known defaults ($ATUIN_HOME/data,
  ~/.atuin/data, $XDG_DATA_HOME/atuin) only when atuin info cannot answer.
  history.db の置き場は、ATUIN_DB_PATH → atuin info の「client db path」の行
  (ATUIN_DB_PATH が無いときだけ、atuin sync の後に呼ぶ。atuin の設定の db_path は
  atuin info が反映する)の順に求め、atuin info が答えられないときだけ既知の既定
  ($ATUIN_HOME/data・~/.atuin/data・$XDG_DATA_HOME/atuin)を順に試す。
"""

import datetime as dt
import json
import math
import os
import re
import shlex
import shutil
import signal
import socket
import sqlite3
import subprocess
import sys
import time
import urllib.parse

HERE = os.path.dirname(os.path.abspath(__file__))

# ---------------------------------------------------------------------------
# Tunables / 閾値
# STALE_DAYS is the same 14 days that the close gate uses for forgetting
# candidates and stale state files. MAX_UNITS was chosen from the prototype and
# is to be reviewed after real use (#842, the first comment, 2.6).
# STALE_DAYS は、締めの検問が忘れる候補と古い状態ファイルに使う 14 日と同じ。
# MAX_UNITS は試作から決めた値で、実際の再開で使ってから見直す(#842 の 1 つ目の
# コメントの 2.6)。
# ---------------------------------------------------------------------------
STALE_DAYS = 14
MAX_UNITS = 8
TEXT_WIDTH = 100
PR_LIST_LIMIT = 100
NS = 10**9
DAY_NS = 86400 * NS
# Columns this script reads from atuin's history table. When atuin changes the
# table, the script says so in one line and goes on without history.
# atuin の history 表から読む列。atuin が表を変えたら、1 行で知らせて履歴なしで続ける。
HISTORY_COLUMNS = {"timestamp", "exit", "command", "cwd", "hostname", "session", "deleted_at"}

# Markers of a commander session in the history (a string contract: the tests
# check that the commands written in wt/SKILL.md and wtload/SKILL.md match).
# The rename that /wtload runs happens inside wtload.py and is not recorded,
# so the call of wtload.py itself is a marker too. Sessions before #842 are
# found by the literal "herdr agent rename <pane> commander-..." that the
# commander ran in the old /wt step 3 (an agent row, not a typed one).
# 履歴の中の司令塔のセッションの目印(字面の契約。wt/SKILL.md と wtload/SKILL.md に
# 書いたコマンドが一致することをテストで守る)。/wtload の名前の付け直しは
# wtload.py の中で走って記録に残らないので、wtload.py の呼び出しも目印にする。
# #842 より前のセッションは、古い /wt の手順 3 で司令塔が実行した字面の
# 「herdr agent rename <pane> commander-...」で拾う(手打ちの行ではなく、エージェントの行)。
RENAME_SCRIPT = "commander_rename.sh"
LOAD_SCRIPT = "wtload.py"
MARKER_NEEDLES = (RENAME_SCRIPT, LOAD_SCRIPT, "herdr agent rename")

# The auto-compact window of the commander (#865, #869). Claude Code 2.1.334 made
# "auto" 400k even on a 1M model. The user settings (.config/claude/settings.json,
# deployed read-only to ~/.claude) set the top-level autoCompactWindow to 1M, so the
# commander is a bare `claude`; workers pass "--autocompact 400k", and the flag wins
# over the settings. The window is not in the hook input or the statusline input, so
# the script reads the launch arguments of its Claude Code process ($CLAUDE_PID) and,
# without the flag, the deployed user settings. A later "/autocompact" is not seen.
# 司令塔の自動の要約の窓(#865・#869)。Claude Code 2.1.334 から、1M の窓のモデルでも auto は
# 400k になった。ユーザー設定(.config/claude/settings.json。~/.claude に読み取り専用で配る)
# の最上位の autoCompactWindow を 1M にしたので、司令塔は素の claude で起動する。worker は
# 「--autocompact 400k」を渡し、フラグは設定に勝つ。窓の値は hook の入力にも statusline の
# 入力にも無いので、スクリプトは自分を動かす Claude Code のプロセス($CLAUDE_PID)の起動の
# 引数を読み、フラグが無ければ配備されたユーザー設定を読む。後から打った /autocompact は見えない。
COMMANDER_WINDOW = 1_000_000
WINDOW_ENV = "CLAUDE_CODE_AUTO_COMPACT_WINDOW"


def env_seconds(name, default):
  try:
    value = float(os.environ.get(name, default))
  except ValueError:
    return default
  return value if value > 0 else default


SYNC_TIMEOUT = env_seconds("WTLOAD_SYNC_TIMEOUT", 15)
INFO_TIMEOUT = env_seconds("WTLOAD_INFO_TIMEOUT", 5)
SSH_TIMEOUT = env_seconds("WTLOAD_SSH_TIMEOUT", 15)
GH_TIMEOUT = env_seconds("WTLOAD_GH_TIMEOUT", 20)
GPG_TIMEOUT = 20
MAIL_TIMEOUT = 25
RENAME_TIMEOUT = 120


# ---------------------------------------------------------------------------
# Small helpers / 小さな道具
# ---------------------------------------------------------------------------
ANSI = re.compile(r"\x1b\[[0-9;?]*[ -/]*[@-~]")


def run(args, cwd=None, timeout=30, env=None):
  """Run a command and return (code, stdout, stderr). 124 = timeout, 127 = not found.

  コマンドを実行し (終了コード, stdout, stderr) を返す。124 は時間切れ、127 はコマンドが無い。
  The child gets its own process group, so that a timeout kills its children too.
  子は自分のプロセスグループを持つので、時間切れのときは孫まで止まる。
  """
  try:
    proc = subprocess.Popen(
      args, cwd=cwd, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
      stderr=subprocess.PIPE, text=True, errors="replace", start_new_session=True)
  except FileNotFoundError:
    return 127, "", f"{args[0]}: not found"
  except OSError as exc:
    return 126, "", str(exc)
  try:
    out, err = proc.communicate(timeout=timeout)
  except subprocess.TimeoutExpired:
    try:
      os.killpg(proc.pid, signal.SIGKILL)
    except OSError:
      pass
    proc.communicate()
    return 124, "", f"did not finish within {timeout:g}s"
  return proc.returncode, out, err


def first_line(text, width=160):
  for line in ANSI.sub("", text or "").splitlines():
    line = line.strip()
    if line:
      return line if len(line) <= width else line[:width - 1] + "…"
  return ""


def ja_part(message):
  """Keep the Japanese half of an "english / 日本語" message / 「英語 / 日本語」の日本語の側を残す"""
  return message.rsplit(" / ", 1)[-1] if " / " in message else message


def clip(text, width=TEXT_WIDTH):
  text = re.sub(r"\s+", " ", text).strip()
  return text if len(text) <= width else text[:width - 1] + "…"


def norm_path(path):
  if not path:
    return ""
  home = os.path.expanduser("~")
  if path.startswith("~/"):
    path = home + path[1:]
  elif path.startswith("$HOME/"):
    path = home + path[5:]
  return os.path.normpath(path)


def is_under(path, root):
  path, root = norm_path(path), norm_path(root)
  return bool(path) and bool(root) and (path == root or path.startswith(root + "/"))


def hm(ns):
  return dt.datetime.fromtimestamp(ns / NS).strftime("%m-%d %H:%M")


def days(ns):
  return ns / DAY_NS


def iso_ns(text):
  """GitHub's "2026-11-30T01:02:03Z" as epoch ns, or None / GitHub の時刻をエポック ns に"""
  if not text:
    return None
  try:
    return int(dt.datetime.fromisoformat(text.replace("Z", "+00:00")).timestamp() * NS)
  except ValueError:
    return None


def one_line(text):
  """text with every line break turned into a space / 改行を全部、空白 1 つに置き換えた文

  Report prints one entry per line, and step 2 of wtload/SKILL.md acts on a line
  that starts with "→ ". A value from outside (a branch name, a destination of
  ssh, a line of the state file) must not start a line by a line break of its
  own, so every entry passes here on its way out. Indentation is kept.
  Report は 1 件を 1 行で出し、wtload/SKILL.md の手順 2 は「→ 」で始まる行のとおりに
  手を打つ。外から来た値(ブランチ名、ssh の接続先、状態ファイルの行)が、自分の改行で
  行を作らないように、出す行は全部ここを通る。字下げは変えない。
  """
  return " ".join(str(text).splitlines()) if text else ""


def todo_line(text):
  """The line after its trigger: what the commander does next (#1025)
  引き金の行の直後に出す、司令塔が次にすることの行

  The trigger line says the fact only, and this line says the action. Step 2 of
  wtload/SKILL.md tells the commander to act on every line that starts with
  "→ " after its indentation, so the action is written here once and not in the
  skill. Inside a unit block the indentation of block() is added to this one.
  引き金の行は事実だけを言い、することはこの行が言う。wtload/SKILL.md の手順 2 は、
  行頭の空白の後ろが「→ 」で始まる行のとおりに手を打つと決めている。することは
  ここに 1 回だけ書き、手順書には書かない。作業単位のかたまりの中では、block() の
  字下げがこの字下げに足される。
  """
  return f"  → {text}"


# What the commander does next, where more than one trigger line says the same.
# 2 つ以上の引き金の行が同じことを言う「司令塔が次にすること」。
TODO_ASK = ("`herdr agent read <worker の名前> --source recent --lines 50` で全文と、"
            "worker が今も回答を待つ状態かを確かめてから、/wt の手順 5(1) で回答を送る")
TODO_REPORT = "詳細は、worker の pane の直近の出力で読む"
TODO_WINDOW = ("利用者に知らせる。利用者が窓を別の手段(セッションの中の /autocompact など)で 1M にしていると"
               "分かっていれば、そのまま続ける。分からなければ、今のセッションで続けるか、"
               "原因を直してから状態を書き出して素の claude で起動し直すかを決めてもらう")
TODO_UNCHECKED = "利用者に、確かめられなかったことと、括弧の中の理由を知らせる"
# The goal table (#1025). None of the three holds a value from outside: "<印>" is
# printed as it is written here. The quotes are single quotes, so that the shell
# rewrites nothing in a tag that holds "$" or '"'.
# ゴールの表(#1025)。3 つとも、外から来た字を持たない。「<印>」は、この字面のまま
# 出す。引用符は一重引用符にする。印が「$」や「"」を含んでも、シェルが書き換えない
# ためである。印が一重引用符を含むときの書き方は、止まる文が言う(#1030 のレビュー)。
# 止まる文は、先に済ませることも言う。手順 2 は「→」の行のとおりに手を打つので、
# 文が「ここで止まる」だけだと、呼び鈴を扱う手順 3 より先に止まる読み方になる。
TODO_GOAL_UNKNOWN = ("利用者に、この印の行がどのゴールの行かを聞く(行は --goal 'ゴール未確認' で読む。"
                     "印は、次に締めるときに付け替える)")
TODO_GOAL_UNTAGGED = "次に締めるときに、印を付ける(/wtclose の references/goal_tags.md の「注意が出たとき」)"
TODO_GOAL_STOP = ("上の行の対処と、呼び鈴(「## 連絡」の節)を済ませてから、ここで止まる。"
                  "利用者に表を見せ、どのゴールの、どの区切りの、どの一手を進めるかを聞く。"
                  "選ばれるまで、次の入口の行に手を付けない。選ばれたら、--goal '<印>' を付けて流し直し"
                  "(印の中の ' は '\\'' と書く)、"
                  "そのゴールの行を読む(ゴール無しとゴール未確認の行も、同じ形で読める)")
# A letter bound to a unit, by its kind. Deleting the letter is not repeated here:
# the end of the letter's own line carries the command (letter_line).
# 作業単位に結び付いた手紙の、種類ごとの文。手紙を消すことは、ここで繰り返さない。
# 消すコマンドは、手紙の行の末尾が持つ(letter_line)。
LETTER_TODO = {"【相談】": TODO_ASK, "【報告】": TODO_REPORT}


class Report:
  """The lines to print, in the order of the steps / 出す行を手順の順にためる"""

  def __init__(self):
    self.lines = []
    self.broken = False

  def line(self, text=""):
    self.lines.append(one_line(text))

  def note(self, text, todo=None):
    """A note says the fact; todo, when given, is the next line / 注意は事実を言う。todo が在れば次の行に積む

    The text is folded into one line. A note can hold a value from outside (a key
    of the user settings, an error message), and a line break in it would start a
    line of its own, which step 2 of the skill could read as a "→" line.
    文は 1 行に畳む。注意の文は外から来た値(ユーザー設定のキー、エラーの文)を含みうる。
    値の中の改行は新しい行を作り、手順 2 がそれを「→」の行として読みうるためである。
    """
    text = " ".join(str(text).split())
    self.lines.append(f"注意: {text}")
    if todo:
      self.lines.append(one_line(todo_line(todo)))

  def guard(self, label, func, *args):
    """Run one step; an unexpected failure becomes one line / 想定外の失敗は 1 行にする"""
    try:
      return func(*args)
    except Exception as exc:  # noqa: BLE001 - the report must still come out
      self.broken = True
      self.note(f"{label}が想定外に失敗した({type(exc).__name__}: {first_line(str(exc))})")
      return None

  def text(self):
    return "\n".join(self.lines)


# ---------------------------------------------------------------------------
# Reading commands / コマンドの読み方
# The rules come from #842 (the first comment, "3"): a command counts only by the
# first word of a simple command, so the text inside a heredoc (a brief with the
# push template, a PR body) or inside a quoted argument never counts as a push,
# a PR or a verification. Both quote styles are accepted, and a push whose body
# is a variable or $(...) is only known to have happened.
# 規則は #842 の 1 つ目のコメントの「3」による。コマンドは単純コマンドの先頭の語
# だけで判定するので、heredoc の中(push の雛形を含む指示書や PR の本文)や引用符
# の中の文は、push・PR・検証として数えない。引用符は一重と二重の両方を受ける。
# 本文が変数か $(...) の push は、push があったことだけが分かる。
# ---------------------------------------------------------------------------
HEREDOC = re.compile(r"<<(-?)[ \t]*(?:'([^'\n]*)'|\"([^\"\n]*)\"|\\?([A-Za-z_][\w.-]*))")


def skip_paren(cmd, i):
  """Index just after the ")" that closes the "(" at i / i の「(」を閉じる「)」の直後"""
  depth, n = 0, len(cmd)
  while i < n:
    c = cmd[i]
    if c in "'\"":
      j = cmd.find(c, i + 1)
      i = n if j < 0 else j + 1
      continue
    if c == "\\":
      i += 2
      continue
    if c == "(":
      depth += 1
    elif c == ")":
      depth -= 1
      if depth == 0:
        return i + 1
    i += 1
  return n


def split_segments(cmd):
  """Split a command line into simple commands / コマンドの行を単純コマンドに分ける

  Separators are newline, ";", "&", "&&", "|", "||", "(" and ")" outside quotes.
  Heredoc bodies and comments are dropped; $(...), `...` and quoted strings stay
  inside the word they belong to.
  区切りは、引用符の外の改行・;・&・&&・|・||・(・) である。heredoc の本文とコメ
  ントは捨てる。$(...)・`...`・引用符の中は、その語の一部として残す。
  """
  segs, cur, heredocs = [], [], []
  i, n = 0, len(cmd)

  def flush():
    text = "".join(cur).strip()
    if text:
      segs.append(text)
    cur.clear()

  def last_char():
    return cur[-1][-1:] if cur else ""

  while i < n:
    c = cmd[i]
    if c == "'":
      j = cmd.find("'", i + 1)
      j = n - 1 if j < 0 else j
      cur.append(cmd[i:j + 1])
      i = j + 1
    elif c == '"':
      j = i + 1
      while j < n and cmd[j] != '"':
        j += 2 if cmd[j] == "\\" else 1
      cur.append(cmd[i:j + 1])
      i = j + 1
    elif c == "\\":
      if cmd.startswith("\\\n", i):
        cur.append(" ")
      else:
        cur.append(cmd[i:i + 2])
      i += 2
    elif cmd.startswith("$(", i):
      j = skip_paren(cmd, i + 1)
      cur.append(cmd[i:j])
      i = j
    elif c == "`":
      j = cmd.find("`", i + 1)
      j = n - 1 if j < 0 else j
      cur.append(cmd[i:j + 1])
      i = j + 1
    elif c == "#" and last_char() in ("", " ", "\t"):
      j = cmd.find("\n", i)
      i = n if j < 0 else j
    elif cmd.startswith("<<<", i):
      # A here-string: take all three characters, so that the "<<" after the
      # first one is not read as a heredoc. / here-string は 3 文字まとめて取る。
      # 1 文字だけ進むと、残りの「<<」を heredoc と読み違える。
      cur.append("<<<")
      i += 3
    elif cmd.startswith("<<", i) and HEREDOC.match(cmd, i):
      m = HEREDOC.match(cmd, i)
      delim = next(g for g in (m.group(2), m.group(3), m.group(4)) if g is not None)
      heredocs.append((delim, m.group(1) == "-"))
      cur.append(m.group(0))
      i = m.end()
    elif c == "\n":
      flush()
      i += 1
      # The bodies start on the next line and end at their delimiter lines.
      # 本文は次の行から始まり、区切りの語だけの行で終わる。
      while heredocs:
        delim, strip_tabs = heredocs.pop(0)
        while i < n:
          j = cmd.find("\n", i)
          line = cmd[i:] if j < 0 else cmd[i:j]
          i = n if j < 0 else j + 1
          if (line.lstrip("\t") if strip_tabs else line) == delim:
            break
    elif c == "&" and (last_char() == ">" or cmd.startswith("&>", i)):
      cur.append(c)  # a redirection such as 2>&1 or &> / 2>&1 や &> のリダイレクト
      i += 1
    elif c in ";&|()":
      flush()
      i += 1
    else:
      cur.append(c)
      i += 1
  flush()
  return segs


ASSIGNMENT = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=")
PREFIX_WORDS = {"{", "}", "!", "if", "then", "elif", "else", "while", "until", "do",
                "time", "command", "builtin", "exec", "nohup", "env"}


def words_of(segment):
  """The words of a simple command without assignments and wrappers

  単純コマンドの語から、先頭の代入とラッパー(timeout・env など)を外したもの。
  """
  try:
    words = shlex.split(segment, posix=True)
  except ValueError:
    words = segment.split()
  while words:
    head = words[0]
    if head in PREFIX_WORDS or ASSIGNMENT.match(head):
      words = words[1:]
    elif head == "timeout":
      words = words[1:]
      while words and words[0].startswith("-"):
        opt = words.pop(0)
        if opt in ("-s", "-k", "--signal", "--kill-after") and words:
          words.pop(0)
      words = words[1:]  # the duration / 秒数
    else:
      break
  return words


PROMPT_VALUE_OPTIONS = {"--until", "--timeout"}


def prompt_args(words):
  """(target, text) of "herdr agent prompt <target> <text>", or None

  text が None のときは、本文を引数で渡していない(読めない)。
  """
  if words[:3] != ["herdr", "agent", "prompt"]:
    return None
  positional, rest = [], words[3:]
  while rest:
    word = rest.pop(0)
    if word.startswith("--"):
      if "=" not in word and word in PROMPT_VALUE_OPTIONS and rest:
        rest.pop(0)
      continue
    positional.append(word)
  if not positional:
    return None
  return positional[0], (positional[1] if len(positional) > 1 else None)


TAGS = ("【報告】", "【相談】")


def push_of(words):
  """A push to a commander: (kind, text) / 司令塔あての push を (種類, 本文) で返す

  kind is "【報告】", "【相談】" or "opaque" (the body is a variable or $(...)).
  Returns None for a non-push, a push to someone else, or the template of a brief.
  種類は【報告】・【相談】・opaque(本文が変数か $(...))のどれか。push でないもの、
  司令塔あてでないもの、指示書の雛形のままのものは None を返す。
  """
  args = prompt_args(words)
  if not args or not args[0].startswith("commander-"):
    return None
  text = args[1]
  if text is None or text.lstrip().startswith(("$", "`")):
    return "opaque", ""
  body = text.lstrip()
  for tag in TAGS:
    if body.startswith(tag):
      rest = body[len(tag):].strip()
      after_branch = re.sub(r"^\S+?:\s*", "", rest, count=1)
      if rest.startswith("<") or after_branch.startswith("<"):
        return None  # the template "<一行サマリ>" etc. / 雛形のままの文
      return tag, rest
  return None


TEST = re.compile(r"""^(?:
    mise\s+(?:run\s+)?[\w:./-]*(?:test|lint|check)[\w:./-]*
  | cargo\s+(?:test|clippy|nextest)
  | pytest\b | python3?\s+(?:-\S+\s+)*-m\s+(?:pytest|unittest)
  | python3?\s+(?:-\S+\s+)*\S*_test\.py
  | (?:npm|pnpm|yarn|bun)\s+(?:run\s+)?(?:test|lint|check)\S*
  | go\s+(?:test|vet)
  | nix\s+flake\s+check
  | shellcheck\b
  | make\s+(?:test|check|lint)
  | bash\s+\S*_test\.sh
)""", re.X)


def test_of(words):
  """The verification a simple command runs, or None / 単純コマンドが実行する検証"""
  m = TEST.match(" ".join(words))
  return clip(m.group(0), 60) if m else None


# A cheap test before read_row: only rows with one of these words can hold a
# push, a reply or a verification. / read_row の前の安い検査。この語を含む行だけが
# push・返事・検証を持ちうる。
MAY_MATTER = re.compile(r"herdr|mise|cargo|pytest|python|npm|pnpm|yarn|bun|go |nix|shellcheck|make|_test")


def read_row(command):
  """(pushes, replies, tests) found in one history row / 履歴の 1 行から拾ったもの

  pushes: [(kind, text)], replies: [target], tests: [label]
  """
  pushes, replies, tests = [], [], []
  for seg in split_segments(command):
    words = words_of(seg)
    if not words:
      continue
    push = push_of(words)
    if push:
      pushes.append(push)
    args = prompt_args(words)
    if args:
      replies.append(args[0])
    label = test_of(words)
    if label:
      tests.append(label)
  return pushes, replies, tests


# ---------------------------------------------------------------------------
# atuin history / atuin の履歴
# ---------------------------------------------------------------------------
def home_short(path):
  """Print the home directory as ~ (the output can be pasted in public) / ホームを ~ に縮める"""
  home = os.path.expanduser("~")
  if path == home:
    return "~"
  return "~" + path[len(home):] if path.startswith(home + "/") else path


def env_db_path():
  """The place set by ATUIN_DB_PATH, else None / ATUIN_DB_PATH で決まった置き場

  It is read without running atuin, so it is used before atuin info. The
  db_path of config.toml is not read here: atuin 18.24.8 picks its config file
  by five steps with an exception, and copying that rule would read a file
  atuin does not use. atuin info answers with db_path applied.
  atuin を動かさずに読めるので、atuin info より先に使う。config.toml の db_path は
  ここでは読まない。atuin 18.24.8 は設定ファイルを 5 段の決まりと例外で選ぶので、
  決まりを書き写すと atuin が使わないファイルを読みうる。db_path は atuin info が
  反映して答える。
  """
  value = os.environ.get("ATUIN_DB_PATH")
  return norm_path(value) if value else None


INFO_DB_LINE = re.compile(r"^\s*client db path:\s*(.*?)\s*$")


def info_db_path(atuin_cmd):
  """(path, None) from the "client db path" line of atuin info, or (None, reason)

  atuin info の「client db path」の行から置き場を読む。読めなければ (None, 理由)。
  atuin itself answers, so a new default of atuin is followed. The value is
  quoted in some versions and bare in others; both are accepted.
  atuin 自身が答えるので、atuin が既定を変えても追従する。値は版によって二重引用符で
  囲まれたり囲まれなかったりするので、両方を受ける。
  atuin info opens the database and creates atuin's files on a machine without
  them, as atuin sync does; so it is called only after atuin sync (step 2).
  atuin info は DB を開き、DB が無い機械では atuin sync と同じく atuin のファイルを作る。
  そのため手順 2 の atuin sync の後にだけ呼ぶ。
  """
  code, out, err = run([atuin_cmd, "info"], timeout=INFO_TIMEOUT)
  if code == 124:
    return None, f"atuin info が {INFO_TIMEOUT:g} 秒で終わらなかった"
  if code != 0:
    return None, f"atuin info が失敗した({first_line(err or out) or f'exit {code}'})"
  for line in out.splitlines():
    m = INFO_DB_LINE.match(ANSI.sub("", line))
    if not m:
      continue
    value = m.group(1)
    if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
      value = value[1:-1]
    if value:
      return norm_path(value), None
  return None, "atuin info に client db path の行が無い"


def default_db_paths():
  """atuin's known defaults, newest first / atuin の既知の既定(新しい順)

  $ATUIN_HOME/data (when set), ~/.atuin/data (atuin 18.24), $XDG_DATA_HOME/atuin (older).
  """
  places = []
  atuin_home = os.environ.get("ATUIN_HOME")
  if atuin_home:
    places.append(os.path.join(norm_path(atuin_home), "data", "history.db"))
  places.append(os.path.join(os.path.expanduser("~/.atuin"), "data", "history.db"))
  data = os.environ.get("XDG_DATA_HOME") or os.path.expanduser("~/.local/share")
  places.append(os.path.join(norm_path(data), "atuin", "history.db"))
  return list(dict.fromkeys(places))


def atuin_db_places(atuin_cmd):
  """The places to look for history.db, in order, and how they were found

  history.db を探す置き場(順に試す)と、その求め方。(置き場の並び, 求め方) を返す。
  ATUIN_DB_PATH -> atuin info -> the known defaults. The defaults are tried
  only when atuin info fails, times out or has no line. atuin_cmd is None on a
  machine without atuin; atuin info is not run then, so only the defaults are
  tried (db_path of config.toml cannot be read there).
  ATUIN_DB_PATH → atuin info → 既知の既定 の順。既知の既定は、atuin info が失敗・
  時間切れ・行が読めないときだけ試す。atuin が無い機械では atuin_cmd が None で、
  atuin info を呼ばないので、既知の既定だけを探す(config.toml の db_path は読めない)。
  """
  path = env_db_path()
  if path:
    return [path], "ATUIN_DB_PATH の値"
  reason = None
  if atuin_cmd:
    path, reason = info_db_path(atuin_cmd)
    if path:
      return [path], "atuin info の答え"
  how = "既知の既定"
  if reason:
    how = f"{reason}ので、既知の既定を探した"
  return default_db_paths(), how


class History:
  """Read-only access to atuin's history table / atuin の history 表を読むだけで使う"""

  SELECT = "select timestamp, exit, command, cwd, hostname from history where deleted_at is null"

  def __init__(self, con, columns=()):
    self.con = con
    self.columns = set(columns)

  @classmethod
  def open(cls, atuin_cmd):
    """(History, None) or (None, reason) / 開けなければ理由を返す"""
    places, how = atuin_db_places(atuin_cmd)
    path = next((p for p in places if os.path.isfile(p)), None)
    if path is None:
      # Name the places, so that "not found" is not read as "atuin is not used".
      # 探した置き場を出し、「見つけられない」を「atuin を使っていない」と読ませない。
      return None, (f"atuin の履歴の DB を見つけられない(探した置き場: "
                    f"{'・'.join(home_short(p) for p in places)}。{how})")
    try:
      con = sqlite3.connect("file:" + urllib.parse.quote(path) + "?mode=ro", uri=True, timeout=5)
      columns = {row[1] for row in con.execute("pragma table_info(history)")}
    except sqlite3.Error as exc:
      return None, f"atuin の履歴の DB を開けない({exc})"
    missing = sorted(HISTORY_COLUMNS - columns)
    if missing:
      return None, (f"atuin の履歴の DB の形が想定と違う(無い列: {', '.join(missing)})。"
                    "atuin の版が変わったかもしれない")
    return cls(con, columns), None

  def under(self, path, needle=None):
    """Rows whose cwd is path or below it, oldest first / cwd が path かその下の行(古い順)

    The range "path/" <= cwd < "path0" is the subtree ("/" + 1 = "0"), so a
    sibling such as path-2 never matches, and the cwd index is used.
    「path/」以上「path0」未満が path の下の全部である(「/」の次の文字が「0」)。
    名前が前方一致する隣の path-2 は入らず、cwd の索引が効く。
    """
    rows = []
    extra, args = (" and instr(command, ?) > 0", (needle,)) if needle else ("", ())
    for p in {norm_path(path), os.path.realpath(path)}:
      rows += self.con.execute(
        self.SELECT + " and (cwd = ? or (cwd >= ? and cwd < ?))" + extra, (p, p + "/", p + "0", *args)).fetchall()
    return sorted(set(rows))

  def typed_sql(self):
    """The SQL of typed: 1 typed, 0 an agent's, null when the table does not say

    typed の SQL の式。利用者が手で打った行が 1、エージェントが実行した行が 0、表から
    分からない行が null。
    atuin 18.24 fills author with the login name for a typed row (author_kind
    is null), and with the agent's name for an agent's row (author_kind is
    set). The columns are optional (#859): without them every row is null.
    atuin 18.24 は、手打ちの行の author にログイン名を入れ(author_kind は空)、
    エージェントの行の author にエージェントの名前を入れる(author_kind が入る)。
    これらの列は無くてもよい(#859)。無ければ、全部の行が null になる。
    """
    if {"author", "author_kind"} <= self.columns:
      return "case when author is null then null when author_kind is null then 1 else 0 end"
    return "null"

  def marker_rows(self, exclude_session):
    """Rows that may name a commander, outside one session / 司令塔の目印になりうる行

    (session, timestamp, command, cwd, hostname)。
    A row known to be typed is left out: a typed row never marks a commander
    session (marked_block_end), and previous_session takes the last of these
    rows when the session's rows cannot be read. A row that does not say who
    ran it stays (the side that shows more).
    手打ちと分かる行は外す。手打ちの行は司令塔のセッションの目印にならず
    (marked_block_end)、previous_session は、session の行を読めないときにこれらの
    行の最後を採るためである。だれが実行したかが分からない行は残す(出しすぎる側)。
    """
    like = " or ".join("instr(command, ?) > 0" for _ in MARKER_NEEDLES)
    return self.con.execute(
      "select session, timestamp, command, cwd, hostname from history where deleted_at is null"
      f" and session != ? and ({like}) and ({self.typed_sql()}) is not 1",
      (exclude_session, *MARKER_NEEDLES)).fetchall()

  def session_rows(self, session):
    """Rows of one session, oldest first, or None when they cannot be read

    1 つのセッションの行(古い順)。(timestamp, duration, command, cwd, hostname, typed)。
    typed is 1 for a row the user typed, 0 for a row an agent ran, and None when
    the table does not say (typed_sql). duration is -1 while a command runs.
    The column is optional (#859): without duration nothing is returned.
    typed は、利用者が手で打った行が 1、エージェントが実行した行が 0、表から分からない
    行が None(typed_sql)。duration は、コマンドが動いているあいだ -1 である。この列は
    無くてもよい(#859)。duration が無ければ何も返さない。
    """
    if "duration" not in self.columns:
      return None
    return self.con.execute(
      f"select timestamp, duration, command, cwd, hostname, {self.typed_sql()} from history"
      " where deleted_at is null and session = ? order by timestamp", (session,)).fetchall()


# ---------------------------------------------------------------------------
# The state file / 状態ファイル
# The format is defined in wtclose/SKILL.md, "状態ファイルの書式", and read the
# same way as close_gate.sh does (fm_get, section_body).
# 書式の正は wtclose/SKILL.md の「状態ファイルの書式」。読み方は close_gate.sh
# (fm_get・section_body)とそろえる。
# ---------------------------------------------------------------------------
SEC_WORKERS = "稼働中の worker"
SEC_NEXT = "次の入口"
SEC_WAITING = "ユーザー待ち"
SEC_GOALS = "今やっているゴール"
# The two fixed goal tags of wtclose/references/goal_tags.md: an item that belongs
# to no goal, and an item whose goal the decision maker was not asked about (#1025).
# Neither is a goal to choose, so neither gets a numbered line of the goal table.
# wtclose/references/goal_tags.md の、決まった 2 つの印。どのゴールにも入らない行と、
# どのゴールの行かを決定者に確かめられなかった行である(#1025)。どちらも選べるゴール
# ではないので、ゴールの表の番号の付く行にはならない。
TAG_NONE = "ゴール無し"
TAG_UNKNOWN = "ゴール未確認"
# The word that marks a unit whose quorum review is off, in a line of "next
# entry" (W-142). / 「次の入口」の行で、合議を外した作業単位を表す語(W-142)。
NO_QUORUM_MARK = "--no-quorum"


def unquote(value):
  value = value.strip()
  if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
    value = value[1:-1]
  return value


def frontmatter_get(text, key):
  """A frontmatter value; a top-level key wins over a direct child of metadata:

  frontmatter の値。一番上の階層のキーを優先し、無いときだけ metadata: の直下を読む。
  """
  lines = text.splitlines()
  if not lines or lines[0] != "---":
    return None
  nested, in_meta, child = None, False, None
  for line in lines[1:]:
    if line == "---":
      break
    if re.match(r"^[ \t]*(#.*)?$", line):
      continue
    if line[:1] in (" ", "\t"):
      if not in_meta or nested is not None:
        continue
      indent = re.match(r"^[ \t]*", line).group(0)
      child = child if child is not None else indent
      if indent != child:
        continue
      k, _, v = line[len(indent):].partition(":")
      if k == key:
        nested = unquote(v)
      continue
    in_meta, child = bool(re.match(r"^metadata:[ \t]*$", line)), None
    k, _, v = line.partition(":")
    if k == key:
      return unquote(v)
  return nested


def section_lines(text, title):
  out, inside = [], False
  for line in text.splitlines():
    if re.match(r"^##? ", line):
      if inside:
        break
      inside = line.startswith("## ") and line[3:].rstrip() == title
      continue
    if inside:
      out.append(line)
  while out and not out[-1].strip():
    out.pop()
  while out and not out[0].strip():
    out.pop(0)
  return out


def copied_lines(text, title):
  """The lines of a section to copy: without empty and comment-only ones / 写す節の行(空の行とコメントだけの行を除く)"""
  return [line for line in section_lines(text, title)
          if not re.match(r"^\s*(<!--.*-->)?\s*$", line)]


# ---------------------------------------------------------------------------
# Goal tags / ゴールの印 (#1025)
# The rule of the tag is wtclose/references/goal_tags.md, and the reading is the
# one of count_untagged_items in close_gate.sh, written again here. The two are
# kept equal by a test that sends the same samples through both
# (GoalItemsParityTest in tests/wtload_test.py): when one changes, change the other.
# 印の決まりの正は wtclose/references/goal_tags.md。読み方は close_gate.sh の
# count_untagged_items と同じ決まりを、ここにもう 1 度書いた物である。2 つが同じで
# あることは、同じ標本を両方に通すテスト(tests/wtload_test.py の
# GoalItemsParityTest)が確かめる。片方を変えるときは、もう片方も変える。
# ---------------------------------------------------------------------------
def strip_inline_comments(line):
  """line without every "<!-- ... -->" that closes on it / その行の中で閉じる「<!-- … -->」を全部落とした行"""
  out = ""
  while True:
    start = line.find("<!--")
    if start < 0:
      break
    rest = line[start + 4:]
    end = rest.find("-->")
    if end < 0:
      break
    out += line[:start]
    line = rest[end + 3:]
  return out + line


def goal_tag(item):
  """The goal tag at the head of a first-level item, or None / 1 段目の行の頭のゴールの印。無ければ None

  A tagged item is "- [" + a tag + "]" + a space or a tab. The tag holds neither
  "[" nor "]" and has a character other than spaces and tabs. Only the first "]"
  is looked at.
  印が在る行は「- [」+ 印 +「]」+ 空白かタブ。印は「[」と「]」を含まず、空白とタブで
  ない字を 1 字以上持つ。見るのは最初の「]」だけである。
  """
  if item[2:3] != "[":
    return None
  rest = item[3:]
  close = rest.find("]")
  if close < 0:
    return None
  tag = rest[:close]
  if "[" in tag or not tag.strip(" \t"):
    return None
  return tag if rest[close + 1:close + 2] in (" ", "\t") else None


def lines_outside_block_comments(text):
  """The lines of the file that are not in a block comment, from the top
  ファイルの行のうち、ブロックのコメントの外に在る行を、先頭から順に返す

  The one place that tracks the HTML comments, as count_untagged_items does: a
  block comment starts on a line that begins with "<!--" (after spaces or tabs)
  and runs to the first line that holds "-->"; every line of it, the last one
  included, is left out. A line that begins with "<!--" and closes on itself is
  left out too. "<!--" without a later "-->" is plain text, so a forgotten "-->"
  never hides the lines after it. The lines are split at "\\n" only, as awk
  splits them.
  HTML のコメントを追う、ただ 1 つの場所。count_untagged_items と同じ決まりである。
  ブロックのコメントは、(空白かタブの後ろの)「<!--」で始まる行から、「-->」を含む
  最初の行までで、閉じる行を含めて、その全部の行を落とす。「<!--」で始まって同じ行の
  中で閉じる行も落とす。後ろに「-->」が無い「<!--」は、ただの字として読むので、
  「-->」の書き忘れが後ろの行を隠すことは無い。行は、awk と同じく「\\n」だけで切る。
  """
  lines = text.split("\n")
  # Whether a block comment closes is known only from the lines after it.
  # ブロックのコメントが閉じるかどうかは、後ろの行で決まる。
  last_close = max((k for k, line in enumerate(lines) if "-->" in line), default=-1)
  in_block = False
  for k, line in enumerate(lines):
    if in_block:
      in_block = "-->" not in line
      continue
    if re.match(r"^[ \t]*<!--", line):
      if "-->" in line[line.index("<!--") + 4:]:
        continue
      if last_close > k:
        in_block = True
        continue
    yield line


def section_outside_block_comments(text, title):
  """The lines under "## <title>" that are not in a block comment
  「## <title>」の節の行のうち、ブロックのコメントの外に在る行

  A heading inside a block comment is neither the section nor its end. Whatever
  decides a line, a number or an order of the goal table reads a section here
  (goal_items, Goals); only the copies read it with section_lines.
  ブロックのコメントの中の見出しは、節の始まりにも終わりにもならない。ゴールの表の
  行・数・並び順を決める所は、全部ここから節を読む(goal_items と Goals)。
  section_lines で節を読むのは、写しだけである。
  """
  out, inside = [], False
  for line in lines_outside_block_comments(text):
    if re.match(r"^##? ", line):
      if inside:
        break
      inside = line.startswith("## ") and line[3:].rstrip(" \t") == title
      continue
    if inside:
      out.append(line)
  return out


def goal_items(text, title):
  """[(tag or None, lines)] of the first-level items under "## <title>"
  「## <title>」の節の、箇条書きの 1 段目の行ごとの (印か None, 行の list)

  lines is the item and the lines that follow it, as they were written, down to
  the next item or the end of the section; empty lines and the lines of a block
  comment are left out. The items "- 無し" / "- なし" are not returned. The
  section is read outside the block comments (section_outside_block_comments),
  and a comment that closes on the line of an item is dropped before the tag is
  read.
  lines は、1 段目の行と、その行に続く行(次の 1 段目の行か、節の終わりの前まで)を
  字面のまま持つ。空の行と、ブロックのコメントの行は入れない。「- 無し」「- なし」の
  行は返さない。節は、ブロックのコメントの外から読む
  (section_outside_block_comments)。1 段目の行の中で閉じるコメントは、印を読む前に
  落とす。
  """
  items, current = [], None
  for line in section_outside_block_comments(text, title):
    if not line.startswith("- "):
      if current is not None and line.strip():
        current.append(line)
      continue
    plain = strip_inline_comments(line)
    if plain[2:].strip(" \t") in ("無し", "なし"):
      current = None
      continue
    current = [line]
    items.append((goal_tag(plain), current))
  return items


# A line of "今やっているゴール" that names a chosen goal: "- 表: [<tag>] ..." is
# the goal the decision maker and the commander work on in dialogue, "- 裏: ..."
# is a goal handed to a worker (wtclose/references/goal_tags.md).
# 「今やっているゴール」の節の、選ばれているゴールの行。「- 表: [<印>] …」は決定者と
# 司令塔が対話で進めるゴール、「- 裏: …」は worker に渡して進めるゴールである。
# The tag follows the rule of goal_tag(): it holds a character other than spaces
# and tabs, and a space or a tab comes after "]" (review of #1030).
# 印は goal_tag() と同じ決まりで読む。空白とタブでない字を 1 字以上持ち、「]」の
# 直後に空白かタブが在る(#1030 のレビュー)。
GOAL_LINE = re.compile(r"^- (表|裏): \[([^\[\]]*[^\[\] \t][^\[\]]*)\][ \t]")


class Goals:
  """What the goal table and --goal read from the state file / ゴールの表と --goal が状態ファイルから読む物

  section  the lines of "今やっているゴール" to copy, as step_next copies "次の入口":
           a copy does not track the comments, since no line of a copy is read
           as a word of this script
           「今やっているゴール」の節の、写す行。step_next の「次の入口」の写しと同じ
           読み方である。写しは、コメントを追わない。写しの行は、このスクリプトの
           言葉として読まれないためである
  items    {section title: goal_items()} of "ユーザー待ち" and "次の入口"
  chosen   [(tag, "表" or "裏", line)] of the lines of "今やっているゴール" that
           start with "- 表: [tag]" or "- 裏: [tag]", read outside the block
           comments as the items are (review of #1030): a line kept in a comment
           chooses no goal. A comment that closes on the line is dropped before
           the tag is read; line is the line as it was written
           「今やっているゴール」の節の、「- 表: [印]」か「- 裏: [印]」で始まる行。
           行と同じく、ブロックのコメントの外から読む(#1030 のレビュー)。コメントに
           残した行は、ゴールを選ばない。行の中で閉じるコメントは、印を読む前に
           落とす。line は、字面のままの行である
  side     {chosen goal: "表" or "裏"}, in the order of the section; the first
           line of a tag wins, and the two fixed tags are not goals
           選ばれているゴールと、表か裏か。節に出た順。同じ印は先の行を採り、決まった
           2 つの印はゴールに数えない
  order    the goals to choose from: the chosen ones first, then the other tags
           in the order they first appear in "ユーザー待ち" and then "次の入口"
           選べるゴール。選ばれているゴールが先で、残りは「ユーザー待ち」「次の入口」の
           順に見て、印が初めて出た順
  """
  SECTIONS = (SEC_WAITING, SEC_NEXT)
  FIXED = (TAG_NONE, TAG_UNKNOWN)

  def __init__(self, text):
    self.section = copied_lines(text, SEC_GOALS)
    self.items = {title: goal_items(text, title) for title in self.SECTIONS}
    self.chosen = []
    for line in section_outside_block_comments(text, SEC_GOALS):
      found = GOAL_LINE.match(strip_inline_comments(line))
      if found:
        self.chosen.append((found.group(2), found.group(1), line))
    self.side = {}
    for tag, side, _line in self.chosen:
      if tag not in self.FIXED:
        self.side.setdefault(tag, side)
    self.order = list(self.side)
    for title in self.SECTIONS:
      for tag, _lines in self.items[title]:
        if tag is not None and tag not in self.FIXED and tag not in self.order:
          self.order.append(tag)

  def count(self, tag):
    """(items of "ユーザー待ち", items of "次の入口") with this tag; None is "no tag" / その印の行数。None は印の無い行"""
    return tuple(sum(1 for found, _lines in self.items[title] if found == tag) for title in self.SECTIONS)

  def counts(self, tag):
    waiting, nxt = self.count(tag)
    return f"{SEC_WAITING} {waiting}・{SEC_NEXT} {nxt}"

  def chosen_lines(self, tag):
    """The lines of "今やっているゴール" that start with "- 表: [tag]" or "- 裏: [tag]" / その印の、表か裏の行"""
    return [line for found, _side, line in self.chosen if found == tag]

  def known(self):
    """The tags --goal can read: order, then each fixed tag that has a line / --goal で読める印"""
    return self.order + [tag for tag in self.FIXED if any(self.count(tag)) or self.chosen_lines(tag)]


WORKER_LINE = re.compile(r"^\s*[-*]\s+([^\s(（]+)\s*[(（](.*)$")


def state_workers(text):
  """[(name, pane, worktree)] from "稼働中の worker" / 「稼働中の worker」の行から"""
  out = []
  for line in section_lines(text, SEC_WORKERS):
    m = WORKER_LINE.match(line)
    if not m:
      continue
    inner = m.group(2)
    pane = re.search(r"pane\s+([^\s、,)）]+)", inner)
    tree = re.search(r"worktree\s+(?:`([^`]+)`|([^\s、,)）]+))", inner)
    out.append((m.group(1), pane.group(1) if pane else None,
                norm_path((tree.group(1) or tree.group(2)) if tree else "")))
  return out


SEC_REMAINING = "残っているもの"
OUTSIDE_TAG = "別のセッションの管轄"
OUTSIDE_FOLD = "別のセッションの管轄"
REPO_RE = r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+"
REMAINING_ITEM = re.compile(r"^\s*[-*]\s+\[([^\]]+)\]\s*(.*)$")
REMAINING_PR = re.compile(rf"^PR\s*({REPO_RE})?#([0-9]+)")
REMAINING_WT_QUOTED = re.compile(r"^worktree\s+`([^`]+)`")
REMAINING_WT = re.compile(r"^worktree\s+([^\s`]+)")


def own_repo(top):
  """owner/repo of this repository from the origin URL, as close_gate.sh does

  自分のリポジトリの owner/repo を origin の URL から求める(close_gate.sh と同じ)。
  """
  code, out, _ = run(["git", "-C", top, "remote", "get-url", "origin"], timeout=15)
  url = out.strip().rstrip("/") if code == 0 else ""
  url = url[:-4] if url.endswith(".git") else url
  m = re.search(rf"[/:]({REPO_RE})$", url)
  return m.group(1) if m else None


def outside_marks(text, own):
  """(PR numbers, worktree paths) that "残っているもの" marks as 別のセッションの管轄

  「残っているもの」が別のセッションの管轄とした (PR の番号, worktree のパス)。
  The lines are read as close_gate.sh's parse_remaining reads them. A PR line
  with an owner/repo qualifier counts only when it names this repository.
  行は close_gate.sh の parse_remaining と同じに読む。owner/repo の修飾子が付いた
  PR の行は、このリポジトリを名指ししているときだけ使う。
  """
  prs, trees = set(), set()
  for line in section_lines(text, SEC_REMAINING):
    m = REMAINING_ITEM.match(line)
    if not m or m.group(1) != OUTSIDE_TAG:
      continue
    rest = m.group(2)
    pr = REMAINING_PR.match(rest)
    if pr:
      if pr.group(1) is None or (own and pr.group(1).lower() == own.lower()):
        prs.add(int(pr.group(2)))
      continue
    tree = REMAINING_WT_QUOTED.match(rest) or REMAINING_WT.match(rest)
    if tree:
      trees.add(norm_path(tree.group(1)))
  return prs, trees


AS_OF_FORMAT = re.compile(r"^\d{4}-\d{2}-\d{2} \d{2}:\d{2}$")


def choose_state_file(mem_dir, project):
  """(file name, text, suffixed) of the one state file to read, or (None, None, False)

  読む状態ファイル 1 枚の (名前, 中身, サフィックス付きか)。無ければ (None, None, False)。
  The state file is one per project, state_commander-<project>.md, also when
  the commander has a suffixed name (#842, the second comment, 1). A suffixed
  file written under the older rule (state_commander-<project>-*.md) is read
  instead only when its as_of is newer; on a tie the plain one wins.
  状態ファイルは、司令塔がサフィックス付きの名前を名乗っていても、1 プロジェクトに
  1 枚の state_commander-<project>.md である(#842 の 2 つ目のコメントの 1)。これまで
  の決まりで書かれたサフィックス付きのファイル(state_commander-<project>-*.md)は、
  as_of が新しいときだけ代わりに読む。同じなら、サフィックス無しを読む。
  """
  plain = f"state_commander-{project}.md"
  try:
    names = sorted(os.listdir(mem_dir))
  except OSError:
    names = []
  candidates = []
  for name in names:
    if name != plain and not (name.startswith(f"state_commander-{project}-") and name.endswith(".md")):
      continue
    try:
      with open(os.path.join(mem_dir, name), encoding="utf-8") as f:
        text = f.read()
    except OSError:
      continue
    as_of = frontmatter_get(text, "as_of") or ""
    candidates.append((as_of if AS_OF_FORMAT.match(as_of) else "", name == plain, name, text))
  if not candidates:
    return None, None, False
  _as_of, _plain, name, text = max(candidates, key=lambda c: (c[0], c[1]))
  return name, text, name != plain


class State:
  def __init__(self):
    self.text = None
    self.as_of = None      # "YYYY-MM-DD HH:MM"
    self.as_of_ns = None
    self.name = None       # state_commander-<project>.md
    self.workers = []


def at_project(cwd, main_root):
  """cwd is the main checkout, below it, or a directory of the same name

  cwd が main のチェックアウトかその下か、同じ名前のディレクトリ(別の機械は別の
  パスに置きうる)。herdr の worktree は worker のものなので外す。
  """
  if "/.herdr/worktrees/" in cwd:
    return False
  return is_under(cwd, main_root) or os.path.basename(norm_path(cwd)) == os.path.basename(norm_path(main_root))


def script_word(words):
  """The script a simple command runs: "bash x.sh", "python3 -I x.py" or "x.sh"

  単純コマンドが実行するスクリプトの語と、その後ろの語を返す。
  """
  if re.match(r"^(?:ba|z)?sh$|^python3?(?:\.\d+)?$", os.path.basename(words[0])):
    rest = words[1:]
    while rest and rest[0].startswith("-"):
      rest = rest[1:]
    return (rest[0], rest[1:]) if rest else (None, [])
  return words[0], words[1:]


def commander_marker(words, cwd, base, main_root):
  """A simple command that names a commander of this project / この司令塔の名乗りか

  - "bash .../commander_rename.sh" (not --base) run at the project
  - "python3 -I .../wtload.py" (neither --no-rename nor --goal) run at the project
  - "herdr agent rename <pane> <base or base-...>", or the literal
    "commander-$(...)" of the old /wt step 3 run at the project (before #842)
  """
  if words[:3] == ["herdr", "agent", "rename"] and len(words) >= 5:
    target = words[4]
    if base and (target == base or target.startswith(base + "-")):
      return True
    return target.startswith("commander-$(") and at_project(cwd, main_root)
  if not at_project(cwd, main_root):
    return False
  word, rest = script_word(words)
  name = os.path.basename(word or "")
  if name == RENAME_SCRIPT:
    return "--base" not in rest
  if name == LOAD_SCRIPT:
    # --goal reads the state file only and names nobody (#1025): a run of it,
    # by the commander or by anyone who looks at the state, starts no session.
    # --goal は状態ファイルを読むだけで、名前を付けない。司令塔が流しても、状態を
    # 見るだけのだれかが流しても、セッションの始まりには数えない。
    return "--no-rename" not in rest and "--goal" not in rest
  return False


def marks_commander(command, cwd, base, main_root):
  """A history row holds a commander marker / 履歴の行が司令塔の目印を含むか"""
  if not any(needle in command for needle in MARKER_NEEDLES):
    return False
  for seg in split_segments(command):
    words = words_of(seg)
    if words and commander_marker(words, cwd, base, main_root):
      return True
  return False


def runs_load_script(command):
  """A history row runs wtload.py (with any option) / 履歴の行が wtload.py を実行するか"""
  if LOAD_SCRIPT not in command:
    return False
  for seg in split_segments(command):
    words = words_of(seg)
    if words and os.path.basename(script_word(words)[0] or "") == LOAD_SCRIPT:
      return True
  return False


def marked_block_end(rows, base, main_root, leave_last):
  """(end ns, host) of the last block of rows that holds a marker, or None

  行を手打ちの行で区切ったかたまりのうち、このプロジェクトの目印を含む最後のかたまりの
  (終わりの時刻, ホスト)。見つからなければ None。
  rows are session_rows() rows of one atuin session, oldest first. The own
  atuin session (earlier_in_session) and the others (previous_session) are
  read by this one rule (#861). ATUIN_SESSION belongs to the shell, not to the
  commander: one shell holds every Claude Code started from it, and the user's
  own commands after it ended. While Claude Code runs it owns the shell, so a
  row the user typed stands between two agent sessions.
  - The rows are cut into blocks at the typed rows. A typed row is only a cut
    and belongs to no block, even when it holds a marker: the commander does
    not hold the shell while the user types (the real markers are agent rows).
  - With leave_last, the block after the last typed row is left out (the own
    session, which holds the own run). Without it (another atuin session holds
    no own run), that block is a candidate too.
  - Of the candidate blocks, the last one that holds a marker of this project
    is the commander session, and its last row is the end. A block without a
    marker (a Claude Code of another repository, or one that never named
    itself the commander) is never taken.
  - When no row says who ran it (an older atuin), the time of the last marker
    is used: the commander was surely there then.
  - When the block that is taken holds a row that does not say who ran it (old
    and new rows mixed), that row may be a typed row the cut missed, and the
    rows after it may be another repository's. The time of the last marker in
    the block is used then, too.
  rows は 1 つの atuin の session の session_rows() の行(古い順)。自分の atuin の
  session(earlier_in_session)とほかの session(previous_session)を、この 1 つの
  決まりで読む(#861)。ATUIN_SESSION はシェルのもので、司令塔のものではない。1 つの
  シェルは、そこから起動した全部の Claude Code と、それを終えた後の利用者のコマンドを
  持つ。Claude Code が動いているあいだはシェルを Claude Code が占有するので、手打ちの
  行は 2 つのエージェントのセッションのあいだに入る。
  - 行を手打ちの行で区切る。手打ちの行は区切りであって、目印を含んでいてもどの
    かたまりにも入らない。利用者が手で打っているあいだ、司令塔はシェルに居ない(実物の
    目印はエージェントの行である)。
  - leave_last のときは、最後の手打ちの行より後のかたまり(自分の実行が入っている
    自分のセッション)を外す。leave_last でないとき(ほかの atuin の session には自分の
    実行が無い)は、そのかたまりも候補にする。
  - 候補のかたまりのうち、このプロジェクトの目印を含む最後のかたまりが司令塔の
    セッションで、その最後の行が終わりである。目印の無いかたまり(別のリポジトリの
    Claude Code や、司令塔を名乗らなかった Claude Code)は採らない。
  - だれが実行したかがどの行からも分からないとき(古い atuin)は、最後の目印の時刻を
    使う。その時刻には、司令塔が確かに居た。
  - 採るかたまりに、だれが実行したかが分からない行が混ざっているとき(古い行と新しい
    行の混在)は、その行が区切りそこねた手打ちの行で、その後ろが別のリポジトリの行で
    ありうる。このときも、かたまりの中の最後の目印の時刻を使う。
  """
  def marked(row):
    return marks_commander(row[2], row[3], base, main_root)

  if all(row[5] is None for row in rows):
    return next(((row[0], row[4]) for row in reversed(rows) if marked(row)), None)
  if leave_last:
    cuts = [i for i, row in enumerate(rows) if row[5] == 1]
    if not cuts:
      return None
    rows = rows[:cuts[-1]]
  block = []  # newest first / 新しい順
  for row in reversed(rows):
    if row[5] != 1:
      block.append(row)
      continue
    if any(marked(r) for r in block):
      break
    block = []
  last_marker = next((r for r in block if marked(r)), None)
  if last_marker is None:
    return None
  end = last_marker if any(r[5] is None for r in block) else block[0]
  return end[0], end[4]


def earlier_in_session(history, current, base, main_root):
  """(end ns, host) of the previous commander session inside the own atuin session, or None

  今の ATUIN_SESSION の中に居た、前の司令塔のセッションの (最後の行の時刻, ホスト)。
  A Claude Code started again from the same shell keeps ATUIN_SESSION (#859).
  The run of wtload.py that reads this is the last row that is still running
  (duration -1). Only the rows before it are read, by marked_block_end with
  the own block left out. Without that row (or without the duration column),
  nothing is returned: the rows before the own run cannot be told apart.
  同じシェルから起動し直した Claude Code は、同じ ATUIN_SESSION を持つ(#859)。
  これを読んでいる wtload.py の実行は、まだ動いている最後の行(duration が -1)で
  ある。それより前の行だけを、自分のかたまりを外して marked_block_end で読む。その行が
  無ければ(duration の列が無いときを含む)、今の実行より前の行を見分けられないので、
  何も返さない。
  """
  rows = history.session_rows(current)
  if not rows:
    return None
  running = [i for i, row in enumerate(rows) if row[1] == -1 and runs_load_script(row[2])]
  if not running:
    return None
  return marked_block_end(rows[:running[-1]], base, main_root, leave_last=True)


def previous_session(history, base, main_root):
  """(end ns, host) of the previous commander session of this project, or None

  前の司令塔のセッションの (最後のコマンドの時刻, ホスト)。見つからなければ None。
  The other atuin sessions are found by their markers, and each is read whole
  by marked_block_end: it holds no own run, so its last block is a candidate
  too (#861). The last row of such a session is not used: the user may type on
  in that shell after the commander ended, or run another repository's Claude
  Code there. Without the duration column session_rows gives nothing, and the
  time of the last marker of the session is used (the side that shows more).
  marker_rows leaves out the rows known to be typed, so a typed marker is not
  used there either.
  The own atuin session (ATUIN_SESSION, which atuin's shell integration
  exports) is read by earlier_in_session. The latest of them is returned.
  Without ATUIN_SESSION the own session cannot be told apart, so nothing is
  returned.
  ほかの atuin の session は目印で見つけ、それぞれの全部の行を marked_block_end で
  読む。ほかの session には自分の実行が無いので、最後のかたまりも候補にする(#861)。
  その session の最後の行は使わない。司令塔を終えた後も、利用者はそのシェルで手打ちを
  続けたり、別のリポジトリの Claude Code を動かしたりしうる。duration の列が無いと
  session_rows は何も返さないので、その session の最後の目印の時刻を使う(出しすぎる
  側)。marker_rows は手打ちと分かる行を外すので、ここでも手打ちの目印は使わない。
  自分の atuin の session(atuin のシェル連携が export する ATUIN_SESSION)は、
  earlier_in_session で読む。それらのうち最も遅いものを返す。ATUIN_SESSION が無いと
  自分のセッションを見分けられないので、何も返さない。
  """
  current = os.environ.get("ATUIN_SESSION")
  if not current:
    return None
  last_marks = {}  # session -> (ns, host) of its last marker / その session の最後の目印
  for session, ts, command, cwd, host in history.marker_rows(current):
    if (session not in last_marks or ts > last_marks[session][0]) and marks_commander(command, cwd, base, main_root):
      last_marks[session] = (ts, host)
  best = earlier_in_session(history, current, base, main_root)
  for session, mark in last_marks.items():
    rows = history.session_rows(session)
    end = mark if rows is None else marked_block_end(rows, base, main_root, leave_last=False)
    if end and (best is None or end[0] > best[0]):
      best = end
  return best


AFTER_SESSION = "前のセッションの最後より後"
AFTER_AS_OF = "as_of より後"


def absence_start(ctx, rep):
  """The start of "the absence": (ns, words for "after it", anchor), or (None, None, None)

  「留守のあいだ」の始まり。(ns, 「より後」の言い方, 起点の説明) を返す。
  The later of (a) the state file's as_of and (b) the last command of the
  previous commander session found in the atuin history. Both are times the
  commander was surely there, so the later one hides nothing it had not seen.
  Without (b) it falls back to (a), the side that shows more. When (b) ran on
  another machine, that commander could not receive this machine's pushes, so
  the note is printed and (a) is used. When another commander of this project
  is alive in herdr, (b) may be that live session, so (a) is used too.
  (a) 状態ファイルの as_of と、(b) atuin の履歴から見つけた前の司令塔のセッションの
  最後のコマンドの時刻の、遅いほう。どちらも司令塔が確かに居た時刻なので、遅いほう
  を採っても見落としが出ない。(b) が無ければ (a) に戻る(出しすぎる側)。(b) が別の
  機械のときは、その司令塔はこの機械の worker の push を受け取れていないので、注意を
  出して (a) を使う。このプロジェクトの別の司令塔が herdr で動いているときも、(b) が
  その司令塔のセッションでありうるので (a) を使う。
  """
  a = ctx.state.as_of_ns
  b = None
  found = previous_session(ctx.history, ctx.base, ctx.main_root) if ctx.history else None
  if found:
    end, host = found
    if (host or "").split(":")[0].lower() != this_host():
      rep.note("前のセッションは別の機械で動いていた。その司令塔は、この機械の worker の push を"
               "受け取れていない。留守のあいだは as_of から数える",
               "その機械で動いていた worker の作業単位は、pane でなく PR と状態ファイルで確かめる")
    elif not ctx.other_commanders:
      b = end
  if b is not None and (a is None or b >= a):
    return b, AFTER_SESSION, f"前のセッションの最後 {hm(b)}"
  if a is not None:
    return a, AFTER_AS_OF, f"as_of {ctx.state.as_of}"
  return None, None, None


# ---------------------------------------------------------------------------
# Units / 作業単位
# ---------------------------------------------------------------------------
GH_FAILED = object()  # PR state could not be checked / PR の状態を確かめられなかった

PR_TURNS = {
  # The same handling as "### 2. gh の関所の取り直し" of ~/.claude/agents/secretary.md,
  # where the gate of /wt step 6 lives now (#842, the first comment, 2.5).
  # 対応は、/wt の手順 6 の関所の今の置き場である ~/.claude/agents/secretary.md の
  # 「### 2. gh の関所の取り直し」とそろえる(#842 の 1 つ目のコメントの 2.5)。
  "CLEAN": ("司令塔の番: マージできる(CLEAN)", True),
  "BEHIND": ("司令塔の番: main に追随させる(BEHIND。gh pr update-branch)", True),
  "DIRTY": ("司令塔の番: main と衝突している(DIRTY。worker に差し戻すか、利用者に上げる)", True),
  # BLOCKED mixes "CI is running" with "a review is unresolved".
  # BLOCKED は「CI の途中」と「未解決のレビュー」が混ざる。
  "BLOCKED": ("司令塔の番: 止まっている理由を確かめる(BLOCKED。CI の途中か、未解決のレビューか)", True),
  "UNSTABLE": ("司令塔の番: 必須でないチェックが通っていない(UNSTABLE)", True),
  # UNKNOWN lasts the few seconds GitHub recalculates. / GitHub が再計算する数秒の値。
  "UNKNOWN": ("外を待っている(UNKNOWN。GitHub が状態を計算している)", False),
}


def pr_turn(pr):
  """(text, is it the commander's turn) for an open PR / open の PR がだれの番か

  CHANGES_REQUESTED comes before the table. A value GitHub adds later goes to
  the commander, so that it never sinks silently into "waiting outside".
  CHANGES_REQUESTED は表より先に見る。GitHub が後から足した値は司令塔の番にして、
  黙って外待ちに沈めない。
  """
  if pr.get("reviewDecision") == "CHANGES_REQUESTED":
    return "司令塔の番: レビューで直しを求められている(CHANGES_REQUESTED)", True
  status = pr.get("mergeStateStatus") or "UNKNOWN"
  return PR_TURNS.get(status, (f"司令塔の番: 知らない状態 {status} を確かめる", True))


class Unit:
  def __init__(self, path, branch, prunable=False):
    self.path = path
    self.branch = branch
    self.prunable = prunable
    self.rows = []
    self.pushes = []       # [(ts, kind, text)]
    self.letters = []      # [Letter] left in the mailbox (#947) / 郵便受けに残っている手紙
    self.tests = []        # [(ts, exit, label)]
    self.names = set()     # herdr names and pane ids of its workers / worker の名前と pane
    self.live = []         # [(name, status)] alive in herdr now / いま herdr に居る worker
    self.listed = []       # names in the state file's "稼働中の worker"
    self.pr = None
    self.commit_ns = None
    self.open_ask = None
    self.silent_asks = []
    self.moved = False
    self.after = 0
    self.pr_event = None
    self.rank = None
    self.turn = None
    self.last = None
    self.outside = False   # 別のセッションの管轄 in the state file / 状態ファイルが管轄の外とした


def linked_worktrees(main_root):
  """[Unit] for every linked worktree (not the main checkout) / linked worktree ごとに 1 つ"""
  code, out, err = run(["git", "-C", main_root, "worktree", "list", "--porcelain"], timeout=15)
  if code != 0:
    raise RuntimeError(f"git worktree list: {first_line(err)}")
  units, cur = [], None
  for line in out.splitlines() + [""]:
    if line.startswith("worktree "):
      cur = {"path": line[9:], "branch": None, "prunable": False}
    elif cur is not None and line.startswith("branch "):
      cur["branch"] = line[7:].removeprefix("refs/heads/")
    elif cur is not None and line.startswith("detached"):
      cur["branch"] = "(detached)"
    elif cur is not None and line.startswith("prunable"):
      cur["prunable"] = True
    elif not line and cur is not None:
      if norm_path(cur["path"]) != norm_path(main_root):
        units.append(Unit(cur["path"], cur["branch"] or "(no branch)", cur["prunable"]))
      cur = None
  return units


def fetch_prs(repo, branches):
  """({branch: newest PR}, reason, failed branches) / ブランチごとの最新の PR

  When the whole list fails, the dict is None. When a query for one branch
  fails, that branch maps to GH_FAILED and is never read as "no PR".
  一覧の全体が失敗したら辞書は None。ブランチ 1 本の問い合わせが失敗したら、その
  ブランチは GH_FAILED になり、「PR が無い」とは読まない。
  """
  fields = "number,state,headRefName,mergeStateStatus,reviewDecision,createdAt,mergedAt,closedAt"
  code, out, err = run(["gh", "pr", "list", "--state", "all", "--limit", str(PR_LIST_LIMIT),
                        "--json", fields], cwd=repo, timeout=GH_TIMEOUT)
  if code != 0:
    return None, first_line(err or out) or f"exit {code}", []
  try:
    prs = json.loads(out or "[]")
  except json.JSONDecodeError:
    return None, "gh の出力が JSON ではない", []
  newest = {}
  for pr in sorted(prs, key=lambda p: -p.get("number", 0)):
    newest.setdefault(pr.get("headRefName"), pr)
  # The list stops at the newest PR_LIST_LIMIT PRs; ask the rest one by one.
  # 一覧は新しい PR_LIST_LIMIT 本で止まるので、残りは 1 本ずつ問い合わせる。
  failed = []
  if len(prs) >= PR_LIST_LIMIT:
    for branch in branches:
      if branch in newest or branch.startswith("("):
        continue
      code, out, err = run(["gh", "pr", "list", "--head", branch, "--state", "all", "--limit", "1",
                            "--json", fields], cwd=repo, timeout=GH_TIMEOUT)
      try:
        found = json.loads(out or "[]") if code == 0 else None
      except json.JSONDecodeError:
        found = None
        err = "gh の出力が JSON ではない"
      if found is None:
        newest[branch] = GH_FAILED
        failed.append((branch, first_line(err or out) or f"exit {code}"))
      elif found:
        newest[branch] = found[0]
  return newest, None, failed


def commit_ns(unit, main_root):
  """The time of the last commit of the unit (ns), or None / 作業単位の最後のコミットの時刻"""
  if os.path.isdir(unit.path):
    args = ["git", "-C", unit.path, "log", "-1", "--format=%ct"]
  elif not unit.branch.startswith("("):
    args = ["git", "-C", main_root, "log", "-1", "--format=%ct", unit.branch, "--"]
  else:
    return None
  code, out, _ = run(args, timeout=15)
  try:
    return int(out.strip()) * NS if code == 0 else None
  except ValueError:
    return None


def bind_workers(units, agents, state):
  """Tie herdr agents and the state file's workers to units / worker を作業単位に結び付ける

  A reply counts only when it is sent to a worker of that unit by name. herdr
  lists the agents that are alive now only, so the state file's "稼働中の
  worker" lines (name and worktree) are used too. Pane IDs are never matched:
  herdr packs them again after a pane closes, so an old ID may belong to
  another worker now. A unit whose worker has no name has no reply.
  返事は、その作業単位の worker の名前あてのときだけ数える。herdr は今居る agent
  しか出さないので、状態ファイルの「稼働中の worker」の行(名前と worktree)も使う。
  pane ID は照合に使わない。herdr は閉じた pane の ID を詰め直すので、古い ID は
  今は別の worker のものでありうる。名前の無い worker の作業単位は、返事なしの側に倒れる。
  """
  for unit in units:
    for agent in agents or []:
      if any(is_under(agent.get(k) or "", unit.path) for k in ("cwd", "foreground_cwd")):
        name = agent.get("name")
        if name:
          unit.names.add(name)
        unit.live.append((name or agent.get("pane_id") or "?", agent.get("agent_status") or "?"))
    for name, _pane, tree in state.workers:
      if tree and norm_path(tree) == norm_path(unit.path):
        unit.names.add(name)
        unit.listed.append(name)


def read_units(units, history, main_root, since):
  """Fill pushes, tests, asks and motion from the history / 履歴から push・検証・相談・動きを埋める"""
  replies = []
  here = this_host()
  if history is not None:
    for ts, code, command, cwd, host in history.under(main_root, "herdr agent prompt"):
      # A reply counts only when it was sent on this machine and the line
      # ended with 0. herdr addresses are per machine, so a prompt sent on
      # another machine never reached a worker here; a failed send (no such
      # agent) or an unfinished line (-1) reached nobody, and a compound line
      # that failed as a whole cannot show that its prompt succeeded.
      # 返事として数えるのは、この機械で送り、行が 0 で終わったものだけ。herdr の
      # 宛先は機械ごとなので、別の機械の prompt はこの機械の worker に届かない。
      # 失敗した送信(宛先が居ない)と終わっていない行(-1)は誰にも届いていない。
      # 行の全体が失敗した複合コマンドは、prompt が通ったことを示せない。
      if code != 0 or (host or "").split(":")[0].lower() != here:
        continue
      if any(is_under(cwd, u.path) for u in units):
        continue
      for target in read_row(command)[1]:
        replies.append((ts, target))
  for unit in units:
    if history is not None:
      unit.rows = history.under(unit.path)
    for ts, code, command, _cwd, _host in unit.rows:
      if not MAY_MATTER.search(command):
        continue
      pushes, _replies, tests = read_row(command)
      unit.pushes += [(ts, kind, text) for kind, text in pushes]
      unit.tests += [(ts, code, label) for label in tests]
    asks = [p for p in unit.pushes if p[1] == "【相談】"]

    def answered(ask_ts):
      return any(ts > ask_ts and target in unit.names for ts, target in replies)

    # Waiting = the last push is an ask with no reply after it (2.4).
    # 返事待ち = 最後の push が【相談】で、その後に返事が無い(2.4)。
    if unit.pushes and unit.pushes[-1][1] == "【相談】" and not answered(unit.pushes[-1][0]):
      unit.open_ask = unit.pushes[-1]
    unit.silent_asks = [a for a in asks if a is not unit.open_ask and since is not None
                        and a[0] > since and not answered(a[0])]
    if since is not None:
      unit.after = sum(1 for r in unit.rows if r[0] > since)
      unit.moved = unit.after > 0


# ---------------------------------------------------------------------------
# Letters in the mailbox (#947) / 郵便受けの手紙
# Workers on a brief of #947 or later post 【相談】 and 【報告】 to the mailbox
# with "claude_mail.sh post" instead of pushing them to the commander's pane.
# A letter stays until the commander acks it, so a consult that is still in the
# mailbox is a consult waiting for a reply. Workers on an older brief still push
# to the pane, so the history (read_units) is read as well.
# #947 より後の作業指示で動く worker は、【相談】と【報告】を司令塔の pane に push
# せず、claude_mail.sh post で郵便受けに入れる。手紙は司令塔が ack するまで残るので、
# 郵便受けに残っている【相談】は返事を待っている【相談】である。それより前の作業指示で
# 動く worker はまだ pane に push を送るので、履歴(read_units)も読む。
# ---------------------------------------------------------------------------
# One line of "claude_mail.sh list --kind consult,report", as show_mail prints a
# letter: "<label> <key> 宛先=<address> 差出人=<sender> 時刻=<time> 用件=<subject>
# | 扱い終えたら: <ack>". A letter of post has no document.
# claude_mail.sh の show_mail が手紙 1 通を出す 1 行。post の手紙は文書を持たない。
LETTER_LINE = re.compile(r"^(【相談】|【報告】) (\S+) 宛先=(\S+) 差出人=(\S+) 時刻=(\S+) 用件=(.*)$")
ACK_HINT = " | 扱い終えたら: "
# The wait for the letters of one worker (/wt step 5) / worker 1 つの手紙の待ち受け(/wt の手順 5)
WAIT_COMMAND = "bash ~/.claude/skills/wt/worker_wait.sh"
# What worker_wait.sh accepts as <agent> and <sender> / worker_wait.sh が <agent> と <差出人> に受ける形
WAIT_AGENT = re.compile(r"[A-Za-z0-9][A-Za-z0-9._:-]*")
WAIT_SENDER = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]*")


class Letter:
  def __init__(self, kind, key, sender, ts, subject, ack):
    self.kind = kind       # "【相談】" or "【報告】"
    self.key = key
    self.sender = sender
    self.ts = ts           # epoch ns, or None when the time cannot be read / 読めなければ None
    self.subject = subject
    self.ack = ack         # the ack command, or "" / ack のコマンド。無ければ ""


def letter_ns(text):
  """claude_mail.sh's "2026-12-13T22:59:20+0900" as epoch ns, or None / 手紙の時刻をエポック ns に"""
  try:
    return int(dt.datetime.strptime(text, "%Y-%m-%dT%H:%M:%S%z").timestamp() * NS)
  except ValueError:
    return None


def parse_letter(line):
  """A Letter from one line of the list, or None / 一覧の 1 行を Letter にする。読めなければ None"""
  m = LETTER_LINE.match(line.strip())
  if not m:
    return None
  kind, key, _address, sender, when, rest = m.groups()
  subject, hint, ack = rest.rpartition(ACK_HINT)
  if not hint:
    subject, ack = rest, ""
  return Letter(kind, key, sender, letter_ns(when), subject, ack.strip())


def read_letters(ctx, rep):
  """The consults and reports of workers in the mailbox / 郵便受けの worker の【相談】【報告】

  Read at the main checkout with --no-sync: post puts a letter without a sync,
  so the letters of workers on this machine are readable at once, and step 2
  has already run atuin sync. A line that is not a letter is shown as a note,
  so that a change of the format does not hide a letter.
  main のチェックアウトで --no-sync を付けて読む。post は同期せずに置くので、同じ
  機械の worker の手紙はすぐに読め、atuin sync は手順 2 が済ませている。手紙として
  読めない行は注意に出す。書式が変わったときに、手紙を隠さないためである。
  """
  mail = script("WTLOAD_MAIL", os.pardir, os.pardir, "scripts", "claude_mail.sh")
  code, out, err = run(["bash", mail, "list", "--no-sync", "--kind", "consult,report"],
                       cwd=ctx.main_root, timeout=MAIL_TIMEOUT)
  for line in (err or "").splitlines():
    if line.strip():
      rep.note("郵便受けの【相談】【報告】を確かめられなかった"
               f"({ja_part(first_line(line).removeprefix('claude_mail.sh: '))})")
      break
  else:
    if code == 124:
      rep.note(f"郵便受けの【相談】【報告】を確かめられなかった({MAIL_TIMEOUT} 秒で終わらなかった)")
    elif code != 0 and not out.strip():
      rep.note(f"郵便受けの【相談】【報告】を確かめられなかった(exit {code})")
  letters = []
  for line in (out or "").splitlines():
    if not line.strip():
      continue
    letter = parse_letter(line)
    if letter is None:
      rep.note(f"郵便受けの行を手紙として読めなかった: {clip(line)}")
    else:
      letters.append(letter)
  return letters


def bind_letters(units, letters):
  """Tie letters to the units of their senders; returns the rest / 手紙を差出人の作業単位に結び付ける

  The sender is the name the commander wrote into the brief (/wt W-128): the
  worker's herdr name, or, for a worker without a name, the branch with "/"
  turned into "-". The names of a unit come from bind_workers. The units are
  matched in two passes: first the units whose worker names hold the sender;
  only when there is none, the units whose branch with "/" turned into "-" is
  the sender. One unit in a pass gets the letter. Two or more units in a pass
  get nothing (feat/a-b and feat/a/b both give feat-a-b), so the order of the
  units never decides. A letter that no unit claims is returned, to be named at
  the top of step 4.
  差出人は、司令塔が作業指示に埋めた名前である(/wt の W-128)。worker の herdr の
  名前か、名前の無い worker ではブランチ名の「/」を「-」に置き換えたもの。作業単位の
  名前は bind_workers が集める。作業単位は 2 段で照らす。先に、worker の名前に差出人を
  含む作業単位を集める。それが 1 つも無いときだけ、ブランチ名の「/」を「-」に置き換えた
  名前が差出人と同じ作業単位を集める。その段の候補が 1 つなら、その作業単位に結び付ける。
  2 つ以上なら結び付けない(feat/a-b と feat/a/b はどちらも feat-a-b になる)。作業単位の
  並びの順では決めない。どの作業単位にも結び付かない手紙は返し、手順 4 の先頭に名指しで
  出す。
  """
  rest = []
  for letter in letters:
    found = [u for u in units if letter.sender in u.names]
    if not found:
      found = [u for u in units if letter.sender == u.branch.replace("/", "-")]
    if len(found) == 1:
      found[0].letters.append(letter)
    else:
      rest.append(letter)
  return rest


def letter_line(letter, stray=False):
  """One letter as a line; the ack command is never clipped / 手紙 1 通を 1 行に。ack は切らない"""
  when = hm(letter.ts) if letter.ts is not None else "時刻不明"
  where = f"差出人 {letter.sender} の作業単位を引けない" if stray else f"郵便受け、差出人 {letter.sender}"
  hint = f" | 扱い終えたら: {letter.ack}" if letter.ack else ""
  return f"{letter.kind}{when} {where}: {clip(letter.subject)}{hint}"


def judge(unit, since, now):
  """Set rank and turn (2.3 and 2.4) / 並び順とだれの番かを決める(2.3 と 2.4)

  0 a waiting ask, 1 a failing verification, 2 an open PR that is the commander's
  turn, 3 moved during the absence, 4 waiting outside, 5 waiting for /wtclean,
  6 left alone, 7 PR state unknown. A merged or closed PR settles 0 and 1. A
  waiting ask is the last push in the history or a consult in the mailbox.
  0 返事待ちの【相談】、1 落ちた検証、2 司令塔の番の open の PR、3 留守のあいだに
  動いた、4 外待ち、5 片付け待ち、6 放置、7 PR の状態が未確認。マージ済みか閉じた
  PR は 0 と 1 を決着済みとする。返事待ちの【相談】は、履歴の最後の push か、郵便受けに
  残っている【相談】である。
  """
  pr = unit.pr
  is_pr = isinstance(pr, dict)
  done = is_pr and pr.get("state") in ("MERGED", "CLOSED")
  last_test = unit.tests[-1] if unit.tests else None
  failed = last_test is not None and last_test[1] not in (0, -1)
  if unit.rows:
    unit.last = unit.rows[-1][0]
  else:
    unit.last = unit.commit_ns
  if is_pr and since is not None:
    for key, label in (("mergedAt", "マージ"), ("closedAt", "クローズ"), ("createdAt", "作成")):
      when = iso_ns(pr.get(key))
      if when and when > since:
        unit.pr_event = label
        break
  if (unit.open_ask or any(l.kind == "【相談】" for l in unit.letters)) and not done:
    unit.rank, unit.turn = 0, "司令塔の番: 返事を待っている【相談】"
  elif failed and not done:
    unit.rank, unit.turn = 1, "司令塔の番: 最後の検証が落ちている"
  elif is_pr and pr.get("state") == "OPEN" and pr_turn(pr)[1]:
    unit.rank, unit.turn = 2, pr_turn(pr)[0]
  elif unit.moved:
    unit.rank, unit.turn = 3, "留守のあいだに動いた"
  elif pr is GH_FAILED:
    unit.rank, unit.turn = 7, "PR の状態が未確認(gh が失敗した)"
  elif is_pr and pr.get("state") == "OPEN":
    unit.rank, unit.turn = 4, pr_turn(pr)[0]
  elif is_pr and pr.get("state") == "MERGED":
    unit.rank, unit.turn = 5, "片付けを待っている(/wtclean)"
  else:
    unit.rank, unit.turn = 6, "放置"


def age_days(unit, now):
  return None if unit.last is None else days(now - unit.last)


def outside_named(unit, now):
  """A unit outside this session that is named anyway (the safety valves)

  管轄の外でも名指しに戻す作業単位(安全弁)。この司令塔あての返事待ちの【相談】が
  ある(rank 0)か、STALE_DAYS 以上動いていない(止まった時期が分からないものも)。
  持ち主の居なくなった作業単位が、畳まれたまま残らないようにする。
  """
  if unit.rank == 0:
    return True
  age = age_days(unit, now)
  return age is None or age >= STALE_DAYS


def folded_outside(unit, now):
  """A unit that is folded into the 別のセッションの管轄 line / 管轄の外の 1 行に畳む作業単位"""
  return unit.outside and not outside_named(unit, now)


def is_named(unit, now):
  """Named units: the commander's turn, moved, letters left in the mailbox, or left alone for STALE_DAYS or more

  A letter waits for an ack, so its unit is named even when the PR is settled.
  手紙は ack を待っているので、PR が決着していても、手紙の在る作業単位は名指しにする。
  """
  if unit.outside:
    return outside_named(unit, now)
  if unit.rank <= 3 or unit.letters:
    return True
  if unit.rank == 6:
    age = age_days(unit, now)
    return age is None or age >= STALE_DAYS
  return False


def block(unit, since, now, after):
  """The lines of one unit (2.2) / 作業単位 1 つのかたまり(2.2)"""
  who = ""
  if unit.live:
    who = "(worker " + "・".join(f"{n}: {s}" for n, s in unit.live) + ")"
  elif unit.listed:
    who = "(worker " + "・".join(unit.listed) + ": herdr に居ない)"
  mark = f"({OUTSIDE_TAG})" if unit.outside else ""
  lines = [f"■ {unit.branch}{who} — {unit.turn}{mark}"]
  if unit.outside:
    lines.append(todo_line("利用者に知らせ、管轄の持ち主が今も居るかを確かめてもらう"))
  # Only a unit whose turn is the waiting ask (rank 0) is told to answer. A merged
  # or closed PR settles the ask (judge), so its lines stay without that action.
  # 回答を送る指示は、返事待ちの【相談】の番の作業単位(rank 0)にだけ付ける。マージ済みか
  # 閉じた PR は【相談】を決着済みにする(judge)ので、その行には回答の指示を付けない。
  waiting = unit.rank == 0
  if unit.open_ask:
    lines.append(f"【相談】{hm(unit.open_ask[0])}  {clip(unit.open_ask[2])}")
    if waiting:
      lines.append(todo_line(TODO_ASK))
  for letter in unit.letters:
    lines.append(letter_line(letter))
    todo = LETTER_TODO.get(letter.kind)
    if todo and (waiting or letter.kind != "【相談】"):
      lines.append(todo_line(todo))
  for ts, _kind, text in unit.silent_asks[-2:]:
    lines.append(f"【相談】{hm(ts)} 返事が履歴に無いまま worker は先へ進んだ: {clip(text)}")
  if unit.silent_asks:
    # One line for the (up to 2) lines above / 上の行(2 つまで)に、1 回だけ出す
    lines.append(todo_line("worker の報告(pane の直近の出力か PR の本文)で worker が採った案を確かめ、利用者に知らせる"))
  if since is not None:
    reports = [p for p in unit.pushes if p[1] == "【報告】" and p[0] > since]
    if reports:
      more = f"(ほか {len(reports) - 1} 件)" if len(reports) > 1 else ""
      lines.append(f"【報告】{after} {hm(reports[-1][0])}  {clip(reports[-1][2])}{more}")
      lines.append(todo_line(TODO_REPORT))
    opaque = [p for p in unit.pushes if p[1] == "opaque" and p[0] > since]
    if opaque:
      lines.append(f"push {hm(opaque[-1][0])}: 本文は変数経由で、履歴から読めない"
                   + (f"(ほか {len(opaque) - 1} 件)" if len(opaque) > 1 else ""))
      lines.append(todo_line("本文は、worker の pane で読む"))
  pr = unit.pr
  if pr is GH_FAILED:
    lines.append("PR: 未確認(gh が失敗した)")
  elif isinstance(pr, dict):
    state = pr.get("state")
    detail = f" / {pr.get('mergeStateStatus')}" if state == "OPEN" else ""
    if pr.get("reviewDecision") == "CHANGES_REQUESTED":
      detail += " / CHANGES_REQUESTED"
    event = f"({after}に{unit.pr_event})" if unit.pr_event else ""
    lines.append(f"PR #{pr.get('number')}: {state}{detail}{event}")
  if unit.tests:
    ts, code, label = unit.tests[-1]
    verdict = {0: "通った", -1: "記録が終わっていない(実行中か、途中で止まった)"}.get(code, f"落ちた(exit {code})")
    lines.append(f"最後の検証 `{label}`: {verdict}({hm(ts)})")
  if unit.rows:
    count = f"、{after}に {unit.after} コマンド" if unit.after else ""
    lines.append(f"最後に動いた: {hm(unit.last)}({days(now - unit.last):.1f} 日前{count})")
  elif unit.commit_ns is not None:
    lines.append(f"最後に動いた: atuin に記録なし。最後のコミットは {hm(unit.commit_ns)}"
                 f"({max(days(now - unit.commit_ns), 0):.1f} 日前)")
  else:
    lines.append("最後に動いた: atuin に記録なし。最後のコミットも分からない")
  if unit.prunable:
    lines.append("worktree のディレクトリが無い(git worktree prune の対象)")
  return ["    " + x if i else x for i, x in enumerate(lines)]


def fold_line(turn, units, now, after):
  ages = [age_days(u, now) for u in units]
  known = [a for a in ages if a is not None]
  if len(known) == len(units):
    when = f"最古は {max(known):.0f} 日前"
  else:
    # Never print "0 days" for a unit whose stop time is unknown (rule 5).
    # 止まった時期が分からない単位を「0 日」と出さない(守ること 5)。
    when = f"うち {len(units) - len(known)} 単位は止まった時期が分からない"
  merged = sum(1 for u in units if u.pr_event == "マージ")
  if merged:
    when += f"、うち {merged} 単位は{after}にマージ"
  return f"・{turn}: {len(units)} 単位({when})"


def render_units(units, since, now, full, after):
  units = sorted(units, key=lambda u: (u.rank, -(u.last or 0)))
  shown, folded = [], {}
  for unit in units:
    if full or (is_named(unit, now) and (unit.rank == 0 or sum(1 for s in shown if s.rank) < MAX_UNITS)):
      shown.append(unit)
    else:
      if folded_outside(unit, now):
        key = OUTSIDE_FOLD
      elif not is_named(unit, now):
        key = unit.turn
      else:
        key = f"{unit.turn}(上限 {MAX_UNITS} を超えた分)"
      folded.setdefault(key, []).append(unit)
  lines = []
  for unit in shown:
    lines += block(unit, since, now, after)
  for turn, group in folded.items():
    lines.append(fold_line(turn, group, now, after))
    if turn == OUTSIDE_FOLD:
      lines.append(todo_line("畳まれた作業単位には、手を打たない"))
  if folded:
    lines.append("  畳んだ分は --full で全部出る")
  return lines


def wait_lines(units):
  """How to wait for the workers the commander will act on; nothing when there is none (#958)

  Background waits are not carried over to a new session, and the Stop hook
  worker_wait_gate.sh looks only after workers that this session instructed. So
  the workers that go on by themselves are named here, or nobody would wait for
  them: those that work, and those that rest and may wait for CI. /wtload cannot
  tell a wait for CI from a finished worker; a needless wait ends with no_mail
  after 25 minutes. A CLEAN PR does not tell either: the worker may not have
  read the result of CI yet. A worker that rests is waited for only after an
  instruction when it waits for an answer, or when a letter of its own is left
  (the wait would end at once). A settled PR needs no wait. Letters are matched
  by sender, since a unit may still hold those of a predecessor. An ask in the
  history names no worker, so it holds for all workers of the unit.
  The commander runs these lines as they are, and a branch name may hold
  characters that the shell acts on, so a target that worker_wait.sh would
  refuse is not put into a command.
  裏の待ち受けは新しいセッションに引き継がれず、Stop hook の worker_wait_gate.sh は、この
  セッションが指示を送った worker だけを見る。そのため、自分で動き出す worker はここで
  名指しにする。しないと、だれも待たない。働いている worker と、休んでいて CI の待ちかも
  しれない worker である。/wtload は CI の待ちと完了を見分けられないが、要らない待ち受けは
  25 分後に no_mail で終わるだけである。PR が CLEAN でも見分けられない。worker が CI の結果を
  まだ読んでいないことがある。休んでいる worker のうち、返事を待っているものと、自分の手紙が
  残っているもの(待ち受けがすぐに終わる)は、指示を送った後に待つ。PR が決着した作業単位の
  worker は待たない。手紙は差出人で照らす。作業単位には、前任の手紙が残りうるためである。
  履歴の【相談】は worker の名前を持たないので、その作業単位の全部の worker に当てる。
  司令塔はこの行をそのまま実行する。ブランチ名にはシェルが解釈する文字が入りうるので、
  worker_wait.sh が断る宛先は、コマンドに入れない。
  """
  at_once, after_answer, refused = [], [], []
  for unit in units:
    if unit.outside:
      continue
    is_pr = isinstance(unit.pr, dict)
    settled = is_pr and unit.pr.get("state") in ("MERGED", "CLOSED")
    for name, status in unit.live:
      # A worker without a name signs its letters with the branch (/wt W-128)
      # 名前の無い worker の手紙の差出人は、ブランチから作った名前である(/wt の W-128)
      sender = name if name in unit.names else unit.branch.replace("/", "-")
      target = name if sender == name else f"{name} {sender}"
      if settled and status != "working":
        continue
      if not (WAIT_AGENT.fullmatch(name) and WAIT_SENDER.fullmatch(sender)):
        refused.append(f"{name}(ブランチ {unit.branch})")
      elif status == "working":
        at_once.append(target)
      elif unit.open_ask or any(l.sender == sender for l in unit.letters):
        after_answer.append(target)
      else:
        at_once.append(target)
  lines = []
  if at_once:
    lines.append("待ち受け: 次をすぐに Bash の run_in_background: true で流す"
                 "(working の worker と、休んでいて CI の待ちかもしれない worker。"
                 "前のセッションの待ち受けは引き継がれない): "
                 + "、".join(f"`{WAIT_COMMAND} {target}`" for target in at_once))
  if after_answer:
    lines.append(f"待ち受け: worker に回答か指示を送ったら、ターンを終える前に `{WAIT_COMMAND} <worker>` を "
                 f"Bash の run_in_background: true で流す(<worker>: {'、'.join(after_answer)})")
  if refused:
    lines.append("待ち受け: 次の worker は、名前かブランチ名に使えない文字が在るので、コマンドを出していない。"
                 f"作業指示に埋めた差出人を確かめて流す: {'、'.join(refused)}")
  return lines


# ---------------------------------------------------------------------------
# Steps / 手順
# ---------------------------------------------------------------------------
class Context:
  def __init__(self, cwd, opts):
    self.cwd = cwd
    self.opts = opts
    self.now = int(float(os.environ.get("WTLOAD_NOW") or time.time()) * NS)
    self.top = None        # git toplevel / git のルート
    self.main_root = None  # the main checkout / main のチェックアウト
    self.base = None       # commander-<repo>
    self.name = None
    self.agents = None
    self.other_commanders = []
    self.atuin_cmd = os.environ.get("WTLOAD_ATUIN") or "atuin"
    self.atuin = shutil.which(self.atuin_cmd) is not None
    self.state = State()
    self.history = None
    self.history_reason = None


def script(env_name, *parts):
  return os.environ.get(env_name) or os.path.join(HERE, *parts)


def locate(ctx, rep):
  code, out, _ = run(["git", "-C", ctx.cwd, "rev-parse", "--show-toplevel"], timeout=15)
  if code != 0:
    return
  ctx.top = out.strip()
  code, out, _ = run(["git", "-C", ctx.cwd, "rev-parse", "--path-format=absolute",
                      "--git-common-dir"], timeout=15)
  ctx.main_root = os.path.dirname(out.strip().rstrip("/")) if code == 0 and out.strip() else ctx.top
  if norm_path(ctx.top) != norm_path(ctx.main_root):
    rep.note("linked worktree の中で呼ばれた。/wtload は司令塔のチェックアウト(main)で呼ぶ")


def step_rename(ctx, rep):
  """1. Name the commander / 司令塔の名前を付け直す"""
  rename = script("WTLOAD_RENAME", os.pardir, "wt", "commander_rename.sh")
  if ctx.top:
    code, out, _ = run(["bash", rename, "--base"], cwd=ctx.top, timeout=15)
    ctx.base = out.strip() if code == 0 else None
  if not ctx.top:
    rep.line("名前: 付け直していない。git リポジトリの外で呼ばれた")
  elif ctx.opts["no_rename"]:
    rep.line(f"名前: 付け直していない(--no-rename)。規則の名前は {ctx.base or '分からない'}")
  else:
    code, out, err = run(["bash", rename], cwd=ctx.top, timeout=RENAME_TIMEOUT)
    reason = ja_part(first_line(err).removeprefix("commander_rename.sh: "))
    if code == 0 and out.strip():
      ctx.name = out.strip()
      rep.line(f"名前: {ctx.name}")
    elif code == 2:
      rep.line(f"名前: 付け直していない。{reason}")
    else:
      rep.line(f"名前: 付けられなかった。{reason or f'exit {code}'}")
      rep.note("名前が無いと、herdr-ctx が司令塔として context の助言を出さず、別の司令塔や"
               "決定者からも見分けられない(worker の【相談】【報告】は郵便受けに届く)。利用者に、"
               "名前を持っている古い pane を閉じるか、使う名前を決めてもらう")
  if not os.environ.get("HERDR_PANE_ID"):
    return
  code, out, err = run(["herdr", "agent", "list"], timeout=10)
  try:
    ctx.agents = json.loads(out).get("result", {}).get("agents", []) if code == 0 else None
  except json.JSONDecodeError:
    ctx.agents = None
  if ctx.agents is None:
    rep.note(f"herdr の agent の一覧を取れなかった({first_line(err or out) or f'exit {code}'})。"
             "別の司令塔と worker の状態を確かめていない")
    return
  own = os.environ.get("HERDR_PANE_ID")
  others = [a for a in ctx.agents
            if ctx.base and (a.get("name") == ctx.base or (a.get("name") or "").startswith(ctx.base + "-"))
            and a.get("pane_id") != own
            and any(is_under(a.get(k) or "", ctx.main_root) for k in ("cwd", "foreground_cwd"))]
  ctx.other_commanders = others
  if others:
    names = "・".join(f"{a.get('name')}(pane {a.get('pane_id')})" for a in others)
    rep.note(f"別の司令塔 {names} が動いている。状態ファイルはその司令塔が上書きしうる",
             "利用者に知らせ、どちらの司令塔が状態ファイルを持つかを決めてもらう")


def window_tokens(value):
  """An --autocompact value as tokens; None for auto or an unknown form / トークン数に読む

  Claude Code accepts 1M, 400k, 1000000 and 200 (shorthand for 200k). A number too
  large for a float (inf) is None too, not an OverflowError (review of #870).
  Claude Code は 1M・400k・1000000・200(200k の省略形)を受け付ける。float に収まらない
  桁の数(無限大)も、OverflowError にせず None にする(#870 のレビュー)。
  """
  m = re.fullmatch(r"(\d+(?:\.\d+)?)([km]?)", value.strip().lower().replace("_", ""))
  if not m:
    return None
  number, unit = float(m.group(1)), m.group(2)
  if not math.isfinite(number):
    return None
  if unit == "m":
    number *= 1_000_000
  elif unit == "k" or number < 1000:
    number *= 1000
  return int(number)


def launch_window(argv):
  """The last --autocompact value; the last one wins in Claude Code / 最後の値が効く"""
  value = None
  for i, arg in enumerate(argv):
    if arg == "--autocompact" and i + 1 < len(argv):
      value = argv[i + 1]
    elif arg.startswith("--autocompact="):
      value = arg.split("=", 1)[1]
  return value


def user_settings_path():
  """The deployed user settings / 配備されたユーザー設定の置き場"""
  override = os.environ.get("WTLOAD_CLAUDE_SETTINGS")
  if override:
    return override
  base = os.environ.get("CLAUDE_CONFIG_DIR") or os.path.expanduser("~/.claude")
  return os.path.join(base, "settings.json")


def setting_tokens(value):
  """An autoCompactWindow value of the settings as tokens; None if unreadable / 設定の値を読む

  json.load reads 1e400 as inf and NaN as nan; both are None, not an exception (review of #870).
  json.load は 1e400 を無限大、NaN を非数として読む。どちらも例外にせず None にする(#870 のレビュー)。
  """
  if isinstance(value, bool):
    return None
  if isinstance(value, float) and not math.isfinite(value):
    return None
  if isinstance(value, (int, float)):
    return int(value)
  if isinstance(value, str):
    return window_tokens(value)
  return None


def settings_window(path):
  """(note, smaller) from the user settings; note is None when the window is 1M
  ユーザー設定から窓を読む。1M なら note は None。smaller は「1M でない」と言い切れるとき True

  Per-model values (modelSettings.<model>.autoCompactWindow) win over the top level,
  and the script does not know the running model (no --model, or /model later), so any
  per-model value below 1M makes the window unknown (it errs on warning too often).
  モデル別の値は最上位に勝ち、スクリプトは動いているモデルを知らない。このため、どれかの
  モデルに 1M より小さい値が在れば「確かめられない」に倒す(出しすぎる側に倒す)。
  """
  try:
    with open(path, encoding="utf-8") as f:
      settings = json.load(f)
  except OSError as exc:
    return f"ユーザー設定 {path} を読めない: {type(exc).__name__}", False
  except ValueError:
    return f"ユーザー設定 {path} が JSON として読めない", False
  if not isinstance(settings, dict):
    return f"ユーザー設定 {path} が JSON のオブジェクトでない", False
  per_model = settings.get("modelSettings")
  per_model = per_model if isinstance(per_model, dict) else {}
  small = [f"{model} の {conf.get('autoCompactWindow')}" for model, conf in per_model.items()
           if isinstance(conf, dict) and "autoCompactWindow" in conf
           and (setting_tokens(conf["autoCompactWindow"]) or 0) < COMMANDER_WINDOW]
  if small:
    return (f"ユーザー設定の modelSettings に 1M より小さい autoCompactWindow が在る({'・'.join(small)})。"
            "モデル別の値は最上位より優先され、スクリプトは動いているモデルを知らない"), False
  if "autoCompactWindow" not in settings:
    return f"起動に --autocompact が無く、ユーザー設定 {path} に autoCompactWindow が無い", False
  top = settings["autoCompactWindow"]
  tokens = setting_tokens(top)
  if tokens is None:
    return f"ユーザー設定の autoCompactWindow {top!r} が読めない形である", False
  if tokens < COMMANDER_WINDOW:
    # A per-model value of 1M or more may still apply / 1M 以上のモデル別の値が効くこともある
    smaller = not any(isinstance(c, dict) and "autoCompactWindow" in c for c in per_model.values())
    return f"ユーザー設定の autoCompactWindow {top} が 1M より小さい", smaller
  return None, False


def check_window(ctx, rep):
  """1b. The commander's auto-compact window; one line only when it is not 1M or unknown (#865, #869)
  司令塔の自動の要約の窓を確かめる。1M でないときと、確かめられないときだけ 1 行出す

  Precedence in Claude Code: the variable, the flag, then the settings. Without the flag
  the script reads the deployed user settings only; the project settings, the managed
  settings and the value of --settings are not read, and a --settings launch is unknown.
  Outside Claude Code (no CLAUDE_PID) nothing is checked, the variable included.
  Claude Code の優先順は、環境変数・フラグ・設定の順である。フラグが無ければ、スクリプトは
  配備されたユーザー設定だけを読む。プロジェクトの設定・管理者の設定・--settings の値は読まず、
  --settings で起動したセッションは「確かめられない」にする。Claude Code の外(CLAUDE_PID が
  無い)では、環境変数も含めて何も確かめない。
  """
  if ctx.opts["no_rename"]:
    return
  path = os.environ.get("WTLOAD_CLAUDE_CMDLINE")
  if not path:
    pid = os.environ.get("CLAUDE_PID")
    if not pid:
      return  # not run by Claude Code / Claude Code の外で呼ばれた
    path = f"/proc/{pid}/cmdline"
  env_value = os.environ.get(WINDOW_ENV)
  if env_value:
    # The variable wins over the flag and the settings / 環境変数はフラグと設定より優先される
    tokens = window_tokens(env_value)
    if tokens is None or tokens < COMMANDER_WINDOW:
      # The value comes from outside: folded into one line, so that it cannot
      # start a line of its own. The check above uses the value as it is.
      # 値は外から来るので、1 行に畳む(値が自分の行を始められないようにする)。
      # 上の判定は、畳む前の値を使う。
      shown = " ".join(env_value.split())
      rep.note(f"環境変数 {WINDOW_ENV}={shown} が起動のフラグと設定より優先され、自動の要約の窓が 1M でない",
               "利用者に、この変数をシェルから外して素の claude で起動し直してもらう")
    return
  try:
    with open(path, "rb") as f:
      argv = [a.decode(errors="replace") for a in f.read().split(b"\0") if a]
  except OSError as exc:
    rep.note(f"自動の要約の窓を確かめられなかった(Claude Code の起動の引数を読めない: {type(exc).__name__})",
             TODO_WINDOW)
    return
  value = launch_window(argv)
  if value:
    # The flag wins over the settings, "auto" included / フラグは auto も含めて設定に勝つ
    tokens = window_tokens(value)
    if tokens is None:
      rep.note(f"司令塔の自動の要約の窓が 1M かを確かめられない(起動の --autocompact が {value} で、"
               "設定の autoCompactWindow より優先される。auto はアカウントの既定の窓になり、"
               "2.1.334 では 400k だった)", TODO_WINDOW)
    elif tokens < COMMANDER_WINDOW:
      rep.note(f"司令塔の自動の要約の窓が 1M でない(起動の --autocompact {value} が 1M より小さい)",
               "利用者に知らせ、今のセッションで続けるか、状態を書き出して --autocompact を付けない"
               "素の claude で起動し直すかを決めてもらう(wt/SKILL.md の手順 3「司令塔の起動」)")
    return
  if any(a == "--settings" or a.startswith("--settings=") for a in argv):
    rep.note("司令塔の自動の要約の窓が 1M かを確かめられない(起動に --settings が在り、"
             "スクリプトはその値を読まない。--settings の値はユーザー設定より優先される)", TODO_WINDOW)
    return
  why, smaller = settings_window(user_settings_path())
  if why is None:
    return
  if smaller:
    rep.note(f"司令塔の自動の要約の窓が 1M でない({why})",
             "利用者に知らせ、今のセッションで続けるか、状態を書き出して素の claude で起動し直すかを決めてもらう。"
             "起動し直す前に、ユーザー設定(.config/claude/settings.json)の最上位の autoCompactWindow を"
             " 1000000 に戻して配備してもらう。戻して配備するまで、起動し直しても窓は戻らない")
    return
  rep.note(f"司令塔の自動の要約の窓が 1M かを確かめられない({why}。何も指定が無ければ、2.1.334 の既定の auto は"
           " 400k になる)",
           ".config/claude/settings.json の最上位に autoCompactWindow 1000000 が在り、"
           "配備(mise run nix:switch)が済んでいるかを確かめ、利用者に知らせる。"
           "利用者が窓を別の手段で 1M にしていると分かっていれば、そのまま続ける。"
           "分からなければ、今のセッションで続けるか、原因を直してから状態を書き出して"
           "素の claude で起動し直すかを決めてもらう")


def step_sync(ctx, rep):
  """2. Run atuin sync once / atuin sync を 1 回実行する"""
  if not ctx.atuin:
    return
  code, out, err = run([ctx.atuin_cmd, "sync"], timeout=SYNC_TIMEOUT)
  if code == 124:
    rep.note(f"atuin sync が {SYNC_TIMEOUT:g} 秒で終わらなかった。別の機械の履歴は古いかもしれない")
  elif code != 0:
    rep.note(f"atuin sync が失敗した({first_line(err or out) or f'exit {code}'})。"
             "別の機械の履歴は古いかもしれない")


def step_state(ctx, rep):
  """3. Read the state file / 状態ファイルを読む"""
  if not ctx.top:
    rep.line("状態ファイル: 読んでいない(git リポジトリの外)")
    return
  gate = script("WTLOAD_GATE", os.pardir, "wtclose", "close_gate.sh")
  code, out, err = run(["bash", gate, "--where", "--cwd", ctx.top], cwd=ctx.top, timeout=30)
  places = dict(line.split("=", 1) for line in out.splitlines() if "=" in line)
  if code != 0 or "memory_dir" not in places:
    reason = first_line(err).removeprefix("wtclose の検問を省いた: ") or f"exit {code}"
    rep.line(f"状態ファイル: 読めない({reason})。留守のあいだの始まりが分からない")
    return
  plain = f"state_commander-{places.get('project', '')}.md"
  name, text, suffixed = choose_state_file(places["memory_dir"], places.get("project", ""))
  if text is None:
    rep.line(f"状態ファイル: 無い({plain})。留守のあいだの始まりが分からない")
    return
  ctx.state.name, ctx.state.text = name, text
  if suffixed:
    rep.note(f"サフィックス付きの状態ファイル {name} を読んだ({plain} より as_of が新しいか、{plain} が無い)",
             f"次に締めるときは {plain} に書く")
  ctx.state.workers = state_workers(ctx.state.text)
  as_of = frontmatter_get(ctx.state.text, "as_of") or ""
  try:
    ctx.state.as_of_ns = int(time.mktime(time.strptime(as_of, "%Y-%m-%d %H:%M"))) * NS
    ctx.state.as_of = as_of
  except ValueError:
    rep.line(f"状態ファイル: as_of が読めない({as_of or '値が無い'})。留守のあいだの始まりが分からない")
    return
  rep.line(f"状態ファイル: as_of {as_of}")
  age = days(ctx.now - ctx.state.as_of_ns)
  if age > STALE_DAYS:
    rep.note(f"状態ファイルが古い(as_of が {age:.0f} 日前)。次の入口を信用せず、現物で進める")


def this_host():
  return (os.environ.get("WTLOAD_HOST") or os.environ.get("ATUIN_HOST_NAME")
          or socket.gethostname()).split(":")[0].lower()


def step_units(ctx, rep):
  """4. Build the state of each unit (2.2-2.6) / 作業単位ごとの現況を作る"""
  if not ctx.main_root:
    rep.line("作業単位: 出していない(git リポジトリの外)")
    return
  ctx.history, ctx.history_reason = History.open(ctx.atuin_cmd if ctx.atuin else None)
  if ctx.history is None:
    if not ctx.atuin:
      ctx.history_reason = "atuin が無い"
    rep.note(f"{ctx.history_reason}。留守のあいだの出来事を出さず、現物の突き合わせだけを出す")
  since, after, anchor = absence_start(ctx, rep)
  units = linked_worktrees(ctx.main_root)
  bind_workers(units, ctx.agents, ctx.state)
  read_units(units, ctx.history, ctx.main_root, since)
  stray = bind_letters(units, read_letters(ctx, rep))
  prs, gh_reason, gh_failed = fetch_prs(ctx.main_root, [u.branch for u in units]) if units else ({}, None, [])
  if gh_reason:
    rep.note(f"gh が失敗したので、PR の状態を確かめられなかった({gh_reason})")
  if gh_failed:
    names = "・".join(b for b, _ in gh_failed)
    rep.note(f"gh のブランチごとの問い合わせが失敗したので、{names} の PR の状態を確かめられなかった"
             f"({gh_failed[0][1]})")
  # 別のセッションの管轄 from "残っているもの"; an old state file's judgement
  # is not used to fold units, like its "next entry" is not trusted.
  # 「残っているもの」の別のセッションの管轄。古い状態ファイルの判断では畳まない
  # (次の入口を信用しないのと同じ扱い)。
  marked_prs, marked_trees = set(), set()
  fresh = ctx.state.as_of_ns is not None and days(ctx.now - ctx.state.as_of_ns) <= STALE_DAYS
  if ctx.state.text is not None and fresh:
    marked_prs, marked_trees = outside_marks(ctx.state.text, own_repo(ctx.top))
  for unit in units:
    unit.pr = GH_FAILED if prs is None else prs.get(unit.branch)
    if not unit.rows:
      unit.commit_ns = commit_ns(unit, ctx.main_root)
    judge(unit, since, ctx.now)
    unit.outside = (norm_path(unit.path) in marked_trees
                    or (isinstance(unit.pr, dict) and unit.pr.get("number") in marked_prs))
  # Quiet only when no unit would be named, no PR changed and --full is not
  # given. "Named" is the one rule of is_named: the commander's turn (rank 0-2:
  # a PR that became DIRTY or got a change request shows in neither the history
  # nor the PR dates), moved during the absence, or left alone for STALE_DAYS
  # or more (for a unit outside this session too, its safety valves). The quiet
  # line never hides a unit that the report would name.
  # 静かな再開は、名指しになる作業単位が 1 つも無く、PR も変わらず、--full も付いて
  # いないときだけ。名指しの規則は is_named の 1 つである: 司令塔の番(rank 0〜2。
  # main が進んで DIRTY になった PR や直しを求められた PR は、履歴にも PR の日時にも
  # 出ない)、留守のあいだに動いた、STALE_DAYS 以上の放置(管轄の外の作業単位は、
  # その安全弁)。「出来事なし」の 1 行が、名指しで出るはずの作業単位を隠すことはない。
  # Units folded as 別のセッションの管轄 do not break the quiet. A letter that no
  # unit claims always does: the quiet line never hides a letter.
  # 管轄の外として畳む作業単位は、静かな再開の判定に数えない。どの作業単位にも
  # 結び付かない手紙は、必ず静かな再開を破る。「出来事なし」の 1 行は手紙を隠さない。
  counted = [u for u in units if not folded_outside(u, ctx.now)]
  quiet = (ctx.history is not None and since is not None and prs is not None
           and not ctx.opts["full"] and not stray
           and not any(is_named(u, ctx.now) or u.pr_event or u.pr is GH_FAILED for u in counted))
  if quiet:
    rep.line(f"留守のあいだの出来事なし({anchor} より後)")
    for line in wait_lines(units):
      rep.line(line)
    return
  if not units and not stray:
    rep.line("作業単位なし")
    return
  if since is None:
    rep.line("## 作業単位(司令塔が手を打つ順。留守のあいだの始まりが分からないので、動いたかどうかは出さない)")
  else:
    rep.line(f"## 作業単位(司令塔が手を打つ順。留守のあいだ = {anchor} より後)")
  for letter in stray:
    rep.line(letter_line(letter, stray=True))
    rep.line(todo_line("`herdr agent list` で差出人の worker を探す。自分が起こした worker の手紙だと"
                       "確かめられるまで、手紙を消さない(/wt の W-129)"))
  if not units:
    rep.line("作業単位なし")
    return
  for line in render_units(units, since, ctx.now, ctx.opts["full"], after or AFTER_AS_OF):
    rep.line(line)
  for line in wait_lines(units):
    rep.line(line)


def ssh_target(url):
  """(destination, port) when origin is reached by ssh, else None / origin が ssh のとき"""
  if re.match(r"^[A-Za-z][A-Za-z0-9+.-]*://", url):
    parts = urllib.parse.urlsplit(url)
    if parts.scheme not in ("ssh", "git+ssh", "ssh+git") or not parts.hostname:
      return None
    dest = f"{parts.username}@{parts.hostname}" if parts.username else parts.hostname
    return dest, parts.port
  m = re.match(r"^(?:([^@/:]+)@)?([^:/]+):(?!/)", url)
  if not m:
    return None
  return (f"{m.group(1)}@{m.group(2)}" if m.group(1) else m.group(2)), None


def step_keys(ctx, rep):
  """5. Check GPG and ssh; print only what needs the user / GPG と ssh を確かめる"""
  gpg = script("WTLOAD_GPG", os.pardir, "wt", "gpg_cache_check.sh")
  code, out, err = run(["bash", gpg], cwd=ctx.top or ctx.cwd, timeout=GPG_TIMEOUT)
  if code == 1:
    rep.note("GPG の署名鍵が冷えている",
             "利用者に、端末で `echo test | gpg --clearsign -o /dev/null` を 1 回打ってもらう")
  elif code != 0:
    rep.note(f"GPG の署名を確かめられなかった({first_line(err) or f'exit {code}'})", TODO_UNCHECKED)
  if not ctx.top:
    return
  code, out, _ = run(["git", "-C", ctx.top, "remote", "get-url", "origin"], timeout=15)
  target = ssh_target(out.strip()) if code == 0 else None
  if target is None:
    return
  dest, port = target
  args = ["ssh", "-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=8"]
  args += ["-p", str(port)] if port else []
  code, out, err = run(args + [dest], timeout=SSH_TIMEOUT)
  text = (out or "") + "\n" + (err or "")
  if code == 0 or "successfully authenticated" in text:
    return
  if code == 124:
    # Not "the key is unusable": a timeout is a check that could not finish.
    # A key waiting for its passphrase timed out here instead of refusing.
    # 「鍵が使えない」とは言い切らない。時間切れは確かめられなかったことである。
    # パスフレーズを待っている鍵は、拒否ではなく時間切れになることがある。
    rep.note(f"ssh の鍵を確かめられなかった({SSH_TIMEOUT:g} 秒で {dest} に届かなかった。"
             "鍵のパスフレーズを待っているのかもしれない)",
             f"利用者に、端末で `ssh -T {dest}` を 1 回打ってもらう")
  elif re.search(r"Permission denied|agent refused operation|sign_and_send_pubkey", text):
    reason = first_line("\n".join(x for x in text.splitlines()
                                  if re.search(r"Permission denied|refused|sign_and_send", x)))
    rep.note(f"ssh の鍵が使えない({reason})",
             f"利用者に、端末で `ssh -T {dest}` を 1 回打ってもらう(パスフレーズを入れる)")
  else:
    rep.note(f"ssh の鍵を確かめられなかった({first_line(err or out) or f'exit {code}'})", TODO_UNCHECKED)


def step_mail(ctx, rep):
  """6. Unread bells; nothing when there is none / 未読の呼び鈴。無ければ何も出さない

  Only bells from commanders on other machines (--kind notice). The consults and
  reports of workers on this machine belong to step 4 (the work units), so that
  one consult is not shown twice (#946).
  別の機械の司令塔からの呼び鈴だけを出す(--kind notice)。同じ機械の worker の
  【相談】【報告】は手順 4(作業単位)が受け持つ。同じ【相談】を 2 回出さないため
  である(#946)。
  """
  mail = script("WTLOAD_MAIL", os.pardir, os.pardir, "scripts", "claude_mail.sh")
  code, out, err = run(["bash", mail, "list", "--kind", "notice"], cwd=ctx.top or ctx.cwd, timeout=MAIL_TIMEOUT)
  for line in (err or "").splitlines():
    if line.strip():
      rep.note(f"呼び鈴を確かめられなかった({ja_part(first_line(line).removeprefix('claude_mail.sh: '))})")
      break
  else:
    if code not in (0, 124) and not out.strip():
      rep.note(f"呼び鈴を確かめられなかった(exit {code})")
    elif code == 124:
      rep.note(f"呼び鈴を確かめられなかった({MAIL_TIMEOUT} 秒で終わらなかった)")
  bells = [line for line in (out or "").splitlines() if line.strip()]
  if bells:
    rep.line("## 連絡(未読の呼び鈴。扱い方は wtload/SKILL.md の手順 3)")
    for line in bells:
      rep.line(f"- {line}")


def next_entry(ctx):
  """The lines of "next entry", without empty and comment-only ones / 「次の入口」の行(空の行とコメントだけの行を除く)"""
  if ctx.state.text is None:
    return []
  return copied_lines(ctx.state.text, SEC_NEXT)


def step_no_quorum(ctx, rep):
  """3. Name the units whose quorum review is off / 合議を外した作業単位を注意に出す

  The commander writes one line per such unit into "next entry" (W-142 in
  wt/references/quorum.md), and that line is the only thing that carries
  "--no-quorum" over to the next session. It is printed as a note before the
  units, so that the commander reads it before it hands a merge gate to the
  secretary. The line also stays in the copy of "next entry" (step 8). It is
  printed however old the state file is: leaving it out would send a diff to
  outside models against the decision maker's word, printing it needlessly
  only skips one review.
  司令塔は、合議を外した作業単位ごとに 1 行を「次の入口」に書く(wt/references/
  quorum.md の W-142)。「--no-quorum」を次のセッションへ運ぶのは、この行だけで
  ある。司令塔が関所を secretary に委ねる前に読めるように、作業単位より先に注意と
  して出す。行は、「次の入口」の写し(手順 8)にもそのまま残る。状態ファイルが古く
  ても出す。出さないと、決定者の指示に反して差分を外のモデルに送ることになり、
  余計に出しても、審査を 1 回省くだけで済むためである。
  """
  for line in next_entry(ctx):
    if NO_QUORUM_MARK in line:
      rep.note(f"「{SEC_NEXT}」に {NO_QUORUM_MARK} の行が在る: {line.strip().removeprefix('- ')}",
               "この作業単位では合議を呼ばず、関所を委ねるときは「合議は呼ばない」と渡す(/wt の W-142)")


def copy_line(rep, line):
  """Print one line of a copy of the state file / 状態ファイルの写しの 1 行を出す

  A copy runs down to the next "## " heading (step 2 of wtload/SKILL.md), so no
  line of a copy may be a heading. The sections are cut at the lines that start
  with "# " or "## ", but one_line() also folds the line breaks that only
  Unicode knows (U+2028 and the like): "##" + U+2028 + "x" is no heading in the
  state file and becomes "## x" on its way out. Such a line gets a backslash in
  front (review of #1030).
  写しは、次の「## 」の見出しの前までである(wtload/SKILL.md の手順 2)。なので、写しの
  行は、見出しになってはいけない。節は「# 」か「## 」で始まる行で切るが、one_line() は
  Unicode だけが知る改行(U+2028 など)も畳む。「##」+ U+2028 +「x」は、状態ファイルの
  中では見出しでなく、出すときに「## x」になる。そういう行には、頭に「\」を付ける
  (#1030 のレビュー)。
  """
  text = one_line(line)
  rep.line("\\" + text if re.match(r"^##? ", text) else text)


def step_goals(ctx, rep):
  """7. Print the goal table / ゴールの表を出す (#1025)

  The items of "ユーザー待ち" and "次の入口" are counted by the goal tag at their
  head, one line per goal, and the commander is told to stop and let the user
  choose a goal. Every line of the table starts with a head this script decides
  (two spaces, then a number, "[" or "印"), so a tag that starts with "→" or
  "待ち受け:" never makes a line of that form; the "→" lines hold no value from
  outside. The lines of "今やっているゴール" come last, as a copy: a section
  whose heading ends with "(状態ファイルの写し)" is a copy down to the next "## "
  heading (step 2 of wtload/SKILL.md).
  Nothing is printed for a state file without a goal to choose from (only
  untagged items and the two fixed tags, and no chosen goal): a table without a
  numbered line would make the commander stop with nothing to choose. So the
  table is there exactly when there is a goal to choose. For a state file that
  is stale or whose as_of cannot be read, one line says why there is no table,
  whether it has a goal to choose or not: its tags are not to be trusted any
  more than its "next entry".
  「ユーザー待ち」と「次の入口」の行を、行の頭のゴールの印で数え、ゴール 1 本につき
  1 行で出す。司令塔には、止まって利用者にゴールを選んでもらうように言う。表の行は
  全部、このスクリプトが決めた頭(空白 2 つと、番号か「[」か「印」)で始まるので、印が
  「→」や「待ち受け:」で始まっていても、その形の行にならない。「→」の行は、外から
  来た字を持たない。「今やっているゴール」の節の行は、写しとして最後に出す。見出しが
  「(状態ファイルの写し)」で終わる節は、次の「## 」の見出しの前までが写しである
  (wtload/SKILL.md の手順 2)。
  選べるゴールが 1 本も無い状態ファイル(印の無い行と、決まった 2 つの印の行しか
  無く、選ばれているゴールも無い物)では、何も出さない。番号の付く行が無い表を出すと、
  司令塔は、選ぶ物が無いのに止まることになる。なので、表が在ることと、選べるゴールが
  在ることは、いつも同じである。状態ファイルが古いときと、as_of が読めないときは、
  選べるゴールが在っても無くても、表を出さない理由を 1 行で出す。その印は、「次の入口」と
  同じく信用しない。
  """
  if ctx.state.text is None:
    return
  # The freshness comes first, also without a goal to choose from: step 4 of
  # wtload/SKILL.md tells the commander not to trust "next entry" when this line
  # is printed, and a state file whose as_of cannot be read has no other line
  # that says so (review of #1030).
  # 鮮度を先に見る。選べるゴールが無くても出す。wtload/SKILL.md の手順 4 は、この行が
  # 出たときに「次の入口」を信用しないと決めていて、as_of が読めない状態ファイルには、
  # それを言う行がほかに無い(#1030 のレビュー)。
  if ctx.state.as_of_ns is None:
    rep.line("ゴールの表: 出さない(as_of が読めない)")
    return
  # The same test as the note of step_state / step_state の注意と同じ判定
  if days(ctx.now - ctx.state.as_of_ns) > STALE_DAYS:
    rep.line("ゴールの表: 出さない(状態ファイルが古い)")
    return
  goals = Goals(ctx.state.text)
  if not goals.order:
    return
  rep.line(f"## ゴールの表(利用者の決定を待つ行: {len(goals.items[SEC_WAITING])} 行)")
  for number, tag in enumerate(goals.order, 1):
    side = goals.side.get(tag)
    rep.line(f"  {number}. [{tag}] {goals.counts(tag)}" + (f"({side})" if side else ""))
  for head, tag, todo in ((f"[{TAG_NONE}]", TAG_NONE, None),
                          (f"[{TAG_UNKNOWN}]", TAG_UNKNOWN, TODO_GOAL_UNKNOWN),
                          ("印の無い行:", None, TODO_GOAL_UNTAGGED)):
    if not any(goals.count(tag)):
      continue
    rep.line(f"  {head} {goals.counts(tag)}")
    if todo:
      rep.line(todo_line(todo))
  if goals.side:
    rep.line(f"選べるゴール: {len(goals.order)} 本(選ばれているゴール: {len(goals.side)} 本)")
  else:
    rep.line(f"選べるゴール: {len(goals.order)} 本(選ばれているゴールは、状態ファイルに無い)")
  rep.line(todo_line(TODO_GOAL_STOP))
  if goals.section:
    rep.line(f"## {SEC_GOALS}(状態ファイルの写し)")
    for line in goals.section:
      copy_line(rep, line)


def step_goal_lines(ctx, rep):
  """4 (--goal). Copy the lines of one goal tag / 1 つの印の行を写す (#1025)

  The commander runs the script again with --goal '<tag>' after the user chose
  a goal from the table. Only the state file is read. The lines are printed as
  copies, also from a stale state file; the note of step_state still says that
  the file is stale. A tag that has no line prints the tags that have one, and
  the exit code stays 0.
  利用者が表からゴールを選んだ後に、司令塔が --goal '<印>' を付けて流し直す。読むのは
  状態ファイルだけである。行は、写しとして出す。状態ファイルが古くても出す。古い
  ことは、step_state の注意が、そのまま言う。行の無い印では、行の在る印の一覧を出し、
  終了コードは 0 のままにする。
  """
  if ctx.state.text is None:
    return
  tag = ctx.opts["goal"]
  goals = Goals(ctx.state.text)
  chosen = goals.chosen_lines(tag)
  found = {title: [lines for item_tag, lines in goals.items[title] if item_tag == tag]
           for title in Goals.SECTIONS}
  if not chosen and not any(found.values()):
    rep.line(f"印 [{tag}] の行は、状態ファイルに無い。在る印は、次のとおりである")
    for known in goals.known():
      rep.line(f"  [{known}]")
    return
  if chosen:
    rep.line(f"## {SEC_GOALS}のうち [{tag}] の行(状態ファイルの写し)")
    for line in chosen:
      copy_line(rep, line)
  for title in Goals.SECTIONS:
    if not found[title]:
      rep.line(f"## {title}のうち [{tag}] の行: 無い")
      continue
    rep.line(f"## {title}のうち [{tag}] の行(状態ファイルの写し)")
    for lines in found[title]:
      for line in lines:
        copy_line(rep, line)


def step_next(ctx, rep):
  """8. Copy "next entry" / 「次の入口」を写す"""
  if ctx.state.text is None:
    return
  body = next_entry(ctx)
  if not body:
    rep.line(f"## {SEC_NEXT}: 状態ファイルに無い")
    return
  rep.line(f"## {SEC_NEXT}(状態ファイルの写し)")
  for line in body:
    copy_line(rep, line)


def parse_args(argv):
  opts = {"full": False, "no_rename": False, "cwd": None, "goal": None}
  args = list(argv)
  while args:
    arg = args.pop(0)
    if arg == "--full":
      opts["full"] = True
    elif arg == "--no-rename":
      opts["no_rename"] = True
    elif arg == "--cwd" and args:
      opts["cwd"] = args.pop(0)
    elif arg == "--goal" and args:
      # The next argument is the tag whatever it starts with ("--full" can be a
      # tag). One pair of "[" and "]" around it is dropped, so that the commander
      # can paste "[...]" from the table as it is.
      # 次の引数は、何で始まっていても印として読む(「--full」も印になりうる)。外側の
      # 1 組の「[」と「]」は除く。司令塔が、表の「[…]」をそのまま貼れるようにする。
      goal = args.pop(0)
      if len(goal) >= 2 and goal.startswith("[") and goal.endswith("]"):
        goal = goal[1:-1]
      if not goal:
        print("wtload.py: --goal needs a tag, and the tag is empty / --goal の印が空である", file=sys.stderr)
        sys.exit(64)
      opts["goal"] = goal
    elif arg in ("-h", "--help"):
      print(__doc__.strip())
      sys.exit(0)
    else:
      print(f"wtload.py: unknown argument: {arg}", file=sys.stderr)
      sys.exit(64)
  return opts


def main(argv):
  opts = parse_args(argv)
  ctx = Context(os.path.abspath(opts["cwd"] or os.getcwd()), opts)
  rep = Report()
  rep.guard("場所の確認", locate, ctx, rep)
  if opts["goal"] is not None:
    # --goal reads the state file only: no rename, sync, units, keys or bells.
    # Choosing a goal would otherwise call "atuin sync" and gh again and print
    # the same notes twice (#1025).
    # --goal は状態ファイルだけを読む。名前の付け直し・同期・作業単位・鍵・呼び鈴は
    # 行わない。行うと、ゴールを選ぶたびに atuin sync と gh を呼び、同じ注意を 2 回
    # 出すことになる(#1025)。
    rep.guard("手順 3(状態ファイル)", step_state, ctx, rep)
    rep.guard("手順 4(ゴールの行)", step_goal_lines, ctx, rep)
    print(rep.text())
    return 1 if rep.broken else 0
  rep.guard("手順 1(名前の付け直し)", step_rename, ctx, rep)
  rep.guard("手順 1(窓の確認)", check_window, ctx, rep)
  rep.guard("手順 2(atuin sync)", step_sync, ctx, rep)
  rep.guard("手順 3(状態ファイル)", step_state, ctx, rep)
  rep.guard("手順 3(合議を外した作業単位)", step_no_quorum, ctx, rep)
  rep.guard("手順 4(作業単位)", step_units, ctx, rep)
  rep.guard("手順 5(GPG と ssh)", step_keys, ctx, rep)
  rep.guard("手順 6(呼び鈴)", step_mail, ctx, rep)
  rep.guard("手順 7(ゴールの表)", step_goals, ctx, rep)
  rep.guard("手順 8(次の入口)", step_next, ctx, rep)
  print(rep.text())
  return 1 if rep.broken else 0


if __name__ == "__main__":
  sys.exit(main(sys.argv[1:]))
