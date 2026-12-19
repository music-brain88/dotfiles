# keyring-unlock

`keyring-unlock-dbus` は、gnome-keyring の `login` の鍵束を、画面の入力の窓(`Gcr-prompter`)を使わずに端末から解除する本体である(Issue #966)。利用者は、fish の関数 `keyring-unlock`(`.config/fish/functions/keyring-unlock.fish`)から呼ぶ。SSH で遠隔から入っていて画面の窓に触れないときにも、鍵束を解除できる。

`gpg-unlock` は GPG の鍵のキャッシュを温める関数で、鍵束は解除しない。GPG の鍵と鍵束は別のものである。

## 使い方

| コマンド | 振る舞い |
|---|---|
| `keyring-unlock` | `Locked` を読む。解除済みなら、何も聞かずに「解除済み」と出して終わる。ロックされていれば、内部の口が在るかを確かめてから、端末からパスワードを読み(エコーなし)、解除の前と後の `Locked` を出す |
| `keyring-unlock --check` | パスワードを聞かずに `Locked` を読む。ロックされていれば終了コード 1 で終わる |

| 終了コード | 意味 |
|---|---|
| 0 | 鍵束は解除されている(初めから、または今の解除で) |
| 1 | 鍵束がロックされたまま(`--check` で読んだ値、または解除の後に読んだ `Locked` が true)。常駐がエラーの返事を返したときだけ、パスワードの違いを疑う文を出す。返事を読めなかったときは、その理由を出す |
| 2 | 使い方の誤り、セッションバスにつながらない、`Locked` の返事を読めない、`OpenSession` に失敗した(この場合は解除の呼び出しを送らない)、端末(`/dev/tty`)を開けない、core dump の対象から外せない、改行の前に入力が終わった(EOF)、返事を待つ間かパスワードの入力中に SIGHUP か SIGTERM を受け取った(入力中なら、端末のエコーを元に戻し、解除の呼び出しを送らない) |
| 3 | 内部の口 `org.gnome.keyring.InternalUnsupportedGuiltRiddenInterface.UnlockWithMasterPassword` が無い(`Introspect` に載っていない、または解除の呼び出しに `UnknownMethod` などが返った) |
| 130 | パスワードの入力中に Ctrl-C(SIGINT)で止めた。端末のエコーは元に戻り、解除の呼び出しは送らない |
| 131 | パスワードの入力中に Ctrl-\(SIGQUIT)で止めた。端末のエコーは元に戻り、解除の呼び出しは送らない |

パスワードは `/dev/tty` から読む。標準入力・引数・環境変数からは読まない。そのため、パスワードがシェルの履歴とプロセスの引数に残る形は無い。

## 呼び出しの形と、常駐を落とさないための決まり

本体は、1 本の接続の上で次の順に呼ぶ。`OpenSession` で開いたセッションは接続に結び付くので、`busctl` を 2 回に分けて呼ぶ形では解除できない。

1. `org.freedesktop.DBus.Properties.Get("org.freedesktop.Secret.Collection", "Locked")`(`/org/freedesktop/secrets/collection/login`)。`false` ならここで終わる。
2. `org.freedesktop.DBus.Introspectable.Introspect`(`/org/freedesktop/secrets`)。内部の口が無ければ、パスワードを聞かずに終了コード 3 で終わる。
3. 端末からパスワードを読む。返事を待つ要求が 1 つも無いところで読むので、入力中に Ctrl-C で止めても、要求を出したまま切断することにはならない。案内は、エコーを止めてから出す。入力のあいだのシグナルの扱いは、下の「入力のあいだに扱うシグナル」に書く。
4. `org.freedesktop.Secret.Service.OpenSession("plain", "")`。失敗したら、5 と 6 を送らずに終了コード 2 で終わる。
5. `UnlockWithMasterPassword("/org/freedesktop/secrets/collection/login", (セッション, 空のバイト列, パスワード, "text/plain"))`。引数のシグネチャは `o(oayays)` である。
6. 1 と同じ `Get` で、解除の後の `Locked` を読む。成否はこの値だけで決める。5 がエラーを返しても、値が `false` なら、本体は「解除した」と出して終了コード 0 で終わり、エラーは stderr に警告として 1 行出す(利用者が同じ時に画面の窓で解除した場合がこれに当たる)。

`OpenSession("plain", "")` を使うので、パスワードはセッションバスの上を平文で流れる。同じユーザーのプロセスはバスを覗けるが、同じユーザーのプロセスは端末への入力も読めるので、この道具が足す危険は小さいという前提に立つ。暗号化した受け渡し(`dh-ietf1024-sha256-aes128-cbc-pkcs7`)を使わないのは、内部の口 `UnlockWithMasterPassword` が通った形が、2026-12-18 の実機と 2026-12-19 の隔離した常駐での確認のどちらも `plain` のセッションだったからである。暗号化のセッションでこの口が通るかは、確かめていない。

鍵束の常駐には、上流に報告された既知の不具合が 2 つある。[#203](https://gitlab.gnome.org/GNOME/gnome-keyring/-/work_items/203) では、プロパティの取得の要求を出した呼び出し元が返事の前に切断すると、常駐が落ちる。[#206](https://gitlab.gnome.org/GNOME/gnome-keyring/-/work_items/206) では、新しい接続の最初の呼び出しが呼び出し元の登録より先に処理されると、常駐が `OpenSession` の中で落ちる。本体は、これらの道を踏む回数を減らすため、次の 4 つを守る。

- 1 回の起動で、接続は 1 本だけ使う。
- 要求に時間切れを付けない。返事が 10 秒来なければ、stderr に警告を 1 回出し、返事を待ち続ける。最後の返事を受け取ってから接続を閉じる。
- 要求を送ってから返事を受け取るまでの間だけ、SIGHUP(SSH の切断)と SIGTERM を `pthread_sigmask` で止める。その間に届いたら、本体は返事を受け取ってから、次の要求を送らずに接続を閉じ、終了コード 2 で終わる。SIGINT(Ctrl-C)は止めないので、Ctrl-C では止まるが、返事の前に止めると常駐を落としうる。パスワードの入力の間の扱いは、次の節に書く。
- 呼び出しをループで繰り返さない。

呼ぶ側も、`keyring-unlock --check` を短い間隔で繰り返し呼ばないこと、外側を `timeout` で包まないことを守る。

この道具は、起動の直後に自分を core dump の対象から外す(`prctl(PR_SET_DUMPABLE, 0)`)。そのため、落ちても、メモリの中のパスワードはファイルに残らない。外せなかったときは、パスワードを読まずに終了コード 2 で終わる。

### 入力のあいだに扱うシグナル

パスワードの入力のあいだ(端末の設定を変えてから、戻し終えるまで)は、本体は次の 5 つのシグナルを扱う。

| シグナル | 届く場面 | 入力のあいだの扱い | 終了コード |
|---|---|---|---|
| SIGINT | Ctrl-C | 中断する | 130 |
| SIGQUIT | Ctrl-\、`kill -QUIT` | 中断する。core dump は残さない | 131 |
| SIGHUP | 回線の切断 | 中断する | 2 |
| SIGTERM | 終了の要求 | 中断する | 2 |
| SIGTSTP | Ctrl-Z | 無視する。入力のあいだは一時停止しない | — |

中断では、本体は読んだ分を消し、端末に残った未読の入力を捨て、端末の設定とシグナルの扱いを元に戻して、D-Bus の呼び出しを送らずに終わる。未読の入力を捨てるのは、打ちかけのパスワードをシェルに渡さないためである。EOF や読み取りのエラーで終わるときも、同じように捨てる。1 行を読み終えた後の先打ちは残す。中断のシグナルは `pthread_sigmask` で止めておき、入力を待つ `ppoll` の中でだけ受けるので、取りこぼさない。

この表の外のシグナルは扱わない。

- SIGKILL と SIGSTOP は、プロセスが受け止められない。この 2 つで止まると、エコーが止まったままになり、打ちかけの入力が端末に残りうる。そのときは、入力行を消して(Ctrl-U)、`stty sane` で端末を戻す。
- 表に無いシグナル(SIGUSR1 など)は、誰かが意図して送らないと届かない。この道具は扱わない。届いたときに起きることは、SIGKILL の場合と同じである。

### 時間切れ: dbus クレートを選んだ根拠

`dbus` クレート 0.9.12(libdbus の束ね)の、次の 2 つの関数だけで要求と待ちを組む。

- `dbus::channel::Channel::send`(`src/channel/ffichannel.rs:216`)は、`dbus_connection_send` を呼んで通番を返すだけである。返事の追跡も時間切れも持たない。
- `dbus::channel::Channel::blocking_pop_message(timeout)`(`src/channel/ffichannel.rs:286`)は、`dbus_connection_read_write` で受信を最大 `timeout` だけ待ち、届いた分を返す。時間が来ても要求を取り消さず、接続も閉じない。本体はこれを 10 秒(警告の後は 60 秒)ずつ繰り返し、自分の通番への返事が届くまで待つ。

同じクレートの `Channel::send_with_reply_and_block`(`src/channel/ffichannel.rs:231`)と `blocking::Proxy` は、時間切れが来ると呼び出しを諦める(`dbus_connection_send_with_reply_and_block`)ので使わない。`zbus` 4.4 は直接の依存が(任意のものを含めて)28 あり、`dbus` クレートは直接の依存が 1 つ(`libdbus-sys`)、`Cargo.lock` の全体で 6 パッケージなので、`dbus` クレートを選んだ。警告のために別のスレッドや async は使わない。

## テスト

```bash
cargo test
```

`tests/fake_service.rs` は、一時ディレクトリの専用の設定で `dbus-daemon` を起動し、偽の Secret Service を立てる。設定にサービスの自動起動を書かないので、本物の鍵束の常駐は起動されない。接続はそのバスのアドレスにだけ張り、本体のバイナリを起動するときも `DBUS_SESSION_BUS_ADDRESS` と `XDG_RUNTIME_DIR` をテストのバスに向ける。生きているセッションバスと鍵束には触らない。パスワードは意味の無いダミーである。

案内の前にエコーが止まることと、入力中の Ctrl-C でエコーが戻ることは、テストが自分で開いた擬似端末を本体の制御端末にして確かめる。テストを流している端末には触らない。中断のシグナルを取りこぼさないことは、端末の代わりのソケットと本物のシグナルを使う単体のテスト(`src/tty.rs`)で確かめる。

偽の相手は `UnlockWithMasterPassword` の引数を、型を決めて(`o` と `(oayays)`)読む。引数の形が違えば、テストが落ちる。

`nix build .#keyring-unlock` と `mise run nix:check` は、同じテストを Nix のサンドボックスの中で走らせる(`checks.keyring-unlock`)。

## 実機での確かめ方(決定者が配備の後に行う)

ロックされた鍵束を本物の常駐で解除する道は、偽の相手でしか確かめていない。決定者は、`mise run nix:switch` の後に次の順で確かめる。

1. `keyring-unlock --check; echo $status` を 1 回流す。解除済みなら「解除済み」と `0` が出る。
2. 鍵束がロックされたとき(常駐が落ちて起動し直した後など)に、`keyring-unlock --check; echo $status` を 1 回流す。「ロックされている」と `1` が出る。
3. 鍵束がロックされているときに、`keyring-unlock` を流し、パスワードを途中まで打って Ctrl-C を押す。続けて `echo $status` で `130` が出ることと、その後に打った文字が画面に出ることを見る。
4. `keyring-unlock` を流し、パスワードを打つ。画面に文字が出ないこと、「Locked(解除の前): true」と「Locked(解除の後): false」と「解除した」が出ること、終了コードが `0` であることを見る。
5. `gh auth status` が固まらずに返ることを見る。
6. `history search keyring` に、パスワードが残っていないことを見る。
