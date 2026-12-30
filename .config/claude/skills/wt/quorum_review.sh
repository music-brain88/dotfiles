#!/usr/bin/env bash
# Quorum review for /wt / /wt の合議の審査
#
# Calls `copilot-quorum review`, in which several models review one input and
# vote, for a pull request or for a work plan, reads the outcome and the votes
# from its JSON and prints them as the last stdout line. The /wt commander
# calls it for a plan (the brief written for a worker) before it starts the
# worker, and the secretary calls it for a PR while it re-checks the merge gate.
# 複数のモデルが 1 つの入力を審査して投票する `copilot-quorum review` を、PR か
# 作業の計画について呼び、JSON から結果と票を読んで、stdout の最後の 1 行に出す。
# /wt の司令塔は、worker を起こす前に計画(worker に渡す指示書)について呼び、
# secretary は、マージの関所を取り直すときに PR について呼ぶ。
#
# The outcome is never a gate. Every outcome ends with exit 0, a rejection
# included: the commander only shows the votes to the decision maker when it
# asks whether to merge. The script decides the following six things by
# itself, so that they do not depend on a written procedure being followed.
# 結果は関門にしない。否認を含めて、どの結果も終了コード 0 で終わる。司令塔は、
# 決定者にマージの可否を聞くときに票の内訳を見せるだけである。次の 6 つは、
# 手順書が守られることに頼らないように、スクリプトが自分で決める。
#
# 1. Allowed repositories / 送ってよいリポジトリ
#    A review sends the diff or the plan to outside models, so the script
#    calls it only for a repository that is listed in the allow list: a file
#    outside every repository, one absolute repository root per line (lines
#    starting with "#" and empty lines are skipped). The root is the one of the
#    current directory; for a linked worktree it is the root of the main
#    checkout. A missing list, a repository that is not listed, a directory
#    outside git, and a set GH_REPO (gh would then read another repository
#    than the one that was checked) all end with result=not_allowed, and the
#    review is not called. The list itself is never printed.
#    The list must also be out of reach of the repository that is reviewed: a
#    list that the repository side can rewrite would let that side decide what
#    is sent out. The script resolves the list to its physical path (every
#    symbolic link followed) and compares it, at directory boundaries, with
#    the physical roots of the main checkout and of every worktree that
#    `git worktree list` names. A list at one of them or below it ends with
#    result=not_allowed before a line of it is read. So does a list whose
#    physical path cannot be found (no realpath, a broken link) and a
#    repository whose worktrees cannot be listed: what cannot be checked is
#    not allowed. A root /a/repo does not hold /a/repo2/list.
#    審査は差分や計画を外のモデルに送るので、許可の一覧に在るリポジトリでだけ
#    呼ぶ。一覧はリポジトリの外のファイルで、1 行に 1 つ、リポジトリのルートの
#    絶対パスを書く("#" で始まる行と空の行は読み飛ばす)。ルートは今居る
#    ディレクトリのもので、linked worktree のときは本体のルートに直す。一覧が
#    無い・一覧に無い・git の外・GH_REPO が設定されている(gh が、確かめたのと
#    別のリポジトリを読む)ときは、どれも result=not_allowed で、審査を呼ばない。
#    一覧の中身は出力しない。
#    一覧は、審査するリポジトリの手の届かない所に在ることも要る。リポジトリの側で
#    書き換えられる一覧では、何を外へ送るかを、その側が決められるためである。
#    スクリプトは、一覧の実体のパス(symlink を全部解いた先)を求め、本体のチェック
#    アウトのルートと、`git worktree list` が出す全部の worktree のルートの実体の
#    パスに、ディレクトリの境界で照らす。どれかのルートか、その下に在る一覧は、
#    中身を 1 行も読む前に result=not_allowed で終わる。一覧の実体のパスを求め
#    られないとき(realpath が無い、リンクが切れている)と、worktree の一覧を取れ
#    ないときも同じである。確かめられないものは、許可しない。ルートが /a/repo の
#    とき、/a/repo2/list は中に在るとは読まない。
#
# 2. One review per head commit / 同じ先頭のコミットを 2 回審査しない
#    For a PR the JSON is saved as
#    <directory>/<repository>/quorum-pr<n>-<full sha>.json, written to a
#    temporary file first and then renamed. <repository> is a directory the
#    script makes for the repository of the call: the base name of the root of
#    its main checkout (characters other than letters, digits, ".", "_" and
#    "-" become "_"; at most 40 characters), "-", and the first 12 hex digits
#    of the SHA-256 of that root's absolute path. Repositories that are given
#    the same directory therefore never read each other's JSON, marker or
#    lock, even when a PR number and a head commit are the same (a fork).
#    When the file is already there and usable, the review is not called and
#    the file is used (cached=1), whatever its result is: a model that is down
#    does not come back in minutes, so calling again on every gate check would
#    only cost more. "Reviewed already" is read from the file itself, not from
#    a ledger. A file is usable when it is one JSON value, its type is
#    "quorum_result", votes is an array, approved and quorum_met are booleans
#    and, for a PR, target.pr is the PR number. A JSON without quorum_met comes
#    from a copilot-quorum too old to report its quorum; it is not usable, and
#    nothing here reads it another way. A file that is not usable is not
#    reused, and a reason: line says why. For a plan the same holds for the
#    given JSON file, which is used as it is given: to review a revised plan
#    again, give another file name.
#    A saved no_quorum is reused like every other result (result=no_quorum,
#    cached=1), and --retry does not review again for it: --retry only removes
#    the marker of a failed call (see 3). To review the same head again after
#    a no_quorum, rename or delete the file json= names and call again; for a
#    plan, give another file name. The file holds the votes of the review that
#    was handed to the decision maker (see 6), so renaming keeps more.
#    LIMIT: the key of a saved JSON is the repository, the PR number and the
#    head commit. Changing the base branch of a PR changes its diff but not
#    its head, and this script does not detect that: the JSON of the old base
#    is reused, and a base that changes during a review goes unnoticed.
#    Detecting it would take saving and comparing an identifier of the diff.
#    That is left out because the outcome is never a gate and a base change is
#    rare. To review again after a base change, delete the file json= names.
#    PR の JSON は <ディレクトリ>/<リポジトリ>/quorum-pr<n>-<完全な sha>.json に、
#    一時ファイルに書いてから名前を変えて保存する。<リポジトリ> は、呼び出しの
#    リポジトリのためにスクリプトが作るディレクトリで、名前は、本体のルートの
#    basename(英数字と "."・"_"・"-" のほかの字は "_" にし、40 字までにする)、
#    "-"、そのルートの絶対パスの SHA-256 の先頭 12 桁をつないだものである。
#    そのため、同じディレクトリを渡された別のリポジトリは、PR 番号と先頭の
#    コミットが同じでも(fork)、互いの JSON・印・lock を読まない。
#    使えるファイルが既に在れば、結果が何であっても審査を呼ばずにそれを使う
#    (cached=1)。使えないモデルは数分では戻らないので、関所の取り直しのたびに
#    呼ぶと費用だけが増えるためである。「審査が済んだか」は、台帳ではなく
#    ファイルの現物から読む。使えるファイルとは、JSON の値が 1 つで、type が
#    "quorum_result"、votes が配列、approved と quorum_met が真偽値で、PR のとき
#    は target.pr が PR 番号と合うものである。quorum_met の無い JSON は、定足数を
#    返さない古い copilot-quorum の物である。使えない物として扱い、別の読み方は
#    持たない。使えないファイルは再利用せず、理由を reason: の行に出す。計画でも、
#    渡された JSON のファイル(渡されたパスのまま使う)について同じである。直した
#    計画を審査し直すときは、別のファイル名を渡す。
#    保存した no_quorum も、ほかの結果と同じように再利用する(result=no_quorum、
#    cached=1)。--retry を付けても審査し直さない。--retry は、失敗した呼び出しの
#    印を消すだけである(3)。no_quorum の後に同じ先頭のコミットを審査し直すとき
#    は、json= のファイルの名前を変えるか消してから、呼び直す。計画では、別の
#    ファイル名を渡す。このファイルは、決定者に渡した審査(6)の票を持つので、名前
#    を変えるほうが多くを残せる。
#    限界: 保存した JSON の鍵は、リポジトリ・PR 番号・先頭のコミットである。
#    PR の base のブランチを付け替えると、先頭のコミットは変わらずに差分が
#    変わるが、このスクリプトはそれを検知しない。前の base の JSON を再利用し、
#    審査の間の base の付け替えにも気づかない。検知するには、差分の識別子を
#    保存して照らすことが要る。結果は関門ではなく、base の付け替えは稀なので、
#    実装していない。base を付け替えた後に審査し直すときは、json= のファイルを
#    消す。
#
# 3. A failed call is not repeated / 失敗した呼び出しを繰り返さない
#    When a review for a PR was started and left no usable JSON (a timeout,
#    exit code 2 without a usable JSON, an unexpected exit code, stdout that is
#    not a usable result, an exit code and a quorum_met that contradict each
#    other, a head that could not be read afterwards, a JSON that could not be
#    saved), the reason is written as one line to <the JSON name>.failed.
#    While that marker is there, the review is not called and the result is
#    unavailable with cached=1. Only --retry removes the marker and calls
#    again. Failures before the review starts (a missing command, gh failing,
#    the lock, too little time left before the deadline) leave no marker,
#    because calling again costs nothing. A plan has no marker: it is reviewed
#    once.
#    PR の審査を始めたのに使える JSON が残らなかったとき(時間切れ、使える JSON
#    の無い終了コード 2、想定外の終了コード、結果として読めない stdout、食い違う
#    終了コードと quorum_met、審査の後に先頭のコミットを読めない、JSON を保存
#    できない)は、理由を 1 行、<JSON の名前>.failed に書く。この印が在るあいだは
#    審査を呼ばず、unavailable(cached=1)を返す。印を消して呼び直すのは --retry
#    を付けたときだけである。審査を始める前の失敗(コマンドが無い、gh の失敗、
#    排他、締切までの残り時間が足りない)は、呼び直しても費用がかからないので印を
#    残さない。計画は 1 回だけ審査するものなので、印を持たない。
#
# 4. The head must not move during the review / 審査の間に先頭が動いたら捨てる
#    For a PR the script holds a flock on
#    <directory>/<repository>/quorum-pr<n>.lock from before it reads the head
#    commit until it has saved, so two calls never review the same PR at once;
#    the second one waits and then reuses what the first one saved. The head
#    commit is read only after the lock is taken, and the names of the JSON
#    and of the marker are made from that value: a push made while the call
#    waited is then seen, so the files of the commit before it are not reused
#    and the review of the new diff is not compared with the old head. The
#    head is read again after the review. When the two differ, nothing is
#    saved and the result is head_changed with the new commit in head=: it
#    would not be known which commit the review was about. The lock file
#    stays. A plan takes no lock: one commander reviews it once.
#    PR では、先頭のコミットを読む前から保存するまで、
#    <ディレクトリ>/<リポジトリ>/quorum-pr<n>.lock に flock を掛けるので、2 つ
#    の呼び出しが同じ PR を同時に審査することは無い。後の呼び出しは待ってから、
#    先の呼び出しが保存したものを再利用する。先頭のコミットは排他を取った後に
#    読み、JSON と印の名前はその値から作る。排他を待つあいだの push が見える
#    ので、前のコミットのファイルを再利用せず、新しい差分の審査を古い先頭と
#    比べることも無い。審査の後に、先頭のコミットをもう一度読む。前後で違えば、
#    何も保存せず、head= に新しいコミットを入れて head_changed を返す。審査
#    した差分がどのコミットのものか決まらないためである。lock のファイルは
#    残る。計画は、1 人の司令塔が 1 回審査するものなので、排他を掛けない。
#
# 5. The outcome comes from the review / 結果は review から読む
#    copilot-quorum decides whether the quorum was met and says so in its JSON
#    as quorum_met. By default the quorum is a majority of the configured
#    review models (`review.quorum = "majority"`: 2 votes of 3 models), so a
#    review in which one of three models cast no vote is still met. This
#    script does not decide it again from a count of its own. It reads the
#    exit code of the review and the JSON together:
#      | exit   | stdout                               | result                 |
#      |--------|--------------------------------------|------------------------|
#      | 0 or 1 | usable, quorum_met is true           | approved or rejected,  |
#      |        |                                      | as approved says       |
#      | 0 or 1 | usable, quorum_met is false          | unavailable            |
#      | 0 or 1 | quorum_met is missing or no boolean  | unavailable            |
#      | 2      | usable, quorum_met is false          | no_quorum, JSON saved  |
#      | 2      | anything else                        | unavailable            |
#    Exit code 2 is also what a review returns that could not run (no diff,
#    for example), so the exit code alone does not tell a quorum that was not
#    met; the JSON does. In the unavailable rows the JSON is not saved.
#    The counts are there for the report and decide nothing. configured is the
#    length of votes (copilot-quorum keeps one vote per configured review model
#    there, also for a model that failed). approve and reject are the votes
#    with exactly that verdict, cast is their sum, and errors is
#    configured - cast. Only approve and reject are ever counted as cast: the
#    values that are not cast are not listed to be left out, so a verdict
#    value added later is not counted as a vote. A reason: line names the
#    votes that were not cast by their verdict, with the number of each:
#    model_error (the model gave no answer), no_verdict (the answer had no
#    verdict line) and abstain. These three are the values copilot-quorum
#    defines. A vote with any other verdict gets a reason: line of its own, as
#    an unknown value.
#    合議が成立したかどうかは copilot-quorum が決め、JSON の quorum_met で返す。
#    既定の定足数は、設定した審査のモデルの過半数である(`review.quorum =
#    "majority"`。3 モデルなら 2 票)。3 つのモデルのうち 1 つが票を入れなかった
#    回は、成立である。このスクリプトは、自分で票を数えて決め直さない。review の
#    終了コードと JSON を、組にして読む(上の表)。
#      - 終了コード 0 か 1 で、使える JSON の quorum_met が true: approved に従って
#        approved か rejected
#      - 終了コード 0 か 1 で、quorum_met が false・無い・真偽値でない: unavailable
#      - 終了コード 2 で、使える JSON の quorum_met が false: JSON を保存して
#        no_quorum
#      - 終了コード 2 で、そのほか: unavailable
#    終了コード 2 は、review が動けなかったとき(差分を取れない、など)にも返るので、
#    終了コードだけでは不成立と見分けられない。見分けるのは JSON である。
#    unavailable の行では、JSON を保存しない。
#    票の数は報告のための物で、何も決めない。configured は votes の長さである
#    (copilot-quorum は、失敗したモデルの分も含めて、設定した審査のモデルごとに
#    1 票を votes に残す)。approve と reject は verdict がちょうどその値の票の数
#    で、cast はその和、errors は configured - cast である。投じられた票に数える
#    のは approve と reject だけである。数えない値を並べて除く数え方はしないので、
#    後から増えた verdict の値を票に数えることは無い。数えなかった票は、verdict
#    の名前と数を reason: の行に出す。名前は、model_error(モデルから応答を得られ
#    なかった)・no_verdict(応答に判定行が無かった)・abstain で、この 3 つが
#    copilot-quorum の決めている値である。ほかの verdict の票は、知らない値と
#    して、別の reason: の行に出す。
#
# 6. A record of each no_quorum handed to a person / 不成立を人に渡した記録
#    A no_quorum carries no verdict of the models, so a person decides what
#    happens next. To make it readable later how often that was asked and what
#    was answered, a new review that ends with no_quorum appends one "handed"
#    line to <state>/quorum_review/handoffs.jsonl. <state> is $XDG_STATE_HOME
#    when that is an absolute path, and ~/.local/state otherwise. The file is
#    JSON Lines and append only; it is neither the state file nor in a vault,
#    because the secretary, who calls the review of a PR, writes to neither.
#      {"id":"nq-<12 hex digits>","kind":"handed","time":"<UTC>",
#       "repo":"<root>","mode":"pr"|"plan","pr":<n>|null,
#       "brief":"<file name of the brief>"|null,"head":"<sha>"|null,
#       "configured":<n>,"cast":<n>,"approve":<n>,"reject":<n>,"errors":<n>,
#       "json":"<the saved JSON>","copy":"<a copy that stays>"}
#    json is the file json= names, which is renamed or replaced when the same
#    review is run again. copy is <state>/quorum_review/handoffs/<ID>.json, a
#    copy made before the line is added, which nothing renames. The ledger and
#    the copies are made readable by their owner only (mode 600, whatever the
#    umask is), and a ledger that is already there is narrowed before a line
#    is added: they name repositories, PRs and the decision maker's words.
#    The ID is "nq-" and the first 12 hex digits of the SHA-256 of the saved
#    JSON, so one review has one ID and a reused JSON gives the same ID again.
#    A reason: line names it as id=<ID>. The line is one write under a lock on
#    the file, so two calls at once never mix their lines.
#    A reused no_quorum (cached=1) adds no line: the reason: line names the ID
#    of the line that the saving call wrote. When that call could not write
#    it, the reason: line says that there is no line, and none is written
#    afterwards. A record that cannot be written never changes the result and
#    never stops the script: it is one reason: line.
#    The decision maker's answer is added to the same file by
#    quorum_answer.sh <ID> <proceed|rework|rereview> [<note>], which the
#    commander calls (see that script).
#    不成立の回にはモデルの結論が無いので、次にどうするかは人が決める。それを
#    何回聞いて、何と答えたかを後から読めるように、新しい審査が no_quorum で
#    終わるときに、<state>/quorum_review/handoffs.jsonl に「渡した」の 1 行を足す。
#    <state> は、$XDG_STATE_HOME が絶対パスならその値で、そうでなければ
#    ~/.local/state である。JSON Lines の追記だけのファイルで、状態ファイルでも
#    vault の中でもない。PR の審査を呼ぶ secretary は、どちらにも書かないためで
#    ある。行のキーは上のとおりで、brief は指示書のファイル名である。
#    json は json= のファイルで、同じ審査をやり直すと名前が変わるか置き換わる。
#    copy は <state>/quorum_review/handoffs/<ID>.json で、行を足す前に作る控えで
#    あり、名前は変わらない。記録と控えは、umask に関係なく、持ち主だけが読める
#    ようにし(600)、既に在る記録も行を足す前に絞る。リポジトリ・PR・決定者の文を
#    持つためである。
#    ID は、"nq-" と、保存した JSON の SHA-256 の先頭 12 桁をつないだ物である。
#    審査 1 回に ID が 1 つ決まり、再利用した JSON からは同じ ID が求まる。ID は
#    reason: の行に id=<ID> で出す。行は、ファイルに排他を掛けて 1 回の書き込みで
#    足すので、同時の 2 つの呼び出しの行が混ざることは無い。
#    再利用した no_quorum(cached=1)では、行を足さない。reason: の行に、保存した
#    呼び出しが書いた行の ID を出す。その呼び出しが行を書けていなかったときは、
#    行が無いことを reason: の行に出し、後から補って書かない。記録を書けなくても、
#    結果は変わらず、スクリプトも止まらない。reason: の行が 1 つ増えるだけである。
#    決定者の答えは、司令塔が quorum_answer.sh <ID> <proceed|rework|rereview>
#    [<メモ>] で、同じファイルに足す(そのスクリプトの説明を参照)。
#
# Usage / 使い方:
#   bash ~/.claude/skills/wt/quorum_review.sh [--retry] pr <PR number> <directory>
#   bash ~/.claude/skills/wt/quorum_review.sh plan <brief file> <JSON file>
#   Run it inside the repository. For a PR, `copilot-quorum review --pr <n>` is
#   called without --focus, so that the reviewers do not receive the author's
#   own view. For a plan, the brief goes to the review's stdin with one fixed
#   --focus sentence (review has no input made for plans, so this is a trial).
#   --retry only matters for a PR: it calls again after a failed call. A
#   usable JSON is reused with --retry too.
#   One call ends within QUORUM_REVIEW_DEADLINE seconds, the wait for the lock
#   included: 590 by default, which is the 600 seconds a foreground Bash tool
#   call may take minus 10 for starting the call (the Bash tool: timeout
#   600000). A call that is stopped from outside leaves neither a JSON nor a
#   marker, so the next one pays again; the deadline is there to end the call
#   by itself before that. It is kept in two places.
#   - The wait for the lock ends QUORUM_REVIEW_GH_TIMEOUT + 5 + 5 seconds
#     before the deadline (70 by default), which is the time to read the head
#     and to reuse a saved JSON. By default the wait is at most 520 seconds.
#   - A review is started only while the time left covers the review and what
#     follows it: QUORUM_REVIEW_TIMEOUT + 10 (the review, and stopping it) +
#     QUORUM_REVIEW_GH_TIMEOUT + 5 (reading the head again, and stopping gh)
#     + 5 (saving) seconds, 420 + 10 + 60 + 5 + 5 = 500 by default. With less
#     left, the review is not started: the result is unavailable, no marker is
#     left, and the next call reviews. By default 590 - 500 = 90 seconds may
#     pass before the review (the wait for the lock and the first gh call).
#   For a plan the time after the review is the 5 seconds of saving alone.
#   リポジトリの中で呼ぶ。PR では `copilot-quorum review --pr <n>` を --focus
#   なしで呼ぶ(実装した側の見立てを審査する側に渡さないため)。計画では、
#   指示書を review の標準入力に流し、決まった 1 文だけを --focus に渡す
#   (review には計画を渡す専用の口が無いので、これは試しである)。--retry は
#   PR のときだけ意味を持ち、失敗した呼び出しの後に呼び直す。使える JSON が
#   在れば、--retry を付けても再利用する。
#   1 回の呼び出しは、排他の待ちを含めて、QUORUM_REVIEW_DEADLINE 秒の内に
#   終わる。既定は 590 秒で、Bash ツールの前面の呼び出しの上限 600 秒から、
#   呼び出しの起動の 10 秒を引いた値である(Bash ツールなら timeout 600000)。
#   外から止められた呼び出しは JSON も印も残さず、次の呼び出しがもう一度費用を
#   払う。締切は、その前にスクリプトが自分で終わるために在り、2 か所で守る。
#   - 排他の待ちは、締切の QUORUM_REVIEW_GH_TIMEOUT + 5 + 5 秒前(既定で 70 秒
#     前)に打ち切る。これは、先頭のコミットを読み、保存した JSON を再利用する
#     ための時間である。既定では、待つのは最大 520 秒である。
#   - 審査は、残り時間が審査とその後始末に足りるときだけ始める。要る時間は、
#     QUORUM_REVIEW_TIMEOUT + 10(審査と、その打ち切り)+
#     QUORUM_REVIEW_GH_TIMEOUT + 5(先頭のコミットの読み直しと、gh の打ち切り)
#     + 5(保存)秒で、既定では 420 + 10 + 60 + 5 + 5 = 500 秒である。足りな
#     ければ審査を始めず、unavailable を返す。印は残さないので、次の呼び出しが
#     審査する。既定では、審査の前に使えるのは 590 - 500 = 90 秒(排他の待ちと
#     最初の gh)である。
#   計画では、審査の後に要る時間は、保存の 5 秒だけである。
#
# Environment / 環境変数:
#   QUORUM_REVIEW_TIMEOUT       seconds one review may take before it is
#                               stopped (default 420, at least 1). The default
#                               leaves room for the rest of a call under the
#                               deadline (see Usage).
#                               審査を打ち切るまでの秒数。既定は、締切の内に
#                               呼び出しの残りの手順が収まる値である(使い方)
#   QUORUM_REVIEW_GH_TIMEOUT    seconds one gh call may take (default 60, at
#                               least 1)
#                               gh の 1 回の呼び出しを打ち切るまでの秒数
#   QUORUM_REVIEW_DEADLINE      seconds the whole call may take, the wait for
#                               the lock included (default 590). It must be at
#                               least the time one review and what follows it
#                               need (see Usage); a smaller value is a wrong
#                               setting (exit 2).
#                               1 回の呼び出しの全体(排他の待ちを含む)の締切
#                               の秒数。審査とその後始末に要る時間(使い方)
#                               より短い値は、設定の誤り(終了コード 2)である
#   QUORUM_REVIEW_LOCK_TIMEOUT  seconds to wait for the lock of the PR at
#                               most (default: as long as the deadline allows,
#                               at least 0). The deadline cuts a longer wait.
#                               PR の排他を待つ秒数の上限。既定は、締切が許す
#                               かぎり待つ。締切より長い待ちは、締切が打ち切る
#   QUORUM_REVIEW_ALLOW         the allow list file
#                               (default ~/.claude/quorum_allow). It must not
#                               be inside the reviewed repository (see 1).
#                               許可の一覧のファイル。審査するリポジトリの中に
#                               在ってはならない(1)
#   XDG_STATE_HOME              the directory that holds
#                               quorum_review/handoffs.jsonl (see 6), when it
#                               is an absolute path (default ~/.local/state)
#                               quorum_review/handoffs.jsonl(6)を置くディレク
#                               トリ。絶対パスのときだけ使う
#
# Output / 出力 (stdout):
#   The end of stdout is always these lines, in this order:
#     reason: <text>      zero or more lines: why the result is what it is
#     meaning: <text>     what the result means, a fixed sentence per result
#     votes: <model>=<verdict> ...   the votes that were read, or "votes: -"
#     result=<result> configured=<n> cast=<n> approve=<n> reject=<n> errors=<n> exit=<code> cached=<0|1> head=<sha> json=<path>
#   exit= is the exit code of the review (0 approved, 1 rejected, 2 failed or
#   quorum not met, 124 or 137 stopped by the timeout), or "-" when it was not
#   called. head=
#   is the full head commit of the PR, or "-". json= is the saved or reused
#   file, or "-"; it is the last field, so it runs to the end of the line.
#   When the votes were read but the JSON could not be saved, or the exit
#   code and quorum_met contradict each other, the result is unavailable with
#   json=-, and the counts and votes: still show what was read: the reasons of
#   the votes and the synthesis are lost with the JSON.
#   For a no_quorum, one reason: line holds id=<ID>, the ID of its line in the
#   record of handoffs (see 6).
#   stdout の終わりは、いつも上の行がこの順で並ぶ。reason: は 0 行以上で、結果
#   の理由。meaning: は結果の意味で、結果ごとに決まった文。votes: は読めた票で、
#   無ければ "votes: -"。exit= は review の終了コード(0 が承認、1 が否認、2 が
#   実行の失敗か不成立、124 か 137 が時間切れ)で、呼ばなかったときは "-"。head= は PR の
#   先頭のコミットの完全な sha か "-"。json= は保存したか再利用したファイルか
#   "-" で、最後の欄なので行末までがパスである。
#   票を読めたのに JSON を保存できなかったときと、終了コードと quorum_met が
#   食い違うときは、unavailable(json=-)を返し、票の数と votes: の行には読めた票を
#   出す。票の理由と統合の結論は、JSON と一緒に失われる。
#   no_quorum では、reason: の行の 1 つが id=<ID> を持つ。不成立を人に渡した記録
#   (6)の、その審査の行の ID である。
#
# Results / 結果:
#   | result       | meaning / 意味                                          |
#   |--------------|---------------------------------------------------------|
#   | approved     | the quorum was met; the JSON says approved              |
#   |              | 合議が成立し(quorum_met が true)、JSON が承認           |
#   | rejected     | the quorum was met; the JSON says rejected              |
#   |              | 合議が成立し(quorum_met が true)、JSON が否認           |
#   | no_quorum    | the review reported that the quorum was not met         |
#   |              | review が、定足数に満たないと返した(quorum_met が false)|
#   | unavailable  | the review could not be called or left no usable JSON   |
#   |              | 審査を呼べなかったか、使える JSON が残らなかった        |
#   | not_allowed  | the repository is not allowed; the review was not called|
#   |              | 許可されていないリポジトリなので、審査を呼ばなかった    |
#   | head_changed | the PR's head moved during the review; nothing was saved|
#   |              | 審査の間に PR の先頭が動いたので、何も保存しなかった    |
#
# Exit codes / 終了コード:
#   0  a result line was printed, whatever the result is (never a gate)
#      結果の行を出した。結果が何であっても 0(関門にしない)
#   2  the script could not run: wrong arguments or settings (no result line)
#      スクリプトが動けない。引数か設定の誤り(結果の行なし)
set -euo pipefail

# Only a mistake of the caller ends without a result line. Whatever goes wrong
# later becomes a result with a reason, so that it is reported and not lost.
# 結果の行なしで終わるのは、呼ぶ側の誤りだけ。その後の失敗は、黙って消えない
# ように、どれも理由つきの結果にする。
die() {
  echo "quorum_review.sh: $*" >&2
  exit 2
}

# The one sentence given to --focus for a plan / 計画のときに --focus に渡す決まった 1 文
readonly plan_focus='入力は差分ではなく、作業の計画(指示書)である。計画の抜け・矛盾・危険な手順を指摘する'

# 1. Arguments / 引数
readonly usage='usage: quorum_review.sh [--retry] pr <PR number> <directory> | plan <brief file> <JSON file> (see --help)'
retry=0
args=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    -h | --help)
      sed -n '2,/^set -euo pipefail$/p' "${BASH_SOURCE[0]}" | sed '$d'
      exit 0
      ;;
    --retry)
      retry=1
      ;;
    -*)
      die "unknown option: $1"
      ;;
    *)
      args+=("$1")
      ;;
  esac
  shift
done
[ "${#args[@]}" -eq 3 ] || die "$usage"
mode="${args[0]}"
pr='' plan='' out_dir='' target=''
case "$mode" in
  pr)
    pr="${args[1]}"
    [[ "$pr" =~ ^[1-9][0-9]{0,8}$ ]] || die "the PR number must be a positive integer, got '$pr'"
    out_dir="${args[2]}"
    [ -n "$out_dir" ] || die "the directory for the JSON must not be empty"
    ;;
  plan)
    plan="${args[1]}"
    { [ -f "$plan" ] && [ -r "$plan" ]; } || die "the brief file cannot be read: $plan"
    [ -s "$plan" ] || die "the brief file is empty: $plan"
    target="${args[2]}"
    [ -n "$target" ] || die "the JSON file must not be empty"
    [ ! -d "$target" ] || die "the JSON file is a directory: $target"
    out_dir="$(dirname -- "$target")"
    ;;
  *)
    die "$usage"
    ;;
esac

# 2. Settings / 設定
# setting <variable> <environment name> <default> <minimum>
setting() {
  local value="${!2:-$3}"
  if ! [[ "$value" =~ ^[0-9]{1,9}$ ]] || [ "$((10#$value))" -lt "$4" ]; then
    die "$2 must be a whole number of at least $4, got '$value'"
  fi
  printf -v "$1" '%d' "$((10#$value))"
}
# Declared here, since setting assigns them by name / setting が名前で代入するので、ここで宣言する
review_timeout='' gh_timeout='' lock_timeout='' deadline=''
setting review_timeout QUORUM_REVIEW_TIMEOUT 420 1
setting gh_timeout QUORUM_REVIEW_GH_TIMEOUT 60 1
setting deadline QUORUM_REVIEW_DEADLINE 590 1
setting lock_timeout QUORUM_REVIEW_LOCK_TIMEOUT "$deadline" 0
allow_file="${QUORUM_REVIEW_ALLOW:-${HOME:-}/.claude/quorum_allow}"
# The record of the no_quorum results handed to a person (6 in the header). A
# relative XDG_STATE_HOME is not used, as the XDG specification says.
# 不成立を人に渡した記録(先頭の説明の 6)。相対パスの XDG_STATE_HOME は、XDG の
# 仕様のとおり使わない。
state_home="${XDG_STATE_HOME:-}"
[[ "$state_home" == /* ]] || state_home="${HOME:-}/.local/state"
readonly ledger="$state_home/quorum_review/handoffs.jsonl"

# The deadline is measured on SECONDS, which counts from the start of this
# shell. The budgets below are the seconds a step may take at most, the time
# to stop a command that does not end included (timeout -k).
# 締切は、このシェルが始まってからの秒数 SECONDS で測る。下の値は、各手順に
# かかる秒数の上限で、終わらないコマンドを止める時間(timeout -k)を含む。
readonly review_grace=10 gh_grace=5 save_margin=5
# head_budget: reading the head commit once / 先頭のコミットを 1 回読む
readonly head_budget=$((gh_timeout + gh_grace))
# review_budget: one review and everything after it / 審査 1 回と、その後の全部
if [ "$mode" = pr ]; then
  readonly review_budget=$((review_timeout + review_grace + head_budget + save_margin))
else
  readonly review_budget=$((review_timeout + review_grace + save_margin))
fi
if [ "$deadline" -lt "$review_budget" ]; then
  die "QUORUM_REVIEW_DEADLINE must be at least $review_budget, the time one review and what follows it need, got '$deadline'"
fi

# 3. The result line / 結果の行
configured=0 cast=0 approve=0 reject=0 errors=0
review_exit='-' cached=0 head_sha='-' json_out='-'
votes_line='votes: -'
approved_flag='' quorum_met_flag=''
reasons=()
work='' tmp_json='' marker=''
trap '[ -z "$work" ] || rm -rf "$work"; [ -z "$tmp_json" ] || rm -f "$tmp_json"' EXIT

# reason <text>: one more reason: line, kept on one line / reason: の行を 1 つ足す
reason() {
  local text="$*"
  text="${text//$'\n'/ }"
  text="${text//$'\r'/ }"
  text="${text//$'\t'/ }"
  reasons+=("$text")
}

# The meaning of each result, a fixed sentence / 結果ごとの意味。決まった文
meaning() {
  case "$1" in
    approved) echo '合議は成立し、承認だった。関門には使わない' ;;
    rejected) echo '合議は成立し、否認だった。関門には使わない(関所も worker の起動も止めない)。票の内訳を決定者に見せる' ;;
    no_quorum) echo '合議は不成立。投じられた票が定足数に満たなかった。承認でも否認でもない。関門には使わない。票の内訳を決定者に見せる' ;;
    unavailable) echo '合議を呼べなかった。理由は reason: の行に在る。関門には使わない' ;;
    not_allowed) echo '未許可。このリポジトリでは合議を呼ばなかった。理由は reason: の行に在る。関門には使わない' ;;
    head_changed) echo '審査の間に PR の先頭のコミットが動いたので、結果を捨てた。関門には使わない。新しいコミットについて呼び直せる' ;;
  esac
}

# finish <result>: prints the end of stdout and exits 0
# finish <result>: stdout の終わりの行を出して、終了コード 0 で終わる
finish() {
  local line
  for line in ${reasons[@]+"${reasons[@]}"}; do
    printf 'reason: %s\n' "$line"
  done
  printf 'meaning: %s\n' "$(meaning "$1")"
  printf '%s\n' "$votes_line"
  printf 'result=%s configured=%d cast=%d approve=%d reject=%d errors=%d exit=%s cached=%d head=%s json=%s\n' \
    "$1" "$configured" "$cast" "$approve" "$reject" "$errors" "$review_exit" "$cached" "$head_sha" "$json_out"
  exit 0
}

# need <command...>: a missing command is a result, not a crash
# need <command...>: コマンドが無いことも、落ちずに結果として返す
need() {
  local cmd
  for cmd in "$@"; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
      reason "${cmd} が PATH に無い"
      finish unavailable
    fi
  done
}

# last_line <file>: the last non-empty line, at most 200 characters
# last_line <file>: 空でない最後の行の、先頭 200 字
last_line() {
  local text
  text="$(grep -v '^[[:space:]]*$' "$1" 2>/dev/null | tail -n 1 | cut -c1-200)" || true
  printf '%s' "$text"
}

# 4. Allowed repositories / 送ってよいリポジトリ
need git
repo_root=''
if top="$(git rev-parse --show-toplevel 2>/dev/null)" && [ -n "$top" ]; then
  # A linked worktree is listed by the root of its main checkout, as
  # close_gate.sh resolves it. / linked worktree は本体のルートで照らす
  # (close_gate.sh と同じ求め方)。
  common="$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || common=''
  if [ "$(basename -- "$common")" = .git ]; then
    repo_root="$(dirname -- "$common")"
  else
    repo_root="$top"
  fi
fi

# real_path <path>: sets real_out to the physical absolute path of something
# that exists, with every symbolic link followed. It fails when realpath is
# missing or the path does not lead anywhere. The path comes back in a
# variable, not on stdout: $(...) drops every newline at the end, and a
# directory named $'linked\n' would then look like its neighbour 'linked', so
# that a list inside it would pass as a list outside the repository.
# real_path <path>: 在るものの実体の絶対パスを real_out に入れる。symlink を全部
# 解く。realpath が無いときと、パスの先に何も無いときは失敗する。パスは stdout
# ではなく変数で返す。$(...) は末尾の改行を全部落とすので、名前が改行で終わる
# ディレクトリが、改行の無い隣のディレクトリに見えて、その中の一覧がリポジトリの
# 外の一覧として通ってしまうためである。
real_out=''
real_path() {
  local out
  real_out=''
  command -v realpath >/dev/null 2>&1 || return 1
  # The x keeps the newlines of the name; only the one realpath adds is cut.
  # x を足して名前の改行を残し、realpath が足した 1 つだけを落とす。
  out="$(realpath -e -- "$1" 2>/dev/null && printf x)" || return 1
  out="${out%x}"
  out="${out%$'\n'}"
  [[ "$out" == /* ]] || return 1
  real_out="$out"
}

# under <path> <directory>: the path is the directory or something below it.
# The comparison ends at a directory boundary: /a/repo does not hold
# /a/repo2/list. Both are physical paths.
# under <path> <directory>: パスが、そのディレクトリか、その下に在る。比べるのは
# ディレクトリの境界までで、/a/repo は /a/repo2/list を含まない。どちらも実体の
# パスで渡す。
under() {
  [ "$2" != / ] || return 0
  case "$1" in
    "$2" | "$2"/*) return 0 ;;
  esac
  return 1
}

# holding_root: sets allow_holder to the checkout that holds the allow list,
# or to '' when none does. The checkouts are the main one and every worktree
# `git worktree list` names. It fails when that cannot be decided: the list of
# worktrees cannot be read, or a root that exists cannot be resolved. A root
# that is not there (a worktree whose directory was removed) holds nothing.
# holding_root: 許可の一覧を中に持つチェックアウトを allow_holder に入れる。
# 無ければ空にする。チェックアウトは、本体と、`git worktree list` が出す全部の
# worktree である。決められないとき(worktree の一覧を読めない、在るルートの実体
# のパスを求められない)は失敗する。無いルート(ディレクトリが消された worktree)
# は、何も中に持たない。
allow_real='' allow_holder=''
holding_root() {
  local -a records roots
  local record root real
  allow_holder=''
  # -z: a root may hold a newline / ルートに改行が在ってもよいように -z で読む
  mapfile -d '' -t records < <(git worktree list --porcelain -z 2>/dev/null)
  wait "$!" || return 1
  roots=("$repo_root" "$top")
  for record in ${records[@]+"${records[@]}"}; do
    case "$record" in
      'worktree '*) roots+=("${record#worktree }") ;;
    esac
  done
  # The main checkout and this one are in the list too, so 2 entries or fewer
  # means git printed no worktree at all.
  # 本体と今居るチェックアウトも一覧に出るので、2 個以下なら、git は worktree を
  # 1 つも出していない。
  [ "${#roots[@]}" -gt 2 ] || return 1
  for root in "${roots[@]}"; do
    if ! real_path "$root"; then
      [ -e "$root" ] || continue
      return 1
    fi
    real="$real_out"
    if under "$allow_real" "$real"; then
      allow_holder="$real"
      return 0
    fi
  done
  return 0
}

# listed: the repository root is a line of the allow list. It reads the
# physical path that was checked, not the given one, so that a link changed
# after the check is not followed.
# listed: ルートが一覧の行に在る。渡されたパスではなく、確かめた実体のパスを読む
# ので、確かめた後に付け替えられたリンクはたどらない。
listed() {
  local line
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%$'\r'}"
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    case "$line" in
      '' | '#'*) continue ;;
    esac
    [ "$line" = / ] || line="${line%/}"
    if [ "$line" = "$repo_root" ]; then
      return 0
    fi
  done <"$allow_real"
  return 1
}

if [ -z "$repo_root" ]; then
  reason 'リポジトリのルートを求められない(git のリポジトリの中で呼ぶ)'
  finish not_allowed
fi
if ! { [ -f "$allow_file" ] && [ -r "$allow_file" ]; }; then
  reason "許可の一覧のファイル ${allow_file} が無いか、読めない"
  finish not_allowed
fi
# Where the list really is, before a line of it is read. A list that the
# repository side can rewrite must not decide what is sent out.
# 一覧の中身を読む前に、一覧が実際に在る場所を確かめる。リポジトリの側で書き
# 換えられる一覧に、何を外へ送るかを決めさせない。
if ! real_path "$allow_file"; then
  reason "許可の一覧 ${allow_file} の実体のパス(symlink を解いた先)を求められない(realpath が PATH に無いか、失敗した)。一覧がリポジトリの外に在ることを確かめられないので、審査を呼ばない"
  finish not_allowed
fi
allow_real="$real_out"
if ! holding_root; then
  reason "リポジトリ ${repo_root} のチェックアウト(本体と worktree)を確かめられない(git worktree list --porcelain -z の失敗か、在るルートの実体のパスを求められない)。許可の一覧がその外に在ることを確かめられないので、審査を呼ばない"
  finish not_allowed
fi
if [ -n "$allow_holder" ]; then
  reason "許可の一覧 ${allow_file} の実体 ${allow_real} が、審査するリポジトリのチェックアウト ${allow_holder} の中に在る。リポジトリの側で書き換えられる一覧では、審査を呼ばない(一覧は、本体と worktree の外に置く)"
  finish not_allowed
fi
if ! listed; then
  reason "リポジトリ ${repo_root} は、許可の一覧 ${allow_file} に無い"
  finish not_allowed
fi
if [ -n "${GH_REPO:-}" ]; then
  reason 'GH_REPO が設定されているので、gh が読むリポジトリが、許可を確かめたリポジトリと同じか決まらない'
  finish not_allowed
fi

# 5. Tools and places / 道具と置き場
need jq timeout flock mktemp
[ "$mode" != pr ] || need gh sha256sum
if ! work="$(mktemp -d 2>/dev/null)"; then
  work=''
  reason '作業用のディレクトリを作れない(mktemp -d の失敗)'
  finish unavailable
fi
if ! { mkdir -p -- "$out_dir" 2>/dev/null && abs_dir="$(cd -- "$out_dir" 2>/dev/null && pwd)"; }; then
  reason "JSON を置くディレクトリ ${out_dir} を作れないか、入れない"
  finish unavailable
fi
out_dir="$abs_dir"

# repo_key: the name of the directory of this repository under the given one:
# the base name of the root, "-", and the first 12 hex digits of the SHA-256 of
# the root's absolute path. The base name is only there for a reader; the
# digits tell two roots with the same base name apart. LC_ALL=C makes the
# pattern mean the same bytes under every locale.
# repo_key: 渡されたディレクトリの下の、このリポジトリのディレクトリの名前。
# ルートの basename、"-"、ルートの絶対パスの SHA-256 の先頭 12 桁をつなぐ。
# basename は人が読むためのもので、同じ basename の 2 つのルートは桁で分かれる。
# LC_ALL=C は、パターンがどのロケールでも同じバイトを指すようにする。
repo_key() {
  local LC_ALL=C name sum
  name="$(basename -- "$repo_root")"
  name="${name//[!A-Za-z0-9._-]/_}"
  sum="$(printf '%s' "$repo_root" | sha256sum 2>/dev/null)" || return 1
  sum="${sum%% *}"
  [[ "$sum" =~ ^[0-9a-f]{64}$ ]] || return 1
  printf '%s-%s' "${name:0:40}" "${sum:0:12}"
}

# place: the directory the JSON goes to. For a PR it is the directory of the
# repository, which also holds the marker and the lock; for a plan it is the
# directory of the given file.
# place: JSON を置くディレクトリ。PR ではリポジトリごとのディレクトリで、印と
# lock もここに置く。計画では、渡されたファイルのディレクトリである。
if [ "$mode" = plan ]; then
  place="$out_dir"
  target="$place/$(basename -- "$target")"
else
  if ! key="$(repo_key)"; then
    reason "リポジトリ ${repo_root} のディレクトリの名前を作れない(sha256sum の失敗)"
    finish unavailable
  fi
  place="$out_dir/$key"
  if ! mkdir -p -- "$place" 2>/dev/null; then
    reason "リポジトリごとのディレクトリ ${place} を作れない"
    finish unavailable
  fi
fi

# 6. Reading a result / 結果を読む
# Both filters read the file slurped, so that an empty file is "no value" and
# not "nothing wrong": jq prints nothing and exits 0 on empty input.
# どちらのフィルタも、ファイルを -s でまとめて読む。jq は空の入力に何も出さず
# 終了コード 0 で終わるので、空のファイルを「問題なし」と読まないためである。
# $pr is a jq variable (--arg pr), so it must stay unexpanded by the shell.
# $pr は jq の変数(--arg pr)なので、シェルに展開させない。
# shellcheck disable=SC2016
readonly shape_filter='
if length != 1 then "JSON の値が 1 つでない(\(length) 個)"
else .[0]
  | if type != "object" then "一番上の値がオブジェクトでない"
    elif .type != "quorum_result" then "type が quorum_result でない"
    elif (.votes | type) != "array" then "votes が配列でない"
    elif (.approved | type) != "boolean" then "approved が真偽値でない"
    elif (.quorum_met | type) != "boolean"
      then "quorum_met が真偽値でない(キーが無いか、値が真偽値でない。定足数を返さない古い copilot-quorum の JSON は使わない)"
    elif $pr != "" and ((.target | type) != "object" or (.target.pr | tostring) != $pr)
      then "target.pr が PR 番号 \($pr) と合わない"
    else "" end
end'
# The last line is a sentinel, so that empty fields before it survive $(...)
# 最後の行は番兵。その前の空の欄が $(...) で消えないようにする
# $name is a jq variable (as $name), so it must stay unexpanded by the shell.
# $name は jq の変数(as $name)なので、シェルに展開させない。
# shellcheck disable=SC2016
readonly tally_filter='
def verdict: if type == "object" then .verdict else null end;
def word: if type == "string" then gsub("\\s+"; "_") else tojson end;
.[0]
| (.votes | length),
  ([.votes[] | select(verdict == "approve")] | length),
  ([.votes[] | select(verdict == "reject")] | length),
  .approved,
  .quorum_met,
  ([("model_error", "no_verdict", "abstain") as $name
    | {name: $name, count: ([.votes[] | select(verdict == $name)] | length)}
    | select(.count > 0) | "\(.name)=\(.count)"]
    | join(" ")),
  ([.votes[] | verdict
    | select(. != "approve" and . != "reject" and . != "model_error" and . != "no_verdict" and . != "abstain")
    | word]
    | unique | join(" ")),
  ([.votes[] | if type == "object" then "\(.model // "?" | word)=\(.verdict // "?" | word)" else "?=?" end]
    | join(" ")),
  "end"'

# shape_problem <file>: prints why the file is not a usable result, or nothing
# shape_problem <file>: 使える結果でない理由を出す。使えるなら何も出さない
shape_problem() {
  jq -r -s --arg pr "$pr" "$shape_filter" "$1" 2>/dev/null || echo 'JSON として読めない'
}

# tally <file>: sets the counts, the two flags and the votes line from a usable
# file. Only approve and reject are counted as cast. The votes that were not
# cast are named by their verdict in a reason: line; the three values that
# copilot-quorum defines for them are model_error (the model gave no answer),
# no_verdict (the answer had no verdict line) and abstain. The counts are for
# the report: they do not decide the result.
# tally <file>: 使えるファイルから、票の数・2 つの旗・votes: の行を決める。投じ
# られた票に数えるのは approve と reject だけである。数えなかった票は、verdict
# の名前で reason: の行に出す。copilot-quorum が決めている値は、model_error
# (モデルから応答を得られなかった)・no_verdict(応答に判定行が無かった)・
# abstain の 3 つである。票の数は報告のための物で、結果を決めない。
tally() {
  local out named unknown
  local -a field
  out="$(jq -r -s "$tally_filter" "$1" 2>/dev/null)" || return 1
  mapfile -t field <<<"$out"
  [ "${#field[@]}" -eq 9 ] || return 1
  [[ "${field[0]}" =~ ^[0-9]+$ && "${field[1]}" =~ ^[0-9]+$ && "${field[2]}" =~ ^[0-9]+$ ]] || return 1
  configured="${field[0]}"
  approve="${field[1]}"
  reject="${field[2]}"
  approved_flag="${field[3]}"
  quorum_met_flag="${field[4]}"
  named="${field[5]}"
  unknown="${field[6]}"
  [ -z "${field[7]}" ] || votes_line="votes: ${field[7]}"
  cast=$((approve + reject))
  errors=$((configured - cast))
  if [ -n "$named" ]; then
    reason "投じられた票に数えなかった票(errors に数えた)は、verdict ごとに: ${named}"
  fi
  if [ -n "$unknown" ]; then
    reason "approve・reject・model_error・no_verdict・abstain のどれでもない、知らない verdict の票は、投じられた票に入れず errors に数えた: ${unknown}"
  fi
}

# The record of a no_quorum handed to a person (6 in the header)
# 不成立を人に渡した記録(先頭の説明の 6)
# handoff_id <file>: the ID of the review whose JSON the file is: "nq-" and the
# first 12 hex digits of the SHA-256 of the file. The JSON of a review holds
# its time and every vote, so two reviews do not share an ID, and a reused
# file gives the ID of the call that saved it without a second ledger.
# handoff_id <file>: そのファイルが JSON である審査の ID。"nq-" と、ファイルの
# SHA-256 の先頭 12 桁をつなぐ。審査の JSON は時刻と全部の票を持つので、2 つの
# 審査が同じ ID になることは無い。再利用したファイルからは、保存した呼び出しの
# ID が、別の台帳なしで求まる。
handoff_id() {
  local sum
  command -v sha256sum >/dev/null 2>&1 || return 1
  sum="$(sha256sum <"$1" 2>/dev/null)" || return 1
  sum="${sum%% *}"
  [[ "$sum" =~ ^[0-9a-f]{64}$ ]] || return 1
  printf 'nq-%s' "${sum:0:12}"
}

# append_record <line>: adds one line to the ledger, under a lock on the ledger
# and with one write, so that two calls at once never mix their lines.
# append_record <行>: 記録のファイルに 1 行を足す。記録のファイルに排他を掛け、
# 1 回の書き込みで足すので、同時の 2 つの呼び出しの行が混ざることは無い。
append_record() {
  local fd
  # The ledger names repositories, PRs and what the decision maker wrote, so
  # only its owner may read it, whatever the caller's umask is. A ledger that
  # is already there is narrowed before a line is added.
  # 記録は、リポジトリ・PR・決定者が書いた文を持つので、呼び出し元の umask に
  # 関係なく、持ち主だけが読めるようにする。既に在る記録も、行を足す前に絞る。
  (umask 077 && mkdir -p -- "$(dirname -- "$ledger")" && : >>"$ledger") 2>/dev/null || return 1
  chmod 600 -- "$ledger" 2>/dev/null || return 1
  exec {fd}>>"$ledger"
  if ! flock -w 2 "$fd" 2>/dev/null || ! printf '%s\n' "$1" 1>&"$fd" 2>/dev/null; then
    exec {fd}>&-
    return 1
  fi
  exec {fd}>&-
}

# hand_over: for a new review that ends with no_quorum, writes the "handed"
# line and names its ID in a reason: line. A record that cannot be written is
# one more reason: line; the result does not change.
# hand_over: 新しい審査が no_quorum で終わるときに、「渡した」の行を書き、ID を
# reason: の行に出す。記録を書けないことは、reason: の行が 1 つ増えるだけで、
# 結果は変わらない。
hand_over() {
  local id now row copy
  if ! id="$(handoff_id "$json_out")"; then
    reason "不成立を決定者に渡した記録を書けなかった(${json_out} から ID を作れない。sha256sum が無いか、失敗した)。結果は変わらない"
    return 0
  fi
  # json= is renamed or replaced when the same review is run again, so the
  # line also names a copy that stays: <the ledger's directory>/handoffs/<ID>.json
  # json= のファイルは、同じ審査をやり直すときに名前が変わるか、置き換わる。行に
  # は、動かない控え(記録のディレクトリの handoffs/<ID>.json)も書く。
  copy="$(dirname -- "$ledger")/handoffs/${id}.json"
  if ! (umask 077 && mkdir -p -- "$(dirname -- "$copy")" && cp -f -- "$json_out" "$copy") 2>/dev/null; then
    reason "不成立を決定者に渡した記録を ${ledger} に書けなかった(id=${id} の行は無い)。結果は変わらない"
    return 0
  fi
  TZ=UTC printf -v now '%(%Y-%m-%dT%H:%M:%SZ)T' -1
  if ! row="$(jq -c -n --arg id "$id" --arg time "$now" --arg repo "$repo_root" --arg mode "$mode" \
    --arg pr "$pr" --arg brief "$plan" --arg head "$head_sha" --arg json "$json_out" --arg copy "$copy" \
    --argjson configured "$configured" --argjson cast "$cast" --argjson approve "$approve" \
    --argjson reject "$reject" --argjson errors "$errors" '
    {id: $id, kind: "handed", time: $time, repo: $repo, mode: $mode,
     pr: (if $pr == "" then null else ($pr | tonumber) end),
     brief: (if $brief == "" then null else ($brief | sub(".*/"; "")) end),
     head: (if $head == "-" then null else $head end),
     configured: $configured, cast: $cast, approve: $approve, reject: $reject, errors: $errors,
     json: $json, copy: $copy}' 2>/dev/null)" || ! append_record "$row"; then
    reason "不成立を決定者に渡した記録を ${ledger} に書けなかった(id=${id} の行は無い)。結果は変わらない"
    return 0
  fi
  reason "不成立を決定者に渡した記録: id=${id}(記録は ${ledger}。決定者の答えは quorum_answer.sh ${id} <proceed|rework|rereview> で足す)"
}

# recall_handoff: for a reused no_quorum, names the ID of the line that the
# call which saved the JSON wrote. It never writes: when that call could not
# write its line, a reason: line says that there is no ID.
# recall_handoff: 再利用した no_quorum について、JSON を保存した呼び出しが書いた
# 行の ID を出す。書くことは無い。その呼び出しが行を書けていなかったときは、ID
# が無いことを reason: の行に出す。
recall_handoff() {
  local id
  if ! id="$(handoff_id "$json_out")"; then
    reason "不成立を決定者に渡した記録の ID を求められない(${json_out} から ID を作れない。sha256sum が無いか、失敗した)"
    return 0
  fi
  # Every line is parsed by itself, so that a broken line hides only itself
  # 1 行ずつ読むので、壊れた行が隠すのはその行だけである
  if [ -r "$ledger" ] && jq -e -n -R --arg id "$id" '
    [inputs | (fromjson? // empty) | select(type == "object" and .kind == "handed" and .id == $id)]
    | length > 0' "$ledger" >/dev/null 2>&1; then
    reason "不成立を決定者に渡した記録(前の呼び出しが書いた行): id=${id}(記録は ${ledger}。決定者の答えは quorum_answer.sh ${id} <proceed|rework|rereview> で足す)"
  else
    reason "不成立を決定者に渡した記録に、この審査の行(id=${id})が無い(前の呼び出しが ${ledger} に書けなかった)。補って書かないので、この審査には答えを足せない"
  fi
}

# judge: finishes with the result that the review itself reported. Whether the
# quorum was met is read from quorum_met, never decided from the counts.
# judge: review が自分で返した結果で終わる。合議が成立したかどうかは quorum_met
# から読み、票の数からは決めない。
judge() {
  if [ "$quorum_met_flag" != true ]; then
    reason "copilot-quorum が、投じられた票が定足数に満たないと返した(quorum_met が false)。投じられた票は ${cast}、設定した票の数は ${configured}、数えなかった票は ${errors}"
    if [ "$cached" = 1 ]; then
      recall_handoff
      reason "同じ審査をやり直すときは、json= のファイルを別の名前に変えるか消してから呼び直す(--retry は、保存した JSON が在るあいだは審査を呼ばない)"
    else
      hand_over
    fi
    finish no_quorum
  fi
  if [ "$approved_flag" = true ]; then
    finish approved
  fi
  finish rejected
}

# 7. The head commit of the PR / PR の先頭のコミット
# head_of_pr: prints the head commit, or leaves the reason in $work/gh.err
# head_of_pr: 先頭のコミットを出す。失敗の理由は $work/gh.err に残す
head_of_pr() {
  local out
  out="$(timeout -k "$gh_grace" "$gh_timeout" gh pr view "$pr" --json headRefOid --jq .headRefOid 2>"$work/gh.err")" || return 1
  if ! [[ "$out" =~ ^[0-9a-f]{40,64}$ ]]; then
    echo 'headRefOid がコミットの形でない' >"$work/gh.err"
    return 1
  fi
  printf '%s' "$out"
}

# 8. Lock, then the head commit, then reuse / 排他、先頭のコミット、再利用の順
# One lock per PR, so that calls for other PRs of the same repository do not
# wait for each other. A plan takes no lock, which also keeps lock files out of
# the directory the plan's JSON goes to.
# 排他は PR ごとに 1 つ。同じリポジトリのほかの PR の呼び出しを待たせない。
# 計画は排他を掛けない。計画の JSON を置くディレクトリに lock のファイルを
# 残さないためでもある。
lock_fd=''
before=''
if [ "$mode" = pr ]; then
  lock="$place/quorum-pr${pr}.lock"
  if ! : 2>/dev/null >>"$lock"; then
    reason "排他のファイル ${lock} を作れない"
    finish unavailable
  fi
  exec {lock_fd}>>"$lock"
  # The wait ends early enough to still read the head and reuse a saved JSON
  # before the deadline. flock reads a wait of 0 as "do not wait".
  # 待ちは、締切までに先頭のコミットを読んで、保存した JSON を再利用できる
  # ところで打ち切る。flock は、待ちが 0 なら待たずに試す。
  lock_wait=$((deadline - SECONDS - head_budget - save_margin))
  [ "$lock_wait" -ge 0 ] || lock_wait=0
  [ "$lock_wait" -le "$lock_timeout" ] || lock_wait="$lock_timeout"
  if ! flock -w "$lock_wait" "$lock_fd"; then
    reason "PR ${pr} の排他(flock)を ${lock_wait} 秒待っても取れなかった"
    finish unavailable
  fi
  # The head is read under the lock, and the names of the JSON and of the
  # marker are made from it. Read before the lock, the value would be stale
  # after a push made during the wait: the files of the commit before it would
  # be reused, or the review of the new diff would be compared with the old
  # head and dropped.
  # 先頭のコミットは排他を取った後に読み、JSON と印の名前はその値から作る。
  # 排他の前に読むと、待つあいだの push で値が古くなる。前のコミットのファイル
  # を再利用するか、新しい差分の審査を古い先頭と比べて捨てることになる。
  if ! before="$(head_of_pr)"; then
    reason "gh pr view ${pr} が失敗した: $(last_line "$work/gh.err")"
    finish unavailable
  fi
  head_sha="$before"
  target="$place/quorum-pr${pr}-${before}.json"
  marker="$target.failed"
fi

if [ -e "$target" ]; then
  why="$(shape_problem "$target")"
  if [ -z "$why" ] && ! tally "$target"; then
    why='票を数えられない'
  fi
  if [ -z "$why" ]; then
    cached=1
    json_out="$target"
    judge
  fi
  reason "在ったファイル ${target} は再利用しない: ${why}"
fi

if [ -n "$marker" ] && [ -e "$marker" ]; then
  if [ "$retry" = 1 ]; then
    # A marker that cannot be removed (a directory, or a place that cannot be
    # written) is a problem of the place, not of the arguments: it is reported
    # as unavailable with the reason, not as exit code 2 without a result line.
    # 消せない印(ディレクトリになっている、置き場に書けない)は、引数の誤りでは
    # なく置き場の問題である。結果の行の無い終了ではなく、理由を付けた
    # unavailable で返す。
    if ! rm -f -- "$marker" 2>/dev/null; then
      reason "失敗の印 ${marker} を消せない(ディレクトリになっているか、置き場に書けない)。印を手で消してから呼び直す"
      finish unavailable
    fi
  else
    cached=1
    reason "前の呼び出しが失敗している: $(last_line "$marker")"
    reason '呼び直すときは --retry を付ける'
    finish unavailable
  fi
fi

# 9. The review / 審査
need copilot-quorum

# failed <text>: a started review left no usable JSON
# failed <text>: 始めた審査から、使える JSON が残らなかった
failed() {
  reason "$1"
  if [ -n "$marker" ]; then
    printf '%s\n' "${reasons[-1]}" >"$marker" 2>/dev/null || reason "失敗の印 ${marker} を書けなかった"
  fi
  finish unavailable
}

# A review that could not end before the deadline is not started. Stopped from
# outside, it would leave neither a JSON nor a marker, and the next call would
# pay for the same review again. Nothing was paid here, so no marker is left.
# 締切までに終われない審査は始めない。外から止められた審査は JSON も印も残さず、
# 次の呼び出しが同じ審査の費用をもう一度払うためである。ここでは費用を払って
# いないので、印は残さない。
left=$((deadline - SECONDS))
if [ "$left" -lt "$review_budget" ]; then
  reason "全体の締切 ${deadline} 秒までの残りは ${left} 秒で、審査とその後始末に要る ${review_budget} 秒に足りないので、審査を始めなかった(呼び直すと審査する)"
  finish unavailable
fi

# The review does not inherit the lock: a process it leaves behind must not
# keep the PR locked.
# review には排他を渡さない。review が残したプロセスが、PR の排他を握り続け
# ないようにする。
code=0
if [ "$mode" = pr ]; then
  timeout -k "$review_grace" "$review_timeout" copilot-quorum review --pr "$pr" --output json \
    </dev/null >"$work/out" 2>"$work/err" {lock_fd}>&- || code=$?
else
  timeout -k "$review_grace" "$review_timeout" copilot-quorum review --focus "$plan_focus" --output json \
    <"$plan" >"$work/out" 2>"$work/err" || code=$?
fi
review_exit="$code"

case "$code" in
  0 | 1 | 2) ;;
  124 | 137)
    failed "copilot-quorum review が ${review_timeout} 秒で終わらなかった(時間切れ)"
    ;;
  *)
    failed "copilot-quorum review が想定外の終了コード ${code} で終わった: $(last_line "$work/err")"
    ;;
esac

# Exit code 2 is what the review returns both when it could not run (no diff,
# for example) and when the quorum was not met. Only stdout tells the two
# apart: a quorum that was not met leaves a usable JSON with quorum_met false.
# 終了コード 2 は、review が動けなかったとき(差分を取れない、など)と、定足数に
# 満たなかったときの両方で返る。2 つを見分けるのは stdout だけである。定足数に
# 満たなかった回は、quorum_met が false の使える JSON を残す。
why="$(shape_problem "$work/out")"
if [ "$code" = 2 ]; then
  [ -z "$why" ] || failed "copilot-quorum review が実行の失敗(終了コード 2)で終わった: $(last_line "$work/err")"
else
  [ -z "$why" ] || failed "copilot-quorum review の stdout を結果として読めない: ${why}"
fi

if [ "$mode" = pr ]; then
  if ! after="$(head_of_pr)"; then
    failed "審査の後の gh pr view ${pr} が失敗した: $(last_line "$work/gh.err")"
  fi
  if [ "$after" != "$before" ]; then
    head_sha="$after"
    reason "審査の間に、PR の先頭のコミットが ${before} から ${after} に動いた"
    finish head_changed
  fi
fi

tally "$work/out" || failed 'copilot-quorum review の結果から票を数えられない'
# The exit code and quorum_met must agree: 0 and 1 are the outcomes of a
# quorum that was met, 2 with a JSON is the one that was not. A pair that
# contradicts itself is not a result.
# 終了コードと quorum_met は合っていなければならない。0 と 1 は成立した合議の
# 結果で、JSON を伴う 2 は不成立である。食い違う組は、結果として扱わない。
if [ "$code" = 2 ] && [ "$quorum_met_flag" != false ]; then
  failed "copilot-quorum review が終了コード 2 で終わったが、stdout の JSON の quorum_met が false でない(${quorum_met_flag})。実行の失敗か不成立かを決められない: $(last_line "$work/err")"
fi
if [ "$code" != 2 ] && [ "$quorum_met_flag" != true ]; then
  failed "review の終了コード(${code})と JSON の quorum_met(${quorum_met_flag})が合わない(定足数に満たない回の終了コードは 2 である)"
fi
if { [ "$code" = 0 ] && [ "$approved_flag" != true ]; } || { [ "$code" = 1 ] && [ "$approved_flag" != false ]; }; then
  reason "review の終了コード(${code})と JSON の approved(${approved_flag})が食い違う。結果は JSON の approved に従った"
fi

# 10. Save / 保存
# Written next to the final name first, then renamed, so that a reader never
# sees a half-written file. / 最後の名前の隣に書いてから名前を変えるので、
# 読む側が書きかけのファイルを見ることは無い。
# A directory at the final name is a failure too: mv would move the file into
# it and report success. / 最後の名前がディレクトリのときも失敗にする。mv は
# ファイルをその中に入れて、成功を返すためである。
if tmp_json="$(mktemp "$place/.quorum_review.XXXXXX" 2>/dev/null)" \
  && cp -- "$work/out" "$tmp_json" 2>/dev/null \
  && [ ! -d "$target" ] \
  && mv -f -- "$tmp_json" "$target" 2>/dev/null; then
  tmp_json=''
  json_out="$target"
  [ -z "$marker" ] || rm -f -- "$marker" 2>/dev/null || true
else
  # Without the JSON nobody can read why the models voted as they did, so the
  # votes are not passed on as a result. The marker keeps the next gate check
  # from paying for the same review again.
  # JSON が無いと、票の理由も統合の結論も読めないので、票を結果として返さない。
  # 印は、次の関所の取り直しが同じ審査の費用をもう一度払わないために残す。
  failed "結果を ${target} に保存できなかった(票の数と votes: の行は読めた票だが、JSON が無いので票の理由と統合の結論は読めない)"
fi
judge
