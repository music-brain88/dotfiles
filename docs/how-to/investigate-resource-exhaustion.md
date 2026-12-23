# 機械が固まった原因を、資源の記録から調べる

この文書は、機械が固まって再起動した後に原因を調べる手順を説明する。調べる人は、RAM と GPU のメモリ (VRAM) のどちらが足りなくなったかと、どのプロセスが使っていたかを、記録から読む。native の機械では、user service の `resource-recorder` が資源の使用量を journal に記録している (Issue #985)。定義は `nix/modules/resource-recorder.nix`、本体は `tools/resource_recorder/resource_recorder.py` にある。

## 記録を読む

調べる人は、再起動の後に、前回の起動の記録を次のコマンドで時刻の順に読む。`-b -1` が前回の起動を指す。今の起動の記録を読むときは `-b -1` を外す。

```bash
journalctl --user -t resource-recorder -b -1 -o json --no-pager | jq -r '
  (.__REALTIME_TIMESTAMP | tonumber / 1000000 | localtime | strftime("%Y-%m-%d %H:%M:%S")) as $t
  | (.MESSAGE | fromjson) as $m
  | [$t, $m.mode, ($m.why // [] | join("+")), "ram=\($m.ram.used_pct)%",
     "vram=\([$m.gpu[]? | "\(.idx):\(.used_pct)%"] | join(",") | if . == "" then "-" else . end)",
     "psi=\($m.psi.some10 // "-")"] | @tsv'
```

`vram` の欄は、GPU ごとに `番号:使用率` を並べる。GPU が無い機械では `-` になる。この出力で、どの値が先に上がったかが分かる。次に、その時刻の内訳を読む。`--since` と `--until` には、上の出力で見つけた時刻を、記録の日付を付けて入れる。`journalctl` は、日付の無い時刻を今日の時刻として読む。`-b -1` を付けても、この読み方は変わらない。

```bash
journalctl --user -t resource-recorder -b -1 --since "2026-12-23 18:35" --until "2026-12-23 18:40" -o cat --no-pager | jq '
  {vram: [.gpu[]?.procs[] | "\(.mb)MiB \(.name) (\(.unit))"],
   cgroup: [.cg[] | "\(.anon_mb + .shmem_mb)MiB \(.name)"],
   proc: [.procs[] | "\(.rss_mb)MiB \(.comm) (\(.unit))"]}'
```

閾値を超えた記録だけを読むときは、`-p warning` を足す。記録する道具は、閾値を超えた記録を warning の優先度で書く。

## 記録の中身

記録は 1 回が JSON の 1 行である。

| キー | 中身 |
|---|---|
| `ram` | RAM の合計 (`total_mb`)、使える量 (`avail_mb`)、使用率 (`used_pct`)。使用率は `MemAvailable` から数える |
| `psi` | メモリの PSI の、直近 10 秒の値 (`some10`、`full10`)。プロセスがメモリを待って止まっていた時間の割合である |
| `gpu` | GPU ごとの VRAM の合計・空き・使用率と、プロセスごとの VRAM (`procs`)。NVIDIA の GPU が無い機械では、このキーが無い |
| `cg` | cgroup ごとの RAM の上位。system のサービス、ログインのセッション、user manager の下のアプリが対象である |
| `procs` | プロセスごとの RSS の上位 |
| `mode` と `why` | 記録の間隔の種類 (`normal` か `fast`) と、超えた閾値の名前 (`ram`・`psi`・`vram`) |
| `err` | 取れなかった値の名前。その回は、残りの値だけが記録されている |

値を読むときは、次の 3 点に注意する。

- VRAM の使用率は、合計から空きを引いて数えている。`nvidia-smi` の `used` はドライバが予約した分を含まないので、`used` から数えた割合よりも高く出る。
- `cg` は、`anon_mb` と `shmem_mb` の合計が多い順に並ぶ。`cur_mb` はページキャッシュを含む。キャッシュは追い出せるので、`cur_mb` が大きいだけの cgroup は原因ではない。
- `unit` は、プロセスが属する cgroup の名前である。Docker のコンテナは `docker:<コンテナの名前>` と記録される。プロセスのコマンドラインは、引数に秘密が入ることがあるので記録していない。

## 間隔と閾値

記録する道具は、ふだんは 60 秒ごとに記録する。次の表の閾値のどれかを超えている間と、下回ってから 60 秒の間は、5 秒ごとに記録する。

| 値 | 閾値 |
|---|---|
| RAM の使用率 | 90% |
| VRAM の使用率 | 97% |
| メモリの PSI (`some10`) | 10 |

値を変えるときは、`nix/modules/resource-recorder.nix` の `ExecStart` に引数を足す。引数の一覧は、`python3 tools/resource_recorder/resource_recorder.py --help` が出す。

## 記録が残らない場合

- メモリが足りなくなって機械が固まっている間は、記録する道具も止まることがある。その場合も、固まる直前までの推移は残る。
- journald は、warning 以下の優先度の記録を、既定では 5 分ごとにディスクへ同期する。電源を切って機械を止めると、最後の最大 5 分の記録を失うことがある。再起動の操作ができた場合は、記録は残る。
