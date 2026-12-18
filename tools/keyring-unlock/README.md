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
| 1 | 鍵束はロックされている(`--check`)、または解除できなかった(パスワードが違う可能性がある) |
| 2 | 使い方の誤り、セッションバスにつながらない、返事を読めない |
| 3 | 内部の口 `org.gnome.keyring.InternalUnsupportedGuiltRiddenInterface.UnlockWithMasterPassword` が無い |

パスワードは `/dev/tty` から読む。標準入力・引数・環境変数からは読まない。そのため、パスワードがシェルの履歴とプロセスの引数に残る形は無い。

## 呼び出しの形と、常駐を落とさないための決まり

本体は、1 本の接続の上で次の順に呼ぶ。`OpenSession` で開いたセッションは接続に結び付くので、`busctl` を 2 回に分けて呼ぶ形では解除できない。

1. `org.freedesktop.DBus.Properties.Get("org.freedesktop.Secret.Collection", "Locked")`(`/org/freedesktop/secrets/collection/login`)。`false` ならここで終わる。
2. `org.freedesktop.DBus.Introspectable.Introspect`(`/org/freedesktop/secrets`)。内部の口が無ければ、パスワードを聞かずに終了コード 3 で終わる。
3. 端末からパスワードを読む。返事を待つ要求が 1 つも無いところで読むので、入力中に Ctrl-C で止めても、要求を出したまま切断することにはならない。
4. `org.freedesktop.Secret.Service.OpenSession("plain", "")`。
5. `UnlockWithMasterPassword("/org/freedesktop/secrets/collection/login", (セッション, 空のバイト列, パスワード, "text/plain"))`。引数のシグネチャは `o(oayays)` である。
6. 1 と同じ `Get` で、解除の後の `Locked` を読む。

鍵束の常駐には、プロパティの読み出しの途中で落ちる既知の不具合が上流に報告されている([#203](https://gitlab.gnome.org/GNOME/gnome-keyring/-/work_items/203): 返事の前に呼び出し元が切断すると落ちる。[#206](https://gitlab.gnome.org/GNOME/gnome-keyring/-/work_items/206): 新しい接続の最初の呼び出しが、呼び出し元の登録と競合すると落ちる)。本体は、これらの道を踏む回数を減らすため、次の 3 つを守る。

- 1 回の起動で、接続は 1 本だけ使う。
- 要求に時間切れを付けない。返事が 10 秒来なければ、stderr に警告を 1 回出し、返事を待ち続ける。最後の返事を受け取ってから接続を閉じる。
- 呼び出しをループで繰り返さない。

呼ぶ側も、`keyring-unlock --check` を短い間隔で繰り返し呼ばないこと、外側を `timeout` で包まないことを守る。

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

偽の相手は `UnlockWithMasterPassword` の引数を、型を決めて(`o` と `(oayays)`)読む。引数の形が違えば、テストが落ちる。

`nix build .#keyring-unlock` と `mise run nix:check` は、同じテストを Nix のサンドボックスの中で走らせる(`checks.keyring-unlock`)。

## 実機での確かめ方(決定者が配備の後に行う)

ロックされた鍵束を本物の常駐で解除する道は、偽の相手でしか確かめていない。決定者は、`mise run nix:switch` の後に次の順で確かめる。

1. `keyring-unlock --check; echo $status` を 1 回流す。解除済みなら「解除済み」と `0` が出る。
2. 鍵束がロックされたとき(常駐が落ちて起動し直した後など)に、`keyring-unlock --check; echo $status` を 1 回流す。「ロックされている」と `1` が出る。
3. `keyring-unlock` を流し、パスワードを打つ。画面に文字が出ないこと、「Locked(解除の前): true」と「Locked(解除の後): false」と「解除した」が出ること、終了コードが `0` であることを見る。
4. `gh auth status` が固まらずに返ることを見る。
5. `history search keyring` に、パスワードが残っていないことを見る。
