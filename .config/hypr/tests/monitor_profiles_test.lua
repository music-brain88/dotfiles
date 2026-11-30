-- monitor_profiles.lua のテスト(#848, #849)。素の lua で走り、hl にも実物の ~/.local/state にも触らない。
-- ファイルを書くテストは mktemp -d で作った一時ディレクトリだけを使い、最後に消す。
-- 実行: mise run hypr:monitor-profiles-test(または lua .config/hypr/tests/monitor_profiles_test.lua)
-- Tests for monitor_profiles.lua (#848, #849). Runs on plain lua and touches neither hl nor the real ~/.local/state.
-- Tests that write files only use a temporary directory made by mktemp -d, removed at the end.
-- Run: mise run hypr:monitor-profiles-test (or lua .config/hypr/tests/monitor_profiles_test.lua)

-- このファイルの 1 つ上(.config/hypr)からモジュールを読む / load the module from the directory above (.config/hypr)
local script_dir = (arg and arg[0] or ""):match("^(.*)/[^/]*$") or "."
package.path = script_dir .. "/../?.lua;" .. package.path
local profiles = require("monitor_profiles")

---------------------------------
---- 道具 / test helpers ----
---------------------------------

local tests = {}
local function test(name, fn)
  tests[#tests + 1] = { name = name, fn = fn }
end

-- 表を読める文字列にする(失敗の表示用) / renders a value readably for failure messages
local function show(value, indent)
  indent = indent or ""
  if type(value) == "string" then
    return string.format("%q", value)
  elseif type(value) ~= "table" then
    return tostring(value)
  end
  local keys = {}
  for key in pairs(value) do
    keys[#keys + 1] = key
  end
  table.sort(keys, function (a, b) return tostring(a) < tostring(b) end)
  local parts = {}
  for _, key in ipairs(keys) do
    parts[#parts + 1] = indent .. "  [" .. show(key) .. "] = " .. show(value[key], indent .. "  ")
  end
  return "{\n" .. table.concat(parts, ",\n") .. "\n" .. indent .. "}"
end

local function deep_equal(a, b)
  if type(a) ~= "table" or type(b) ~= "table" then
    return a == b
  end
  for key, value in pairs(a) do
    if not deep_equal(value, b[key]) then
      return false
    end
  end
  for key in pairs(b) do
    if a[key] == nil then
      return false
    end
  end
  return true
end

local function assert_equal(actual, expected, label)
  if not deep_equal(actual, expected) then
    error(string.format("%s\n  expected: %s\n  actual:   %s", label or "values differ", show(expected), show(actual)), 2)
  end
end

local function assert_true(value, label)
  if not value then
    error(label or "expected a true value", 2)
  end
end

local function copy(value)
  if type(value) ~= "table" then
    return value
  end
  local result = {}
  for key, inner in pairs(value) do
    result[key] = copy(inner)
  end
  return result
end

local function reversed(list)
  local result = {}
  for index = #list, 1, -1 do
    result[#result + 1] = list[index]
  end
  return result
end

-- 一覧から name のモニターを探す / finds the monitor called name in a list
local function by_name(monitors, name)
  for _, monitor in ipairs(monitors) do
    if monitor.name == name then
      return monitor
    end
  end
  error("no monitor named " .. name)
end

-- 行の一覧から description の行を探す / finds the row for description
local function row_of(entry, description)
  for _, row in ipairs(entry.monitors) do
    if row.description == description then
      return row
    end
  end
  error("no row for " .. description)
end

---------------------------------------
---- 架空のモニター / fake monitors ----
---------------------------------------
-- description はすべて架空のもの / every description is made up

local WIDE   = "Example Corp EX-2700 #SERIAL1"     -- 2560x1440 の外部モニター / external, 2560x1440
local NARROW = "Example Corp EX-2400 #SERIAL2"     -- 1920x1080 の外部モニター / external, 1920x1080
local PANEL  = "Example Display Co. 0x0001"        -- ノート PC の内蔵画面 / the laptop's panel
local OTHER  = "Sample Visual SV-3200 #SERIAL3"    -- 別の場所の外部モニター / an external elsewhere

local function monitor(name, description, width, height, x, y, scale, extra)
  local result = {
    name = name, description = description, enabled = true,
    width = width, height = height, refresh_rate = 60.0,
    x = x, y = y, scale = scale, transform = 0,
  }
  for key, value in pairs(extra or {}) do
    result[key] = value
  end
  return result
end

-- 変更前の MONITOR_RULES と同じ並び: 外部モニター 2 枚を横に並べ、内蔵画面をその境目の真下に置く
-- The same layout as the former MONITOR_RULES: two externals side by side, the panel right below their seam
local function desk()
  return {
    monitor("DP-3", NARROW, 1920, 1080, 0, 360, 1),
    monitor("DP-4", WIDE, 2560, 1440, 1920, 0, 1, { refresh_rate = 59.951 }),
    monitor("eDP-1", PANEL, 1920, 1200, 1280, 1440, 1.5),
  }
end

local function laptop()
  return { monitor("eDP-1", PANEL, 1920, 1200, 0, 0, 1.5) }
end

-- 組を保存した profiles を返す / returns profiles with the given set saved
local function saved(monitors)
  local result = {}
  profiles.store(result, monitors)
  return result
end

---------------------------------
---- キー / the set's key ----
---------------------------------

test("キーはつないだ順序に依らない / the key ignores the order", function ()
  assert_equal(profiles.key(reversed(desk())), profiles.key(desk()))
end)

test("キーは description を並べ替えて改行でつなぐ / the key joins sorted descriptions with newlines", function ()
  assert_equal(profiles.key(desk()), table.concat({ NARROW, WIDE, PANEL }, "\n"))
end)

test("無効にした内蔵画面を含めても同じキー / a disabled panel gives the same key", function ()
  local closed = desk()
  by_name(closed, "eDP-1").enabled = false
  assert_equal(profiles.key(closed), profiles.key(desk()))
end)

test("抜かれた外部モニターはキーから除く / an unplugged external monitor leaves the key", function ()
  local remaining = profiles.connected(desk(), "DP-4")
  assert_equal(#remaining, 2)
  assert_equal(profiles.key(remaining), table.concat({ NARROW, PANEL }, "\n"))
  assert_equal(#profiles.connected(desk(), nil), 3, "removed = nil keeps everything")
end)

-- monitor.removed はルールで無効にしたときにも飛ぶ(Hyprland 0.57 の ensureMonitorStatus → onDisconnect)。
-- 内蔵画面は物理的に抜けないので、removed が内蔵画面なら無効になったものとして残す。
-- monitor.removed also fires when a rule disables an output (ensureMonitorStatus -> onDisconnect in Hyprland 0.57);
-- the internal panel cannot be unplugged, so a removed panel is kept as disabled.
test("removed が内蔵画面なら一覧に残し、無効として扱う / a removed panel stays, read as disabled", function ()
  local monitors = desk()
  local listed = profiles.connected(monitors, "eDP-1")
  assert_equal(#listed, 3)
  assert_equal(by_name(listed, "eDP-1").enabled, false)
  assert_equal(by_name(monitors, "eDP-1").enabled, true, "the input list is not modified")
  assert_equal(profiles.key(listed), profiles.key(desk()))
end)

test("フタを閉じた 3 枚構成で monitor.removed(内蔵画面) が来ても一致し続ける / lid close keeps the three-monitor match", function ()
  local profiles_table = saved(desk())
  -- フタを閉じると、Hyprland は内蔵画面を無効にして monitor.removed を出す。その時点の一覧には内蔵画面が残っている
  -- Closing the lid makes Hyprland disable the panel and emit monitor.removed; the panel is still listed then
  local at_removed = desk()
  by_name(at_removed, "eDP-1").enabled = false
  local listed = profiles.connected(at_removed, "eDP-1")
  local entry = profiles.find(profiles_table, profiles.key(listed))
  assert_true(entry ~= nil, "the entry still matches")
  local assigned, enabled_count = profiles.resolve_roles(entry, listed)
  assert_equal(assigned, { workbench = "desc:" .. WIDE, depot = "desc:" .. NARROW, spare = "desc:" .. PANEL })
  assert_equal({ profiles.overview_grid(enabled_count) }, { 1, 3 })
  assert_equal(row_of(entry, WIDE).position, "1920x0", "the externals keep their saved layout")
end)

---------------------------------------
---- 役割の自動割り当て / auto roles ----
---------------------------------------

test("外部 0 枚: 内蔵画面が作業台 / no external: the panel is the workbench", function ()
  assert_equal(profiles.auto_roles(laptop()), { [PANEL] = "workbench" })
end)

test("外部 1 枚と内蔵画面: 外部が作業台、内蔵画面が予備 / one external: it is the workbench, the panel spares", function ()
  local monitors = { monitor("DP-1", NARROW, 1920, 1080, 0, 0, 1), monitor("eDP-1", PANEL, 1920, 1200, 0, 1080, 1.5) }
  assert_equal(profiles.auto_roles(monitors), { [NARROW] = "workbench", [PANEL] = "spare" })
end)

test("外部 2 枚と内蔵画面: 広い順に作業台・詰め所、内蔵画面が予備 / two externals: widest first, the panel spares", function ()
  assert_equal(profiles.auto_roles(desk()), { [WIDE] = "workbench", [NARROW] = "depot", [PANEL] = "spare" })
end)

test("外部 1 枚、内蔵画面なし: 作業台 / one external, no panel: workbench", function ()
  assert_equal(profiles.auto_roles({ monitor("DP-1", OTHER, 3840, 1600, 0, 0, 1) }), { [OTHER] = "workbench" })
end)

test("外部 2 枚、内蔵画面なし: 作業台・詰め所 / two externals, no panel: workbench and depot", function ()
  local monitors = { monitor("DP-1", NARROW, 1920, 1080, 0, 0, 1), monitor("DP-2", WIDE, 2560, 1440, 1920, 0, 1) }
  assert_equal(profiles.auto_roles(monitors), { [WIDE] = "workbench", [NARROW] = "depot" })
end)

test("外部 3 枚: 内蔵画面が無ければ 3 枚目は予備、あれば none / a third external spares without a panel, none with one", function ()
  local three = {
    monitor("DP-1", NARROW, 1920, 1080, 0, 0, 1),
    monitor("DP-2", WIDE, 2560, 1440, 1920, 0, 1),
    monitor("DP-3", OTHER, 3840, 1600, 4480, 0, 1),
  }
  assert_equal(profiles.auto_roles(three), { [OTHER] = "workbench", [WIDE] = "depot", [NARROW] = "spare" })
  local with_panel = copy(three)
  with_panel[4] = monitor("eDP-1", PANEL, 1920, 1200, 0, 1440, 1.5)
  assert_equal(profiles.auto_roles(with_panel),
    { [OTHER] = "workbench", [WIDE] = "depot", [NARROW] = "none", [PANEL] = "spare" })
end)

test("同じ広さの外部は description の順 / externals of equal size go by description", function ()
  local twins = { monitor("DP-2", "B monitor", 1920, 1080, 0, 0, 1), monitor("DP-1", "A monitor", 1920, 1080, 1920, 0, 1) }
  assert_equal(profiles.auto_roles(twins), { ["A monitor"] = "workbench", ["B monitor"] = "depot" })
end)

--------------------------------
---- 保存 / building an entry ----
--------------------------------

test("保存した行はいまの配置と自動の役割を持つ / a saved row holds the live layout and the auto role", function ()
  local entry = profiles.build_entry(desk(), nil)
  assert_equal(row_of(entry, WIDE), {
    description = WIDE, mode = "2560x1440@59.95", position = "1920x0", scale = 1, transform = 0, role = "workbench",
  })
  assert_equal(row_of(entry, PANEL).scale, 1.5)
  assert_equal(entry.monitors[1].description, NARROW, "rows are sorted by description")
end)

test("保存し直しても既存の role を保つ / re-saving keeps the existing roles", function ()
  local profiles_table = saved(desk())
  local entry = profiles_table[profiles.key(desk())]
  -- 利用者が手で役割を入れ替えた / the user swapped the roles by hand
  row_of(entry, WIDE).role = "depot"
  row_of(entry, NARROW).role = "workbench"

  local moved = desk()
  by_name(moved, "DP-3").x = 2560
  by_name(moved, "DP-4").x = 0
  local _, rebuilt = profiles.store(profiles_table, moved)
  assert_equal(row_of(rebuilt, WIDE).role, "depot")
  assert_equal(row_of(rebuilt, NARROW).role, "workbench")
  assert_equal(row_of(rebuilt, NARROW).position, "2560x360", "the layout itself is updated")
end)

test("無効なモニターは保存済みの配置を残す / a disabled monitor keeps its saved layout", function ()
  local profiles_table = saved(desk())
  local closed = desk()
  local panel = by_name(closed, "eDP-1")
  panel.enabled = false
  panel.x, panel.y, panel.scale = 0, 0, 1
  local _, entry = profiles.store(profiles_table, closed)
  assert_equal(row_of(entry, PANEL), {
    description = PANEL, mode = "1920x1200@60.00", position = "1280x1440", scale = 1.5, transform = 0, role = "spare",
  })
end)

test("保存済みの行が無い無効なモニターは既定の配置 / a disabled monitor without a saved row gets the default", function ()
  local closed = desk()
  by_name(closed, "eDP-1").enabled = false
  local entry = profiles.build_entry(closed, nil)
  assert_equal(row_of(entry, PANEL), {
    description = PANEL, mode = "preferred", position = "auto", scale = "auto", transform = 0, role = "spare",
  })
end)

test("保存はいまの組のエントリだけを書き、ほかの組は残す / saving only rewrites the current set", function ()
  local profiles_table = saved({ monitor("DP-1", OTHER, 3840, 1600, 0, 0, 1) })
  local other_key = profiles.key({ { description = OTHER } })
  local before = copy(profiles_table[other_key])
  local key = profiles.store(profiles_table, desk())
  assert_equal(key, profiles.key(desk()))
  assert_equal(profiles_table[other_key], before)
  assert_true(profiles_table[key] ~= nil, "the current set is added")
end)

test("保存できない組を断る / refuses sets that cannot be saved", function ()
  assert_equal(profiles.check_saveable({}), nil, "no monitors")
  assert_equal(profiles.check_saveable({ monitor("DP-1", "", 1920, 1080, 0, 0, 1) }), nil, "empty description")
  local twins = { monitor("DP-1", OTHER, 1920, 1080, 0, 0, 1), monitor("DP-2", OTHER, 1920, 1080, 1920, 0, 1) }
  local ok, reason = profiles.check_saveable(twins)
  assert_equal(ok, nil, "duplicate descriptions")
  assert_true(reason:find("DP-1", 1, true) and reason:find("DP-2", 1, true), "the reason names both outputs")
  assert_equal(profiles.check_saveable(desk()), true)
end)

test("hl のモニターの userdata から項目を写す / snapshot copies the fields of an hl monitor", function ()
  -- userdata の代わりに、pairs では中身が見えない __index だけの表を使う
  -- Stand in for the userdata with a table whose fields only show through __index, not pairs
  local fields = desk()[2]
  local fake = setmetatable({}, { __index = fields })
  assert_equal(profiles.snapshot(fake), fields)
end)

---------------------------------------------
---- 書き出しと読み込み / writing and reading ----
---------------------------------------------

test("書き出して読み戻すと同じ表になる(\" と # と \\ を含む) / round trip with quotes, # and backslashes", function ()
  local tricky = 'Example "Quoted" Corp EX-27 #SERIAL\\1'
  local monitors = desk()
  by_name(monitors, "DP-3").description = tricky
  local original = saved(monitors)
  -- 浮動小数の scale(float の 5/3)も、読み戻すと同じ値になる / a float scale (float 5/3) also round-trips
  row_of(original[profiles.key(monitors)], PANEL).scale = 1.6666666269302368

  local source = profiles.serialize(original)
  local parsed, reason = profiles.parse(source)
  assert_true(parsed ~= nil, "parse failed: " .. tostring(reason))
  assert_equal(parsed, original)
  assert_equal(profiles.serialize(parsed), source, "the same table gives the same text")
  assert_true(source:find("\\n", 1, true) ~= nil, "newlines in keys are written as \\n")
  -- %q なら 0x1.aaaaaap+0 のような 16 進で書かれる。人が読めるよう 10 進で書く
  -- %q would write hexadecimal such as 0x1.aaaaaap+0; numbers are written in decimal so people can read them
  assert_true(source:find("0x%x*%.?%x*p[+-]%d") == nil, "floats are not written in hexadecimal")
  assert_true(source:find("scale       = 1.666666", 1, true) ~= nil, "the float scale is written in decimal")
end)

test("空の profiles も書き出して読める / an empty table round-trips", function ()
  assert_equal(profiles.parse(profiles.serialize({})), {})
end)

test("構文の壊れたファイルは nil と理由 / a syntax error gives nil and a reason", function ()
  local parsed, reason = profiles.parse("return {", "=broken")
  assert_equal(parsed, nil)
  assert_true(type(reason) == "string" and reason ~= "", "has a reason")
end)

test("形の壊れたファイルは nil と理由 / a wrong shape gives nil and a reason", function ()
  assert_equal(profiles.parse("return 1"), nil, "not a table")
  local key = profiles.key(desk())
  local good = saved(desk())

  local bad_role = copy(good)
  row_of(bad_role[key], WIDE).role = "Workbench"
  local parsed, reason = profiles.parse(profiles.serialize(bad_role))
  assert_equal(parsed, nil, "unknown role")
  assert_true(reason:find("role", 1, true) ~= nil, "the reason mentions role")

  local bad_key = { ["not the rows"] = copy(good[key]) }
  assert_equal(profiles.parse(profiles.serialize(bad_key)), nil, "key does not match the rows")

  local bad_transform = copy(good)
  row_of(bad_transform[key], WIDE).transform = 9
  assert_equal(profiles.parse(profiles.serialize(bad_transform)), nil, "transform out of range")

  -- 誤った position と scale は、hl.monitor に届く前にファイルごと落とす
  -- Bad position and scale values reject the whole file before they can reach hl.monitor
  for _, field in ipairs({ "mode", "position", "scale" }) do
    local bad = copy(good)
    row_of(bad[key], NARROW)[field] = "oops"
    local rejected, why = profiles.parse(profiles.serialize(bad))
    assert_equal(rejected, nil, field .. " = \"oops\" is rejected")
    assert_true(why:find(field, 1, true) ~= nil, "the reason mentions " .. field)
  end
end)

test("mode は語と 幅x高さ と 幅x高さ@レート だけ / mode accepts keywords, WxH and WxH@RATE only", function ()
  for _, value in ipairs({ "preferred", "highrr", "highres", "maxwidth", "1920x1080", "2560x1440@59.95", "3840x1600@144" }) do
    assert_true(profiles.valid_mode(value), value .. " is accepted")
  end
  for _, value in ipairs({ "oops", "pref", "preferred ", "1920", "1920x", "x1080", "0x1080", "1920x0", "1920x1080@0",
                           "1920x1080@", "-1920x1080", "1920x1080@60Hz", "99999999999x1080",
                           "modeline 173.00 1920 2048 2248 2576 1080 1083 1088 1120 -hsync +vsync" }) do
    assert_true(not profiles.valid_mode(value), string.format("%q is rejected", value))
  end
  assert_true(not profiles.valid_mode(1920), "a number is rejected")
end)

test("position は auto の語と 整数x整数 だけ / position accepts auto keywords and INTxINT only", function ()
  for _, value in ipairs({ "auto", "auto-right", "auto-left", "auto-up", "auto-down", "auto-center-right",
                           "auto-center-left", "auto-center-up", "auto-center-down", "0x0", "1920x0", "-1280x-800" }) do
    assert_true(profiles.valid_position(value), value .. " is accepted")
  end
  for _, value in ipairs({ "oops", "auto-sideways", "1920", "1920x", "x0", "1.5x0", "0 x 0", "99999999999x0" }) do
    assert_true(not profiles.valid_position(value), string.format("%q is rejected", value))
  end
end)

test("scale は \"auto\" か 0.25〜10 の数 / scale accepts \"auto\" or a number from 0.25 to 10", function ()
  for _, value in ipairs({ "auto", 0.25, 1, 1.5, 1.6666666269302368, 10 }) do
    assert_true(profiles.valid_scale(value), tostring(value) .. " is accepted")
  end
  for _, value in ipairs({ "oops", "1.5", 0, -1, 0.2, 10.5, 0 / 0, math.huge }) do
    assert_true(not profiles.valid_scale(value), tostring(value) .. " is rejected")
  end
end)

test("ファイルの中からは os も io も呼べない / the file cannot reach os or io", function ()
  local parsed, reason = profiles.parse("os.execute('true') return {}")
  assert_equal(parsed, nil)
  assert_true(reason:find("os", 1, true) ~= nil, "fails on the missing os")
end)

-------------------------------------
---- 適用 / applying a profile ----
-------------------------------------

test("一部一致は不一致として扱う / a partial match is no match", function ()
  local profiles_table = saved(desk())
  local unplugged = profiles.connected(desk(), "DP-4")
  assert_equal(profiles.find(profiles_table, profiles.key(unplugged)), nil)
  assert_true(profiles.find(profiles_table, profiles.key(reversed(desk()))) ~= nil, "an exact match is found")
end)

test("適用するルールは desc: で行の配置を当てる / applied rules use desc: and the rows' layout", function ()
  local entry = profiles.build_entry(desk(), nil)
  assert_equal(profiles.monitor_rules(entry), {
    { output = "desc:" .. NARROW, mode = "1920x1080@60.00", position = "0x360", scale = 1, transform = 0 },
    { output = "desc:" .. WIDE, mode = "2560x1440@59.95", position = "1920x0", scale = 1, transform = 0 },
    { output = "desc:" .. PANEL, mode = "1920x1200@60.00", position = "1280x1440", scale = 1.5, transform = 0 },
  })
end)

-- 変更前の 3 枚構成: 作業台 ws1〜3 は広いほうの外部、詰め所 ws4〜6 は狭いほうの外部、予備 ws7〜9 は内蔵画面、俯瞰は 1 行 3 列
-- The former three-monitor setup: ws1-3 on the wider external, ws4-6 on the narrower one, ws7-9 on the panel, 1 x 3
test("既存の 3 枚構成で役割と番号が変更前と同じ / the three-monitor setup keeps its roles and numbers", function ()
  local entry = profiles.find(saved(desk()), profiles.key(desk()))
  local assigned, enabled_count = profiles.resolve_roles(entry, desk())
  assert_equal(assigned, { workbench = "desc:" .. WIDE, depot = "desc:" .. NARROW, spare = "desc:" .. PANEL })
  assert_equal(profiles.FIRST_WORKSPACE, { workbench = 1, depot = 4, spare = 7 })
  assert_equal({ profiles.overview_grid(enabled_count) }, { 1, 3 })
  -- 配置も変更前の MONITOR_RULES と同じ / the layout equals the former MONITOR_RULES too
  assert_equal(row_of(entry, NARROW).position, "0x360")
  assert_equal(row_of(entry, WIDE).position, "1920x0")
  assert_equal(row_of(entry, PANEL).position, "1280x1440")
  assert_equal(row_of(entry, PANEL).scale, 1.5)
end)

test("3 枚構成でフタを閉じても、予備は内蔵画面のまま、俯瞰は 1 行 3 列 / lid closed keeps the spares and 1 x 3", function ()
  local profiles_table = saved(desk())
  local closed = desk()
  by_name(closed, "eDP-1").enabled = false
  local entry = profiles.find(profiles_table, profiles.key(closed))
  assert_true(entry ~= nil, "the lid does not change the set")
  local assigned, enabled_count = profiles.resolve_roles(entry, closed)
  assert_equal(assigned.spare, "desc:" .. PANEL)
  assert_equal({ profiles.overview_grid(enabled_count) }, { 1, 3 })
  -- フタを開けたときに当てる内蔵画面のルールは、プロファイルの行 / the panel's rule on lid open is its row
  assert_equal(profiles.internal_rule(entry, closed),
    { output = "desc:" .. PANEL, mode = "1920x1200@60.00", position = "1280x1440", scale = 1.5, transform = 0 })
end)

test("外部を抜いて一致が外れると、ws1〜3 は内蔵画面へ戻る / losing the match brings ws1-3 back to the panel", function ()
  local profiles_table = saved(desk())
  local unplugged = profiles.connected(desk(), "DP-4")
  local entry = profiles.find(profiles_table, profiles.key(unplugged))
  local assigned, enabled_count = profiles.resolve_roles(entry, unplugged)
  assert_equal(assigned, { workbench = "desc:" .. PANEL })
  assert_equal({ profiles.overview_grid(enabled_count) }, { 3, 2 })
  assert_equal(profiles.internal_rule(entry, unplugged),
    { output = "eDP-1", mode = "preferred", position = "auto", scale = "auto", transform = 0 })
end)

-- hl.monitor は同じ output の既存のルールを写してから渡した項目だけを更新する(Hyprland 0.57 の hlMonitor)。
-- 省いた項目は前のルールの値が残るので、既定に戻すルールにも行のルールにも transform を入れる。
-- hl.monitor copies the same output's existing rule and only updates the fields passed (hlMonitor in 0.57),
-- so both the default rule and row rules carry transform, or an old rotation would linger.
test("既定に戻すルールは transform を 0 に戻す / the default rule resets transform to 0", function ()
  assert_equal(profiles.default_rule("desc:" .. WIDE),
    { output = "desc:" .. WIDE, mode = "preferred", position = "auto", scale = "auto", transform = 0 })
end)

test("救出のルールは、無効な出力も含めて出力名で有効にする / rescue rules enable every output by name, disabled ones included", function ()
  local monitors = desk()
  monitors[1].enabled = false
  local rules = profiles.rescue_rules(monitors)
  assert_equal(#rules, #monitors, "出力ごとに 1 つ / one rule per output")
  for index, rule in ipairs(rules) do
    assert_equal(rule, {
      output = monitors[index].name, mode = "preferred", position = "auto", scale = "auto", transform = 0,
      disabled = false,
    }, "rule " .. index)
  end
end)

test("救出のルールは、名前の無い出力を飛ばす / rescue rules skip an output without a name", function ()
  local monitors = desk()
  monitors[1].name = ""
  monitors[2].name = "FALLBACK"
  assert_equal(#profiles.rescue_rules(monitors), #monitors - 2)
  assert_equal(#profiles.rescue_rules({}), 0)
end)

test("つながっているのに 1 枚も有効でなければ真っ暗 / connected outputs with none enabled are dark", function ()
  local monitors = desk()
  assert_equal(profiles.is_dark(monitors), false, "全部有効 / all enabled")
  for _, m in ipairs(monitors) do m.enabled = false end
  assert_equal(profiles.is_dark(monitors), true, "全部無効 / all disabled")
  monitors[#monitors].enabled = true
  assert_equal(profiles.is_dark(monitors), false, "1 枚でも有効 / one enabled")
end)

test("出力が 1 つも無いときと、予備の出力だけのときは真っ暗と数えない / no output, or only the fallback, is not dark", function ()
  assert_equal(profiles.is_dark({}), false)
  local fallback = monitor("FALLBACK", "", 1920, 1080, 0, 0, 1)
  assert_equal(profiles.is_dark({ fallback }), false, "予備だけ / fallback only")
  local real = monitor("DP-9", "Example Corp EX-2700 #SERIAL9", 2560, 1440, 0, 0, 1, { enabled = false })
  assert_equal(profiles.is_dark({ fallback, real }), true, "予備が有効でも、本物が無効なら真っ暗 / dark despite an enabled fallback")
end)

test("transform を省いた行は transform 0 で当てる / a row without transform is applied with transform 0", function ()
  local profiles_table = saved(desk())
  local key = profiles.key(desk())
  row_of(profiles_table[key], WIDE).transform = nil
  local reloaded = profiles.parse(profiles.serialize(profiles_table))
  assert_true(reloaded ~= nil, "omitting transform is allowed")
  local rules = profiles.monitor_rules(reloaded[key])
  for _, rule in ipairs(rules) do
    assert_equal(rule.transform, 0, rule.output .. " carries transform")
  end
end)

test("ノート PC 単体(プロファイルなし): 内蔵画面が作業台、俯瞰は 3 行 2 列 / lone laptop: panel workbench, 3 x 2", function ()
  local assigned, enabled_count = profiles.resolve_roles(nil, laptop())
  assert_equal(assigned, { workbench = "desc:" .. PANEL })
  assert_equal({ profiles.overview_grid(enabled_count) }, { 3, 2 })
end)

test("デスクトップ機(内蔵画面なし・一致なし)では何もしない / a desktop without a match does nothing", function ()
  local assigned, enabled_count = profiles.resolve_roles(nil, { monitor("DP-3", OTHER, 3840, 1600, 0, 0, 1) })
  assert_equal(assigned, nil)
  assert_equal({ profiles.overview_grid(enabled_count) }, { 3, 2 })
  assert_equal(profiles.internal_rule(nil, { monitor("DP-3", OTHER, 3840, 1600, 0, 0, 1) }), nil)
end)

test("別の構成では、いちばん広い外部が作業台 / in another setup the widest external is the workbench", function ()
  local elsewhere = { monitor("HDMI-A-1", OTHER, 3840, 1600, 0, 0, 1), monitor("eDP-1", PANEL, 1920, 1200, 1280, 1600, 1.5) }
  local entry = profiles.find(saved(elsewhere), profiles.key(elsewhere))
  local assigned = profiles.resolve_roles(entry, elsewhere)
  assert_equal(assigned, { workbench = "desc:" .. OTHER, spare = "desc:" .. PANEL })
end)

test("手で書き換えた role に従う / hand-edited roles are followed", function ()
  local profiles_table = saved(desk())
  local key = profiles.key(desk())
  row_of(profiles_table[key], WIDE).role = "depot"
  row_of(profiles_table[key], NARROW).role = "workbench"
  row_of(profiles_table[key], PANEL).role = "none"
  -- ファイルに書いて読み直した後の表で確かめる / check on the table after writing and reading it back
  local reloaded = profiles.parse(profiles.serialize(profiles_table))
  local assigned, enabled_count = profiles.resolve_roles(profiles.find(reloaded, key), desk())
  assert_equal(assigned, { workbench = "desc:" .. NARROW, depot = "desc:" .. WIDE })
  assert_equal(enabled_count, 2)
end)

test("同じ役割の行が 2 つあれば先の行が取る / a role shared by two rows goes to the earlier row", function ()
  local profiles_table = saved(desk())
  local key = profiles.key(desk())
  row_of(profiles_table[key], WIDE).role = "workbench"
  row_of(profiles_table[key], NARROW).role = "workbench"
  local assigned = profiles.resolve_roles(profiles_table[key], desk())
  -- 行は description の順で、NARROW が先 / rows are in description order, NARROW first
  assert_equal(assigned.workbench, "desc:" .. NARROW)
  assert_equal(assigned.depot, nil)
end)

-- Hyprland 0.57 の hl.workspace_rule をまねた偽物。同じ番号の「有効な」ルールだけを探して上書きし
-- (WorkspaceRuleManager::replaceOrAdd と CWorkspaceRule::mergeLeft)、見つからなければ新しいルールを足す。
-- A fake of Hyprland 0.57's hl.workspace_rule: it only updates an *enabled* rule of the same number
-- (replaceOrAdd and mergeLeft) and adds a new rule otherwise.
local function fake_workspace_rules()
  local list = {}
  local function declare(spec)
    for _, rule in ipairs(list) do
      if rule.enabled and rule.workspace == spec.workspace then
        if spec.monitor ~= nil and spec.monitor ~= "" then
          rule.monitor = spec.monitor
        end
        rule.default, rule.persistent = spec.default, spec.persistent
        return rule.handle
      end
    end
    local rule = { workspace = spec.workspace, monitor = spec.monitor, default = spec.default,
                   persistent = spec.persistent, enabled = true }
    rule.handle = { set_enabled = function (_, value) rule.enabled = value end }
    list[#list + 1] = rule
    return rule.handle
  end
  return list, declare
end

local function count_rules(list, workspace)
  local total, enabled = 0, 0
  for _, rule in ipairs(list) do
    if workspace == nil or rule.workspace == workspace then
      total = total + 1
      if rule.enabled then
        enabled = enabled + 1
      end
    end
  end
  return total, enabled
end

test("割り当て直しを繰り返してもルールの数が増えない / re-assigning never grows the rule list", function ()
  local list, declare = fake_workspace_rules()
  local rules = profiles.workspace_rules(declare)
  -- デスクトップ機で 1 枚の組を保存した状態: 作業台だけがあり、詰め所と予備は割り当て先が無い
  -- A desktop with a one-monitor profile: only the workbench, no monitor for the depot or the spares
  for _ = 1, 5 do
    rules.assign(1, "desc:" .. OTHER, true)
    rules.assign(4, nil, false)
    rules.assign(7, nil, false)
  end
  assert_equal({ count_rules(list) }, { 3, 3 }, "only ws1-3 exist, all enabled")
  assert_equal(list[1].monitor, "desc:" .. OTHER)
end)

test("一度も宣言していない役割を無効にしても何も宣言しない / disabling a never-declared role declares nothing", function ()
  local list, declare = fake_workspace_rules()
  local rules = profiles.workspace_rules(declare)
  for _ = 1, 3 do
    for _, first in ipairs({ 1, 4, 7 }) do
      rules.assign(first, nil, false)
    end
  end
  assert_equal(#list, 0)
end)

test("無効にした役割を有効に戻すと同じルールを使い直す / re-enabling reuses the same rule", function ()
  local list, declare = fake_workspace_rules()
  local rules = profiles.workspace_rules(declare)
  -- 外部モニターのつなぎ外しを繰り返す: 予備は内蔵画面と外部の間を行き来し、外している間は無効になる
  -- Dock and undock repeatedly: the spares move between monitors and are disabled while undocked
  for cycle = 1, 5 do
    rules.assign(7, "desc:" .. PANEL, true)
    rules.assign(7, nil, false)
    rules.assign(7, "desc:" .. (cycle % 2 == 0 and WIDE or NARROW), true)
  end
  assert_equal({ count_rules(list, "7") }, { 1, 1 }, "one rule for ws7, enabled")
  assert_equal({ count_rules(list) }, { 3, 3 }, "three rules in total for ws7-9")
  assert_equal(list[1].monitor, "desc:" .. NARROW, "the last assignment wins")
  assert_equal(list[1].default, true, "ws7 is the default of its monitor")
end)

test("description が空のモニターは出力名で指す / an empty description falls back to the output name", function ()
  assert_equal(profiles.selector({ name = "eDP-1", description = "" }), "eDP-1")
  assert_equal(profiles.selector({ name = "eDP-1", description = PANEL }), "desc:" .. PANEL)
end)

test("保存の通知は枚数と各モニターの役割を言う / the save notification states the count and roles", function ()
  local entry = profiles.build_entry(desk(), nil)
  local text = profiles.summary(entry, desk())
  assert_true(text:find("3 枚", 1, true) ~= nil, "count in Japanese")
  assert_true(text:find("DP-4 = 作業台", 1, true) ~= nil, "role in Japanese")
  assert_true(text:find("eDP-1 = spare", 1, true) ~= nil, "role in English")
end)

---------------------------------
---- 保存先 / the file path ----
---------------------------------

test("保存先は XDG_STATE_HOME の配下、無ければ ~/.local/state / the path honours XDG_STATE_HOME", function ()
  local function env(values) return function (name) return values[name] end end
  assert_equal(profiles.profile_path(env({ XDG_STATE_HOME = "/state", HOME = "/home/user" })),
    "/state/hypr/monitor_profiles.lua")
  assert_equal(profiles.profile_path(env({ HOME = "/home/user" })), "/home/user/.local/state/hypr/monitor_profiles.lua")
  assert_equal(profiles.profile_path(env({ XDG_STATE_HOME = "relative", HOME = "/home/user" })),
    "/home/user/.local/state/hypr/monitor_profiles.lua", "a relative XDG_STATE_HOME is ignored")
end)

---------------------------------------------------
---- 一時ディレクトリでのファイル / files in a temp dir ----
---------------------------------------------------

local temp_dir
do
  local handle = assert(io.popen("mktemp -d"))
  temp_dir = handle:read("l")
  handle:close()
  assert(temp_dir and temp_dir:sub(1, 1) == "/", "mktemp -d failed")
end

test("ファイルが無いのは正常で、空の表 / a missing file is an empty table", function ()
  local parsed, reason = profiles.read_file(temp_dir .. "/absent.lua")
  assert_equal(parsed, {})
  assert_equal(reason, nil)
end)

test("無いディレクトリを作って書き、読み戻せる / writes into a new directory and reads it back", function ()
  local path = temp_dir .. "/state/hypr/monitor_profiles.lua"
  local original = saved(desk())
  assert_equal(profiles.write_file(path, profiles.serialize(original)), true)
  assert_equal(profiles.read_file(path), original)
  assert_equal(io.open(path .. ".tmp", "r"), nil, "no temporary file is left")

  -- 上書きしても、ほかの組は残る / overwriting keeps the other sets
  local reloaded = profiles.read_file(path)
  profiles.store(reloaded, { monitor("DP-1", OTHER, 3840, 1600, 0, 0, 1) })
  assert_equal(profiles.write_file(path, profiles.serialize(reloaded)), true)
  local final = profiles.read_file(path)
  assert_true(final[profiles.key(desk())] ~= nil, "the first set is still there")
  assert_true(final[profiles.key({ { description = OTHER } })] ~= nil, "the second set is added")
end)

-- Hyprland 0.57 は SIGCHLD に SA_NOCLDWAIT を付けるので、Hyprland の中の os.execute は、コマンドが成功しても
-- nil, "No child processes", 10 を返す。本当に mkdir はするがその値を返す os.execute に差し替えて、保存が通ることを確かめる。
-- Inside Hyprland 0.57 (SA_NOCLDWAIT on SIGCHLD) os.execute returns nil, "No child processes", 10 even on success.
-- Swap in an os.execute that really runs mkdir but returns that, and check that saving still works.
test("os.execute が偽を返しても、ディレクトリができていれば書ける / writes even when os.execute reports failure", function ()
  local real_execute = os.execute
  os.execute = function (command)
    real_execute(command)
    return nil, "No child processes", 10
  end
  local ok, wrote, reason = pcall(profiles.write_file, temp_dir .. "/reaped/hypr/monitor_profiles.lua", "return {}\n")
  os.execute = real_execute
  assert_true(ok, tostring(wrote))
  assert_equal(wrote, true, "write_file failed: " .. tostring(reason))
  assert_equal(profiles.read_file(temp_dir .. "/reaped/hypr/monitor_profiles.lua"), {})
end)

test("ディレクトリを本当に作れないときは nil と理由 / a directory that cannot be made gives nil and a reason", function ()
  -- ふつうのファイルの下にはディレクトリを作れない / no directory can be made under a regular file
  local blocker = temp_dir .. "/blocker"
  local file = assert(io.open(blocker, "w"))
  file:close()
  local wrote, reason = profiles.write_file(blocker .. "/hypr/monitor_profiles.lua", "return {}\n")
  assert_equal(wrote, nil)
  assert_true(reason:find("blocker", 1, true) ~= nil, "the reason names the path")
end)

test("壊れたファイルを読むと nil と理由 / reading a broken file gives nil and a reason", function ()
  local path = temp_dir .. "/broken.lua"
  local file = assert(io.open(path, "w"))
  file:write("return { oops")
  file:close()
  local parsed, reason = profiles.read_file(path)
  assert_equal(parsed, nil)
  assert_true(reason:find("broken.lua", 1, true) ~= nil, "the reason names the file")
end)

-----------------------------
---- 実行 / run the tests ----
-----------------------------

local failures = 0
for _, case in ipairs(tests) do
  local ok, message = pcall(case.fn)
  if ok then
    print("ok   " .. case.name)
  else
    failures = failures + 1
    print("FAIL " .. case.name .. "\n     " .. tostring(message):gsub("\n", "\n     "))
  end
end

-- mktemp -d で作った自分の一時ディレクトリだけを消す / remove only the temporary directory made above
os.execute("rm -rf -- '" .. temp_dir:gsub("'", "'\\''") .. "'")

print(string.format("\n%d tests, %d failures", #tests, failures))
os.exit(failures == 0 and 0 or 1)
