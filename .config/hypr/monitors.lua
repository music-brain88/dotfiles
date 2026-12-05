------------------
---- MONITORS ----
------------------
-- モニターの配置、モニターの構成に合わせたワークスペースの割り当て、ノート PC のフタに合わせた内蔵画面の有効・無効(#836)。
-- 配置と役割は、機械ローカルのプロファイルから読む(#848, #849)。プロファイルの読み書きと役割の決め方は
-- monitor_profiles.lua にあり(hl に触らないので素の lua でテストできる)、このファイルは hl との糊だけを持つ。
-- Monitor layout, workspace assignment, and enabling/disabling the laptop's internal panel with its lid (#836).
-- Layout and roles come from a machine-local profile (#848, #849). Reading/writing profiles and deciding roles
-- live in monitor_profiles.lua (no hl there, so plain lua can test it); this file only holds the glue to hl.
-- See https://wiki.hypr.land/configuring/core/monitors/

local plugins = require("plugins")
local monitor_profiles = require("monitor_profiles")

local M = {}

-- 既定のルール: 個別のルールが無い出力は、推奨の解像度で自動配置する。
-- Default rule: outputs without a rule of their own use the preferred mode and automatic placement.
hl.monitor(monitor_profiles.default_rule(""))


------------------------------------------
---- プロファイル / monitor profiles ----
------------------------------------------
-- 机の上の並びは機械と場所ごとに違うので、リポジトリには書かず、機械ローカルのプロファイルに保存する。
-- 保存先は $XDG_STATE_HOME/hypr/monitor_profiles.lua(XDG_STATE_HOME が無ければ ~/.local/state/hypr/)。
-- 並びを変えるときは、wdisplays(Super + Ctrl + M)でライブの配置を動かし、保存のキー(Super + Ctrl + Shift + M)で
-- いまの組のエントリを書く。wdisplays はライブの状態を変えるだけで、ファイルは書かない。
-- つないでいる組が保存済みの組と完全に一致すると、各モニターにその行の配置を当てる。保存していない組と、
-- プロファイルを保存していない機械(デスクトップ機など)では、上の既定のルールのまま自動で配置する。
-- The desk layout differs per machine and place, so it is not written in the repository but saved to a
-- machine-local profile: $XDG_STATE_HOME/hypr/monitor_profiles.lua (~/.local/state/hypr/ without XDG_STATE_HOME).
-- To change it, move the live layout with wdisplays (Super + Ctrl + M) and write the current set's entry with the
-- save key (Super + Ctrl + Shift + M); wdisplays only changes the live state and writes no file.
-- When the connected set matches a saved set exactly, each monitor gets its row's layout. Unsaved sets, and
-- machines without a profile (desktops etc.), keep the default rule above and are placed automatically.
--
-- 例: 外部モニター 2 枚を横に並べ、ノート PC の内蔵画面をその境目の真下に置いた組
-- Example: two external monitors side by side, the laptop's panel right below their seam
--
--   ┌────────────┐┌────────────────┐
--   │ 外部 B     ││ 外部 A (広い)  │   external B / external A (the wider one)
--   └────────────┘└────────────────┘
--           ┌────────────┐
--           │  内蔵画面  │             internal panel
--           └────────────┘
--
-- 行の position は、scale を掛けた後の論理ピクセルで書かれる。wdisplays で動かして保存すれば、自分で計算しなくてよい。
-- 出力はポート名(DP-3 など)ではなく description(シリアル込み)の desc: で指すので、挿すポートが変わっても崩れない。
-- A row's position is in logical pixels after scale; arranging with wdisplays and saving means no arithmetic by hand.
-- Outputs are addressed by desc: with the description (serial included), not by port name (DP-3 etc.),
-- so the layout survives a port change.

local PROFILE_PATH = monitor_profiles.profile_path(os.getenv)

-- いま当てているエントリ(一致が無ければ nil)と、それを決めたときのモニターの一覧。役割とフタの処理もこれを読む。
-- The entry in effect (nil without a match) and the monitor list it was chosen from; roles and the lid read these.
local current = { entry = nil, monitors = {} }

-- プロファイルの行から宣言した output の文字列。組が変わったら、新しい組に無いものを既定のルールで宣言し直す。
-- Output strings declared from profile rows; when the set changes, those absent from the new set get the default rule.
local profile_outputs = {}

-- 壊れたファイルの通知を、設定の読み込み 1 回につき 1 回だけ出すための印。設定を読み直すと Lua の状態ごと作り直される。
-- Makes the broken-file notification show once per config load; a reload rebuilds the whole Lua state.
local broken_notified = false

-- Hyprland の通知を出す。通知が作れなくても設定の読み込みを止めないよう pcall で包む。
-- Shows a Hyprland notification, wrapped in pcall so a failure never stops the config from loading.
local function notify(text, icon, timeout)
  pcall(hl.notification.create, { text = text, timeout = timeout or 8000, icon = icon })
end

-- つないでいるモニターの一覧を素の表で返す。無効にした出力(フタを閉じた内蔵画面)も数えるので all = true を付ける。
-- removed には、monitor.removed で渡された出力名を渡す。外部モニターなら抜かれたものとして除き、
-- 内蔵画面ならルールで無効になったものとして残す(monitor_profiles.connected)。
-- Returns the connected monitors as plain tables; all = true also counts disabled outputs (the panel with the lid
-- closed). removed is the output name given by monitor.removed: an external one is dropped as unplugged, the
-- internal panel is kept as disabled by a rule (monitor_profiles.connected).
local function read_monitors(removed)
  local monitors = {}
  for _, monitor in ipairs(hl.get_monitors({ all = true })) do
    monitors[#monitors + 1] = monitor_profiles.snapshot(monitor)
  end
  return monitor_profiles.connected(monitors, removed)
end

-- プロファイルを読む。ファイルが無いのは正常で、通知せず空の表を返す。
-- 壊れているときは通知を 1 回だけ出し、空の表を返す(一致が無いので既定のルールで続く)。
-- Reads the profiles. A missing file is normal: no notification, an empty table.
-- A broken file shows one notification and also gives an empty table, so the default rule carries on.
local function load_profiles()
  local ok, profiles, reason = pcall(monitor_profiles.read_file, PROFILE_PATH)
  if ok and profiles ~= nil then
    return profiles
  end
  if not broken_notified then
    broken_notified = true
    notify("モニターのプロファイルが壊れているので、既定の配置で続ける / Monitor profiles are broken, using the default layout: "
      .. PROFILE_PATH .. ": " .. tostring(ok and reason or profiles), "warning", 15000)
  end
  return {}
end

-- つないでいる組に合わせて配置を当てる。設定の読み込み時とモニターの抜き差しのたびに、役割とフタの処理より先に呼ぶ。
-- 一致するエントリがあれば各モニターにその行を当てる。一致が無ければ当てない(一部だけ一致する組も同じ)。
-- Hyprland のモニターのルールは設定を読み直すまで残るので、前の組の行から宣言したルールは既定のルールで宣言し直す。
-- そうしないと、前の組の座標が残ったモニターが離れて配置され、一部一致を当てたのと同じことになる。
-- 同じ output の文字列で宣言するとルールは置き換わり、Hyprland は後から宣言したルールを優先する。
-- そのため、フタの処理(sync_internal_panel)はこの後に呼び、内蔵画面のルールを最後に宣言する。
-- hl.monitor は同じ output の既存のルールを写してから、渡した項目だけを更新する。ここで内蔵画面の行を宣言し直すときは
-- disabled を渡さないので、フタの処理が前に宣言した disabled = true が残る。フタを閉じたままの抜き差しでは、
-- 内蔵画面は無効のまま sync_internal_panel が disabled を宣言し直すので、望ましい。Hyprland がルールを当てるのは
-- 次のフレームなので、どちらにしても最後に宣言した値が効く。
-- Applies the layout for the connected set; called on config load and on every hotplug, before roles and the lid.
-- A matching entry gives each monitor its row; without a match nothing is applied (a partial match included).
-- Monitor rules last until the config is reloaded, so rules declared from the previous set's rows are declared
-- again with the default rule; otherwise their old coordinates would leave screens apart, as a partial match would.
-- Declaring the same output string replaces a rule and Hyprland prefers the rule declared last, so the lid handling
-- (sync_internal_panel) runs after this and declares the panel's rule last.
-- hl.monitor copies the existing rule of the same output and only updates the fields passed. Re-declaring the
-- panel's row here passes no disabled, so a disabled = true from the lid handling stays; on a hotplug with the lid
-- closed the panel simply stays disabled until sync_internal_panel states it again. Hyprland applies rules on the
-- next frame, so the value declared last wins either way.
local function apply_profile(removed)
  local monitors = read_monitors(removed)
  local entry = nil
  -- 起動直後の最初の読み込みではモニターがまだ 1 枚も無いので、ファイルを読まない(通知も出さない)
  -- On the very first load there are no monitors yet, so the file is not read (and nothing is notified)
  if #monitors > 0 then
    entry = monitor_profiles.find(load_profiles(), monitor_profiles.key(monitors))
  end

  local rules = entry and monitor_profiles.monitor_rules(entry) or {}
  local outputs = {}
  for _, rule in ipairs(rules) do
    outputs[rule.output] = true
  end
  for output in pairs(profile_outputs) do
    if not outputs[output] then
      hl.monitor(monitor_profiles.default_rule(output))
    end
  end
  for _, rule in ipairs(rules) do
    hl.monitor(rule)
  end

  profile_outputs = outputs
  current.entry = entry
  current.monitors = monitors
end

apply_profile()


------------------------------------------------
---- ワークスペースの割り当て / workspaces ----
------------------------------------------------
-- ワークスペースの住所は、モニターが何枚でも通し番号(ws1〜9)で言う。モニターは役割を持つ:
--   作業台 ws1〜3 (workbench): いちばん広い作業用の画面
--   詰め所 ws4〜6 (depot)    : 2 番目の画面
--   予備   ws7〜9 (spare)    : 外部モニターをつないでいる間の内蔵画面
-- 役割は、一致したプロファイルの各行の role に従う。role は保存時に自動で振る(外部モニターを広い順に作業台・詰め所、
-- 内蔵画面は外部モニターがあれば予備、無ければ作業台)。合わないときは、ファイルの role を書き換えて設定を読み直す。
-- 一致するプロファイルが無いときは、ノート PC 単体と同じく内蔵画面が作業台になり、ws1 から始まる。
-- このため、外部モニターを抜いて一致が外れると、ws1〜3 は中のウィンドウごと内蔵画面へ戻る。
-- 番号は変わらないので、つなぐ前後で「何番に何があるか」は同じになる。
-- persistent を付けた担当の 3 つは空でも存在し続ける。waybar は、Hyprland がそのモニターに置いたワークスペースを
-- 各モニターのバーに出すので、バーに見えている番号が、そのモニターへ飛ぶ(Super + 番号)、
-- ウィンドウを送る(Super + Shift + 番号)ときに押す番号になる。
-- 内蔵画面が無く、一致するプロファイルも無い機械(デスクトップ機)では、この節は何も起こさない。
-- Workspaces are addressed by one global number (ws1-9) however many monitors there are; monitors carry roles:
--   workbench ws1-3: the widest working screen
--   depot     ws4-6: the second screen
--   spares    ws7-9: the internal panel while an external monitor is connected
-- Roles follow the role field of each row of the matching profile. Roles are given on save (externals widest
-- first as workbench then depot; the panel is spares with an external monitor, else the workbench). If they do not
-- fit, edit role in the file and reload. Without a matching profile, the panel is the workbench as on a lone
-- laptop and starts on ws1, so unplugging an external monitor (and losing the match) brings ws1-3 back to the panel
-- with their windows. Numbers never change, so what lives where stays the same.
-- persistent keeps each monitor's three alive even when empty. waybar shows on each monitor's bar the workspaces
-- Hyprland put there, so the number you see is the number to press to go there (Super + number) or to send a
-- window there (Super + Shift + number).
-- On machines with no internal panel and no matching profile (desktops) this section does nothing.
-- See https://wiki.hypr.land/configuring/core/rules/workspace-rules/

-- 役割のワークスペースのルールを宣言する係。role_rules.assign(first, monitor, enabled) は、first から 3 つの
-- ワークスペースを monitor に割り当てる(enabled が false なら、宣言済みのルールを無効にする)。
-- 同じ番号のルールをもう一度宣言すると、Hyprland は項目を上書きし、ワークスペースをその場で動かす。
-- 番号ごとの handle を持ち、割り当て直してもルールの数が増えないようにしてある(monitor_profiles.workspace_rules)。
-- The declarer of the role workspace rules. role_rules.assign(first, monitor, enabled) gives monitor the three
-- workspaces from first (with enabled = false it disables the rules already declared). Declaring a rule for the
-- same number again overwrites its fields, and Hyprland moves the workspace at once. It keeps a handle per number,
-- so re-assigning never grows the rule list (monitor_profiles.workspace_rules).
local role_rules = monitor_profiles.workspace_rules(hl.workspace_rule)

-- 役割を、いまつないでいる組に合わせて割り当て直す。設定の読み込み時とモニターの抜き差しのたびに、apply_profile の後に呼ぶ。
-- 起動直後の最初の読み込みではモニターがまだ 1 枚も無いので何も割り当てず、モニターが現れた時点で
-- 下の monitor.added から割り当て直す。
-- 順序に意味がある: 作業台を先に動かすと、作業台のモニターが仮に表示していたワークスペースが別の役割へ移ったあと、
-- そのモニターには作業台(ws1〜3)だけが残り、そのどれかが表示される(monitor_profiles.ROLES の順)。
-- 一致が無く内蔵画面も無いとき(デスクトップ機)は、どの役割も割り当てない。前に宣言したルールがあれば無効にし、
-- 一度も宣言していなければ何も宣言しない。
-- 役割を持つモニターが無い役割は、ルールを無効にする。たとえばノート PC 単体のとき、予備(ws7〜9)は内蔵画面に
-- 割り当てない(内蔵画面は作業台なので、バーには 1 2 3 を出す)。割り当てたままだと、hyprtasking が俯瞰のマスを
-- ws7〜9 のために先に確保し、同じ画面にいる ws4〜6(詰め所)がマスからあふれて俯瞰に出なくなる。
-- Re-assigns the roles for the set connected right now; called on config load and on every hotplug, after
-- apply_profile. On the very first load there are no monitors yet, so nothing is assigned until monitor.added below.
-- Order matters: with the workbench moved first, once the workbench monitor's temporary workspace leaves for
-- another role, only the workbench (ws1-3) remains there and one of them is shown (the order of monitor_profiles.ROLES).
-- Without a match and without an internal panel (a desktop) no role is assigned: rules declared earlier are disabled,
-- and nothing is declared if none ever was.
-- A role held by no monitor has its rules disabled. On a lone laptop, for example, the spares (ws7-9) are not
-- assigned to the panel (it is the workbench; its bar shows 1 2 3). Left assigned, hyprtasking would reserve
-- overview slots for ws7-9 first, pushing ws4-6 (the depot), which then live on the same screen, out of the overview.
local function sync_workspace_roles()
  local assigned, enabled_count = monitor_profiles.resolve_roles(current.entry, current.monitors)
  for _, role in ipairs(monitor_profiles.ROLES) do
    local monitor = assigned and assigned[role]
    role_rules.assign(monitor_profiles.FIRST_WORKSPACE[role], monitor, monitor ~= nil)
  end

  -- 俯瞰(hyprtasking)のマスの数を、モニター 1 枚あたりのワークスペースの数に合わせる。
  -- 役割を持つ有効なモニターが 2 枚以上なら各モニターが 3 つずつ持つので 1 行 3 列、そうでなければ
  -- 作業台 ws1〜3 と詰め所 ws4〜6 が同じ画面に乗るので、plugins.lua の既定と同じ 3 行 2 列にする。
  -- Match the overview (hyprtasking) slot count to the workspaces per monitor: 1 row x 3 columns when at least two
  -- enabled monitors hold a role (three each), else the plugins.lua default of 3 rows x 2 columns, where the
  -- workbench ws1-3 and the depot ws4-6 share one screen.
  plugins.set_overview_grid(monitor_profiles.overview_grid(enabled_count))
end

sync_workspace_roles()


-------------------------------------
---- フタと内蔵画面 / lid & panel ----
-------------------------------------
-- 外部モニターをつないだままフタを閉じたら、内蔵画面を無効にする(クラムシェル運用)。
-- 無効にした画面のウィンドウとワークスペースは、Hyprland が残りのモニターへ移す。
-- 外部モニターが無いときは無効にしない(そのときフタを閉じると、systemd-logind の初期設定でサスペンドする)。
-- フタのスイッチも内蔵画面も無い機械(デスクトップ)では、下の処理は何もしない。
-- Closing the lid while an external monitor is connected disables the internal panel (clamshell mode).
-- Hyprland moves the windows and workspaces of a disabled monitor to the remaining ones.
-- With no external monitor the panel stays enabled (closing the lid then suspends, per systemd-logind's defaults).
-- On machines with neither a lid switch nor an internal panel (desktops) none of this does anything.

-- 内蔵画面の出力名は eDP で始まる / the internal panel's output name starts with eDP
local INTERNAL_PATTERN = monitor_profiles.INTERNAL_PATTERN

-- 内蔵画面に当てるルールを返す。内蔵画面が無ければ nil。無効にした出力も探すので all = true を付ける。
-- いま当てているプロファイルに内蔵画面の行があればその行のルールを返し、無ければ出力名に既定のルールを当てる。
-- 同じ output の文字列で上書きするので、フタを開けたときに配置と scale がプロファイルの行どおりに戻る。
-- Returns the rule to apply to the internal panel, or nil without one; all = true also lists disabled outputs.
-- The panel's row in the profile in effect when it has one, else the default rule under the output name.
-- Reusing the same output string means opening the lid restores the position and scale of the profile's row.
local function internal_rule()
  return monitor_profiles.internal_rule(current.entry, read_monitors())
end

-- 有効な外部モニターが 1 枚でもあるか。removed には、いま抜かれたモニターの名前を渡す。
-- monitor.removed のイベントが届いた時点で、抜かれたモニターがまだ一覧に残っていても数えないようにするため。
-- Whether at least one external monitor is enabled. removed is the name of a monitor being unplugged,
-- so that it is not counted even if it is still listed when the monitor.removed event arrives.
local function has_external_monitor(removed)
  for _, monitor in ipairs(hl.get_monitors()) do
    if not monitor.name:match(INTERNAL_PATTERN) and monitor.name ~= removed then
      return true
    end
  end
  return false
end

-- フタが閉じているかをカーネルの ACPI の状態から読む。ファイルが無い機械では false。
-- 設定の読み直しとモニターの抜き差しのときは、スイッチのイベントが来ないので、ここから現在の状態を得る。
-- Reads whether the lid is closed from the kernel's ACPI state; false on machines without the file.
-- Config reloads and monitor hotplug bring no switch event, so the current state comes from here.
local function lid_is_closed()
  for _, name in ipairs({ "LID0", "LID", "LID1" }) do
    local file = io.open("/proc/acpi/button/lid/" .. name .. "/state")
    if file then
      local state = file:read("a")
      file:close()
      return state:find("closed", 1, true) ~= nil
    end
  end
  return false
end

-- 内蔵画面の有効・無効を、フタの状態と外部モニターの有無に合わせる。
-- closed を省くと、フタの状態を ACPI から読む。removed は has_external_monitor にそのまま渡す。
-- Syncs the internal panel with the lid state and the presence of an external monitor.
-- When closed is omitted the lid state is read from ACPI; removed is passed on to has_external_monitor.
local function sync_internal_panel(closed, removed)
  local rule = internal_rule()
  if rule == nil then
    return
  end
  if closed == nil then
    closed = lid_is_closed()
  end
  rule.disabled = closed and has_external_monitor(removed)
  hl.monitor(rule)
end

-- フタの開閉。ロック画面の表示中も働くように locked を付ける。スイッチ名は `hyprctl devices` の Switches で確かめられる。
-- Lid close / open; locked keeps them working on the lock screen. `hyprctl devices` lists the switch name under Switches.
hl.bind("switch:on:Lid Switch", function () sync_internal_panel(true) end, { locked = true })
hl.bind("switch:off:Lid Switch", function () sync_internal_panel(false) end, { locked = true })

-- フタを閉じたまま外部モニターを抜いたら内蔵画面を戻し、閉じたままつないだら無効にする。
-- Unplugging the last external monitor with the lid closed re-enables the panel; plugging one in disables it.
-- 同じイベントで、つないでいる組の配置(apply_profile)を先に当て、ワークスペースの役割も割り当て直す。
-- The same events first apply the connected set's layout (apply_profile) and re-assign the workspace roles.
hl.on("monitor.added", function ()
  apply_profile()
  sync_internal_panel()
  sync_workspace_roles()
end)
-- monitor.removed は、抜いたときだけでなく、ルールで出力を無効にしたときにも飛ぶ(Hyprland 0.57 の
-- MonitorRuleManager::ensureMonitorStatus が CMonitor::onDisconnect を呼ぶ)。フタを閉じて内蔵画面を無効にしたときも
-- 飛ぶので、内蔵画面の removed は「無効になった」と読み、組のキーから外さない(read_monitors → monitor_profiles.connected)。
-- このとき処理は 1 周だけ再入する: フタを閉じる → sync_internal_panel が無効のルールを宣言する → 次のフレームで
-- Hyprland が内蔵画面を無効にして monitor.removed を出す → このハンドラが同じルールを宣言し直す。
-- 2 周目は、宣言したルールがいま当たっているルールと同じ(CMonitorRule::compare が FULL_MATCH)なので、
-- Hyprland は何もせず、イベントも出ない。フタを開けたときの onConnect → monitor.added も同じく 1 周で止まる。
-- この再入は変更前(#836)の monitors.lua にもあった。
-- monitor.removed fires not only on unplugging but also when a rule disables an output (in Hyprland 0.57,
-- MonitorRuleManager::ensureMonitorStatus calls CMonitor::onDisconnect). It fires when the lid disables the panel,
-- so a removed panel is read as disabled and stays in the set's key (read_monitors -> monitor_profiles.connected).
-- This re-enters once: lid closed -> sync_internal_panel declares the disabled rule -> on the next frame Hyprland
-- disables the panel and emits monitor.removed -> this handler declares the same rule again. The second time the
-- rule equals the active one (CMonitorRule::compare gives FULL_MATCH), so Hyprland does nothing and emits nothing.
-- Opening the lid (onConnect -> monitor.added) stops after one round the same way. The #836 version re-entered too.
hl.on("monitor.removed", function (monitor)
  local removed = monitor and monitor.name
  apply_profile(removed)
  sync_internal_panel(nil, removed)
  sync_workspace_roles()
  -- 出力がつながったまま 1 枚も映らなくなったら、自動で救出する(下の「救出」の節)。
  -- If outputs stay connected but none is shown any more, rescue automatically (see the rescue section below).
  M.schedule_dark_check()
end)

-- 設定を読み直すと上の既定のルールで内蔵画面が有効に戻るので、フタが閉じていればここで無効にし直す。
-- A config reload re-enables the panel through the default rule above, so disable it again here if the lid is closed.
if lid_is_closed() then
  sync_internal_panel(true)
end


---------------------------------
---- 保存 / saving a layout ----
---------------------------------
-- いまの組の並びをプロファイルに保存し、すぐに当て直す。keybinds.lua の保存のキー(Super + Ctrl + Shift + M)から呼ぶ。
-- 保存するのはいまの組のエントリだけで、ほかの組のエントリは残す。role は、その組のエントリに既にあれば保つ。
-- ファイルが壊れているときは保存しない。上書きすると、読めなかったほかの組のエントリも消えるからである。
-- 保存した後に当て直すのは、wdisplays で動かした配置をモニターのルールにそろえるためである。Hyprland は、wdisplays が
-- 当てた値をルールより優先するが、その値は wdisplays を閉じると外れ、次にルールを当てたときにルールの値へ戻る。
-- Saves the current set's layout to the profiles and applies it at once; called from the save key in keybinds.lua
-- (Super + Ctrl + Shift + M). Only the current set's entry is written, other sets' entries stay, and a role already
-- in the set's entry is kept. A broken file is not overwritten, because that would also drop the unreadable entries.
-- Applying right after saving aligns the monitor rules with the layout moved in wdisplays: Hyprland prefers the
-- values wdisplays applied over the rules, but they are dropped once wdisplays closes, and the next rule
-- application would fall back to the rules' values.
function M.save_profile()
  local monitors = read_monitors()
  local saveable, reason = monitor_profiles.check_saveable(monitors)
  if not saveable then
    notify("並びを保存できない / Cannot save the layout: " .. reason, "warning")
    return
  end

  local read_ok, profiles, read_error = pcall(monitor_profiles.read_file, PROFILE_PATH)
  if not read_ok or profiles == nil then
    notify("プロファイルが壊れているので保存しない(直すか消してから保存し直す) / Monitor profiles are broken, not saving (fix or remove the file first): "
      .. PROFILE_PATH .. ": " .. tostring(read_ok and read_error or profiles), "error", 15000)
    return
  end

  local _, entry = monitor_profiles.store(profiles, monitors)
  local write_ok, wrote, write_error = pcall(function ()
    return monitor_profiles.write_file(PROFILE_PATH, monitor_profiles.serialize(profiles))
  end)
  if not write_ok or not wrote then
    notify("並びを書き込めない / Cannot write the layout: " .. PROFILE_PATH .. ": "
      .. tostring(write_ok and write_error or wrote), "error", 15000)
    return
  end

  apply_profile()
  sync_internal_panel()
  sync_workspace_roles()
  notify(monitor_profiles.summary(entry, monitors), "ok")
end

-------------------------
---- 救出 / rescue ----
-------------------------
-- 画面が映らなくなったときの脱出口。keybinds.lua の救出のキー(Super + Ctrl + Alt + M)から呼ぶ。
-- つないでいる全部の出力を既定の配置で有効にしてから、プロファイル・フタ・役割をいつもの順で当て直す。
-- wdisplays で最後の 1 枚を無効にすると、画面が無いので wdisplays では戻せない。wdisplays が当てた値は
-- モニターのルールより優先され、wdisplays を閉じても、無効にされた出力はルールを当て直すまで戻らない。
-- そのため救出は、先に wdisplays を閉じてからこの関数を呼ぶ(下の RESCUE_COMMAND)。
-- 出力名で宣言したルールは次の設定の読み直しまで残るが、後から宣言したルールが勝つので、
-- この後に当てるプロファイルの行とフタの処理が優先される。
-- The way out when the screen goes dark; called from the rescue key in keybinds.lua (Super + Ctrl + Alt + M).
-- Enables every connected output with the default layout, then re-applies the profile, the lid handling and the
-- roles in the usual order. Disabling the last monitor in wdisplays leaves no screen to undo it on; the values
-- wdisplays applied outrank the monitor rules, and a disabled output stays disabled after wdisplays closes until
-- a rule is applied again. So a rescue closes wdisplays first and then calls this (RESCUE_COMMAND below).
-- The name-addressed rules stay until the next config reload, but later rules win, so the profile rows and the
-- lid handling applied right after take precedence.
-- 救出を、wdisplays を閉じてから呼ぶシェルの 1 行。順序をシェルで固定するので、タイマーには頼らない。
-- wdisplays が当てた値はモニターのルールより優先されるので、先に閉じ、閉じ終わるのを少し待つ。
-- The shell line that closes wdisplays and then calls the rescue. The shell fixes the order, so no timer is
-- involved. wdisplays' values outrank the monitor rules, so it is closed first and given a moment to exit.
local RESCUE_COMMAND = [[pkill -x wdisplays; sleep 0.5; hyprctl eval 'require("monitors").rescue()']]

-- 出力が消えた少し後に、真っ暗かを数え直すシェルの 1 行。monitor.removed の時点では、
-- 抜かれたのか無効にされたのかを見分けられないので、一覧が落ち着くのを待ってから数える。
-- The shell line that re-counts a moment after an output went away. At monitor.removed an unplugged output and
-- a disabled one look the same, so the count waits for the list to settle.
local DARK_CHECK_COMMAND = [[sleep 0.5; hyprctl eval 'require("monitors").rescue_if_dark()']]

local function run(command)
  local ok, reason = pcall(function () hl.dispatch(hl.dsp.exec_cmd(command)) end)
  if not ok then
    notify("救出のコマンドを実行できない / Cannot run the rescue command: " .. tostring(reason), "error", 15000)
  end
end

-- 救出を頼む。keybinds.lua の救出のキーと、下の rescue_if_dark から呼ぶ。
-- Requests a rescue; called from the rescue key in keybinds.lua and from rescue_if_dark below.
-- monitor.removed のたびに、少し後の数え直しを仕掛ける / schedules the re-count after every monitor.removed
function M.schedule_dark_check()
  run(DARK_CHECK_COMMAND)
end

function M.request_rescue()
  run(RESCUE_COMMAND)
end

-- 真っ暗(出力がつながっているのに、有効なものが 1 枚も無い)なら救出を頼む。最後の 1 枚は無効にできない、
-- という形になる。外部モニターを全部抜いたノート PC では、フタの処理が内蔵画面を有効に戻すので、真っ暗にはならない。
-- Requests a rescue when the screen is dark (outputs connected, none enabled): in effect the last monitor cannot
-- be disabled. A laptop whose externals were all unplugged is not dark, since the lid handling re-enables the panel.
function M.rescue_if_dark()
  if monitor_profiles.is_dark(read_monitors()) then
    M.request_rescue()
  end
end

function M.rescue()
  for _, rule in ipairs(monitor_profiles.rescue_rules(read_monitors())) do
    hl.monitor(rule)
  end
  apply_profile()
  sync_internal_panel()
  sync_workspace_roles()
  notify("モニターを救出した: 全部の出力を有効にして、並びを当て直した / Monitors rescued: every output enabled and the layout re-applied", "ok")
end


return M
