-----------------------------------------------------------
---- モニターのプロファイル / monitor profiles (#848, #849) ----
-----------------------------------------------------------
-- モニターの並びを機械ローカルのプロファイルに保存し、つないでいる組に合わせて読み出すための純粋なロジック。
-- このモジュールは hl に触らない。hl との糊は monitors.lua が持ち、ここは素の lua で
-- テストできる(tests/monitor_profiles_test.lua、`mise run hypr:monitor-profiles-test`)。
-- Pure logic for saving the monitor layout to a machine-local profile and reading it back for the set of
-- monitors that is connected. This module never touches hl: monitors.lua holds the glue, so this file can be
-- tested with plain lua (tests/monitor_profiles_test.lua, `mise run hypr:monitor-profiles-test`).
--
-- プロファイルのファイルは Lua の表を返す。キーは組の名前、値はその組の各モニターの行:
-- The profile file returns a Lua table keyed by the set, each value listing that set's monitors:
--
--   return {
--     ["Example Corp EX-2400 #SERIAL2\nExample Corp EX-2700 #SERIAL1\nExample Panel 0x0001"] = {
--       monitors = {
--         { description = "Example Corp EX-2400 #SERIAL2", mode = "1920x1080@60.00",
--           position = "0x360", scale = 1, transform = 0, role = "depot" },
--         ...
--       },
--     },
--   }
--
-- 組の名前(キー)は、つないでいる全モニターの description(シリアル込み)を並べ替えて改行でつないだもの。
-- 無効にした内蔵画面も数えるので、フタを閉じても同じ組のままになる。
-- The set's name (key) is the sorted descriptions (serials included) of every connected monitor joined by
-- newlines. A disabled internal panel still counts, so closing the lid keeps the same set.

local M = {}

-- 内蔵画面の出力名は eDP で始まる / the internal panel's output name starts with eDP
M.INTERNAL_PATTERN = "^eDP"

-- 役割と、それぞれが受け持つ 3 つのワークスペースの先頭。並びは割り当ての順序でもある(作業台を先に動かす)。
-- Roles and the first of the three workspaces each one owns; the order is also the assignment order.
M.ROLES = { "workbench", "depot", "spare" }
M.FIRST_WORKSPACE = { workbench = 1, depot = 4, spare = 7 }

-- role の欄に書ける値。none は「ワークスペースを割り当てない」。
-- Values allowed in the role field; none means "assign no workspaces".
M.ROLE_LABELS = {
  workbench = "作業台",
  depot     = "詰め所",
  spare     = "予備",
  none      = "役割なし",
}

-- プロファイルに一致しない出力と、保存時に配置を読めなかった出力に当てる既定の配置
-- Default layout for outputs without a matching profile and for outputs whose layout could not be read
M.DEFAULT_LAYOUT = {
  mode      = "preferred",
  position  = "auto",
  scale     = "auto",
  transform = 0,
}

-- 行に書く項目と、書き出す順序 / the fields of a row, in the order they are written
local ROW_FIELDS = { "description", "mode", "position", "scale", "transform", "role" }

------------------------------------------
---- モニターの一覧 / the monitor list ----
------------------------------------------

-- hl.get_monitors() の要素(userdata で pairs では回せない)から、使う項目だけを素の表に写す。
-- width / height はモードのピクセル数で、scale も回転も掛かっていない(Hyprland 0.57 の m_pixelSize)。
-- Copies the fields in use from an hl.get_monitors() element (userdata that pairs cannot walk) into a plain table.
-- width / height are the mode's pixels, with neither scale nor rotation applied (m_pixelSize in Hyprland 0.57).
function M.snapshot(monitor)
  return {
    name         = monitor.name,
    description  = monitor.description,
    enabled      = monitor.enabled,
    width        = monitor.width,
    height       = monitor.height,
    refresh_rate = monitor.refresh_rate,
    x            = monitor.x,
    y            = monitor.y,
    scale        = monitor.scale,
    transform    = monitor.transform,
  }
end

-- 出力名が内蔵画面のものか / whether the output name is the internal panel's
function M.is_internal(monitor)
  return type(monitor.name) == "string" and monitor.name:match(M.INTERNAL_PATTERN) ~= nil
end

-- つないでいるモニターの一覧を返す。removed には、monitor.removed で渡された出力名を渡す(それ以外のときは nil)。
-- monitor.removed は、抜いたときだけでなく、ルールで出力を無効にしたときにも飛ぶ(Hyprland 0.57 の
-- MonitorRuleManager::ensureMonitorStatus が CMonitor::onDisconnect を呼び、onDisconnect がイベントを出す)。
--   外部モニター: 抜かれたものとして一覧から除く。monitor.removed の時点でまだ一覧に残っていても数えない。
--   内蔵画面(出力名が eDP で始まる): 物理的には抜けないので「無効になった」と読み、enabled を false にして一覧に残す。
--   フタを閉じて無効にした内蔵画面もキーに数える設計なので、フタを閉じても組のキーは変わらない。
-- 外部モニターがルール以外の経路(wdisplays など)で無効にされたときは、抜かれたものとして扱われる(docs の「制約」)。
-- Returns the connected monitors. removed is the output name given by monitor.removed (nil otherwise).
-- monitor.removed fires not only on unplugging but also when a rule disables an output (in Hyprland 0.57,
-- MonitorRuleManager::ensureMonitorStatus calls CMonitor::onDisconnect, which emits the event).
--   External monitors: treated as unplugged and dropped, even if still listed at monitor.removed.
--   The internal panel (output name starting with eDP): it cannot be unplugged, so it is read as "disabled" and
--   kept with enabled = false. A disabled panel counts in the key by design, so closing the lid keeps the set's key.
-- An external monitor disabled by other means than a rule (wdisplays etc.) is treated as unplugged (see the docs).
function M.connected(monitors, removed)
  local list = {}
  for _, monitor in ipairs(monitors) do
    if removed == nil or monitor.name ~= removed then
      list[#list + 1] = monitor
    elseif M.is_internal(monitor) then
      local disabled = {}
      for key, value in pairs(monitor) do
        disabled[key] = value
      end
      disabled.enabled = false
      list[#list + 1] = disabled
    end
  end
  return list
end

-- 組の名前(プロファイルのキー)。description を並べ替えてつなぐので、つないだ順序やポートに依らない。
-- EDID の文字列は改行で終わり、description に改行は入らないので、改行を区切りにすれば別の組と同じ名前にならない。
-- The set's name (the profile key). Descriptions are sorted before joining, so it depends on neither the order
-- nor the ports. EDID strings end at a newline, so descriptions hold none and the separator cannot collide.
function M.key(monitors)
  local descriptions = {}
  for _, monitor in ipairs(monitors) do
    descriptions[#descriptions + 1] = monitor.description or ""
  end
  table.sort(descriptions)
  return table.concat(descriptions, "\n")
end

-- hl.monitor と hl.workspace_rule に渡す出力の指定。desc: は description の前方一致で、ポートが変わっても崩れない。
-- description が空のモニターに desc: を使うと全モニターに一致してしまうので、そのときは出力名を使う。
-- The output selector for hl.monitor and hl.workspace_rule. desc: is a description prefix match that survives
-- port changes; an empty description would match every monitor, so the output name is used instead.
function M.selector(monitor)
  if type(monitor.description) == "string" and monitor.description ~= "" then
    return "desc:" .. monitor.description
  end
  return monitor.name
end

------------------------------------------
---- 保存先 / where the file lives ----
------------------------------------------

-- プロファイルのファイルのパス。XDG_STATE_HOME があればその配下、無ければ ~/.local/state の配下。
-- XDG Base Directory の決まりどおり、絶対パスでない XDG_STATE_HOME は無いものとして扱う。getenv は os.getenv を渡す。
-- The profile file's path: under XDG_STATE_HOME when set, else under ~/.local/state. As the XDG Base Directory
-- spec says, a relative XDG_STATE_HOME is ignored. Pass os.getenv as getenv.
function M.profile_path(getenv)
  local state_home = getenv("XDG_STATE_HOME")
  if type(state_home) ~= "string" or state_home:sub(1, 1) ~= "/" then
    state_home = (getenv("HOME") or "") .. "/.local/state"
  end
  return state_home .. "/hypr/monitor_profiles.lua"
end

--------------------------------------------
---- 役割の自動割り当て / automatic roles ----
--------------------------------------------

-- 保存時に振る役割を、description から役割への表で返す。
--   外部モニター: 広い順(モードのピクセル数)に作業台、詰め所。内蔵画面が無ければ 3 枚目は予備、残りは none。
--   内蔵画面: 外部モニターがあれば予備、無ければ作業台。
-- 同じ広さの外部モニターは description の順に並べ、何度保存しても同じ結果にする。
-- Returns the roles given on save, as a table from description to role.
--   External monitors: workbench, then depot, widest (mode pixels) first; the third is spare when there is no
--   internal panel, and the rest get none.
--   Internal panel: spare when an external monitor is present, otherwise workbench.
-- Externals of equal size are ordered by description, so saving twice gives the same result.
function M.auto_roles(monitors)
  local externals, internals = {}, {}
  for _, monitor in ipairs(monitors) do
    if M.is_internal(monitor) then
      internals[#internals + 1] = monitor
    else
      externals[#externals + 1] = monitor
    end
  end
  table.sort(externals, function (a, b)
    local area_a = (a.width or 0) * (a.height or 0)
    local area_b = (b.width or 0) * (b.height or 0)
    if area_a ~= area_b then
      return area_a > area_b
    end
    return (a.description or "") < (b.description or "")
  end)

  local external_roles = { "workbench", "depot" }
  if #internals == 0 then
    external_roles[3] = "spare"
  end

  local roles = {}
  for index, monitor in ipairs(externals) do
    roles[monitor.description] = external_roles[index] or "none"
  end
  for index, monitor in ipairs(internals) do
    if index > 1 then
      roles[monitor.description] = "none"
    elseif #externals > 0 then
      roles[monitor.description] = "spare"
    else
      roles[monitor.description] = "workbench"
    end
  end
  return roles
end

-------------------------------
---- 保存 / saving a set ----
-------------------------------

-- いまの組を保存できるか。できなければ nil と理由を返す。
-- description が空のモニターは desc: で指せず、同じ description のモニターが 2 枚あると行を見分けられない。
-- Whether the current set can be saved; returns nil and the reason when it cannot. A monitor with an empty
-- description cannot be addressed with desc:, and two monitors sharing a description cannot be told apart.
function M.check_saveable(monitors)
  if #monitors == 0 then
    return nil, "つないでいるモニターが無い / no monitor is connected"
  end
  local seen = {}
  for _, monitor in ipairs(monitors) do
    local description = monitor.description
    if type(description) ~= "string" or description == "" then
      return nil, string.format("%s の description が空 / %s has an empty description",
        tostring(monitor.name), tostring(monitor.name))
    end
    if seen[description] then
      return nil, string.format("%s と %s の description が同じ / %s and %s share a description",
        seen[description], tostring(monitor.name), seen[description], tostring(monitor.name))
    end
    seen[description] = tostring(monitor.name)
  end
  return true
end

-- モードの文字列 "幅x高さ@リフレッシュレート"。Hyprland はいちばん近いモードを選び、1 Hz 未満のずれは同じとみなす。
-- The mode string "WIDTHxHEIGHT@RATE"; Hyprland picks the closest mode and treats a gap below 1 Hz as equal.
local function format_mode(monitor)
  if type(monitor.width) ~= "number" or type(monitor.height) ~= "number" or monitor.width <= 0 or monitor.height <= 0 then
    return M.DEFAULT_LAYOUT.mode
  end
  if type(monitor.refresh_rate) == "number" and monitor.refresh_rate > 0 then
    return string.format("%dx%d@%.2f", monitor.width, monitor.height, monitor.refresh_rate)
  end
  return string.format("%dx%d", monitor.width, monitor.height)
end

-- いまの組の行を作る。old_entry はその組の保存済みのエントリ(無ければ nil)。
-- 有効なモニターは今の配置を読む。無効なモニター(フタを閉じた内蔵画面など)は配置を読めないので、
-- 保存済みの行があればその配置を残し、無ければ既定の配置にする。
-- 役割は、保存済みの行にあればそれを保ち(利用者が手で直した役割を、並びの保存で消さない)、無ければ自動で振る。
-- Builds the rows of the current set; old_entry is the set's saved entry, or nil.
-- Enabled monitors take their current layout. A disabled one (e.g. the panel with the lid closed) has no layout
-- to read, so its saved row's layout is kept, or the default layout is used when there is none.
-- A role in the saved row is kept (re-saving the layout never drops a role fixed by hand); otherwise it is assigned.
function M.build_entry(monitors, old_entry)
  local old_rows = {}
  if type(old_entry) == "table" and type(old_entry.monitors) == "table" then
    for _, row in ipairs(old_entry.monitors) do
      old_rows[row.description] = row
    end
  end
  local auto = M.auto_roles(monitors)

  local rows = {}
  for _, monitor in ipairs(monitors) do
    local old = old_rows[monitor.description]
    local row = { description = monitor.description }
    if monitor.enabled then
      row.mode      = format_mode(monitor)
      row.position  = string.format("%dx%d", monitor.x or 0, monitor.y or 0)
      row.scale     = monitor.scale or M.DEFAULT_LAYOUT.scale
      row.transform = monitor.transform or M.DEFAULT_LAYOUT.transform
    elseif old then
      row.mode      = old.mode
      row.position  = old.position
      row.scale     = old.scale
      row.transform = old.transform
    else
      row.mode      = M.DEFAULT_LAYOUT.mode
      row.position  = M.DEFAULT_LAYOUT.position
      row.scale     = M.DEFAULT_LAYOUT.scale
      row.transform = M.DEFAULT_LAYOUT.transform
    end
    row.role = (old and old.role) or auto[monitor.description]
    rows[#rows + 1] = row
  end
  table.sort(rows, function (a, b) return a.description < b.description end)
  return { monitors = rows }
end

-- profiles のうち、いまの組のエントリだけを作り直す。ほかの組のエントリには触らない。組の名前と新しいエントリを返す。
-- Rebuilds only the current set's entry in profiles, leaving other sets alone; returns the key and the new entry.
function M.store(profiles, monitors)
  local key = M.key(monitors)
  local entry = M.build_entry(monitors, profiles[key])
  profiles[key] = entry
  return key, entry
end

------------------------------------------------
---- 書き出しと読み込み / writing and reading ----
------------------------------------------------

-- 文字列を Lua の文字列リテラルにする。%q は引用符・バックスラッシュ・制御文字を逃がす。
-- %q は改行を「バックスラッシュ + 改行」で書くので、読みやすい \n に置き換える(どちらも同じ文字列として読める)。
-- Turns a string into a Lua string literal; %q escapes quotes, backslashes and control characters.
-- %q writes a newline as backslash + newline, which is replaced with the more readable \n (both read back the same).
local function quote(text)
  return (string.format("%q", text):gsub("\\\n", "\\n"))
end

-- 数を、読み戻すと同じ値になるいちばん短い 10 進の表記にする(1.5 は "1.5"、整数は整数のまま)。
-- %q は小数を 16 進で書き、利用者が読めないので使わない。
-- Writes a number in the shortest decimal form that reads back to the same value (1.5 stays "1.5", integers stay
-- integers). %q is not used because it writes floats in hexadecimal, which people cannot read.
local function format_number(number)
  if math.type(number) == "integer" then
    return tostring(number)
  end
  if number ~= number or number == math.huge or number == -math.huge then
    error("monitor_profiles: cannot write a non-finite number")
  end
  for digits = 1, 17 do
    local text = string.format("%." .. digits .. "g", number)
    if tonumber(text) == number then
      return text
    end
  end
  return string.format("%.17g", number)
end

local function format_value(value)
  if type(value) == "string" then
    return quote(value)
  elseif type(value) == "number" then
    return format_number(value)
  end
  error("monitor_profiles: cannot write a value of type " .. type(value))
end

-- ファイルの先頭に付ける説明 / the explanation written at the top of the file
local HEADER = [[
-- Hyprland のモニターのプロファイル(.config/hypr/monitors.lua が保存のキーで書く)。
-- 組ごとの並びは、wdisplays で動かしてから保存のキー(Super + Ctrl + Shift + M)で上書きする。
-- role は手で書き換えてよい: workbench(作業台 ws1〜3) / depot(詰め所 ws4〜6) / spare(予備 ws7〜9) / none。
-- 書き換えたら `hyprctl reload` で読み直す。並びを保存し直しても、書き換えた role は残る。
-- Hyprland monitor profiles, written by the save key in .config/hypr/monitors.lua.
-- Arrange a set with wdisplays, then press the save key (Super + Ctrl + Shift + M) to overwrite its entry.
-- role may be edited by hand: workbench (ws1-3) / depot (ws4-6) / spare (ws7-9) / none.
-- Run `hyprctl reload` after editing; re-saving the layout keeps an edited role.
]]

-- プロファイルの表を Lua のソースにする。組もモニターも名前の順に並べるので、同じ表からは同じ文字列ができる。
-- Turns the profiles into Lua source. Sets and monitors are sorted, so the same table always gives the same text.
function M.serialize(profiles)
  local keys = {}
  for key in pairs(profiles) do
    keys[#keys + 1] = key
  end
  table.sort(keys)

  local lines = { HEADER .. "return {" }
  for _, key in ipairs(keys) do
    lines[#lines + 1] = "  [" .. quote(key) .. "] = {"
    lines[#lines + 1] = "    monitors = {"
    for _, row in ipairs(profiles[key].monitors) do
      lines[#lines + 1] = "      {"
      for _, field in ipairs(ROW_FIELDS) do
        if row[field] ~= nil then
          lines[#lines + 1] = string.format("        %-11s = %s,", field, format_value(row[field]))
        end
      end
      lines[#lines + 1] = "      },"
    end
    lines[#lines + 1] = "    },"
    lines[#lines + 1] = "  },"
  end
  lines[#lines + 1] = "}"
  return table.concat(lines, "\n") .. "\n"
end

-- エラーの文言に入れる組の名前。改行を見やすい区切りに替える。
-- The set's name as it appears in error messages, with the newlines replaced by a visible separator.
local function key_label(key)
  return "[" .. tostring(key):gsub("\n", " + ") .. "]"
end

-- 行の値の検査。Hyprland は、hl.monitor に渡した値が誤っていても例外を出さず、誤りを記録して残りの項目だけを
-- 更新したルールを登録する(Hyprland 0.57 の hlMonitor)。そのため、誤った値は読み込みの時点で落とし、
-- ファイル全体を壊れたものとして扱う(通知を出して既定の配置で続ける)。受け付ける形は、Hyprland 0.57 の
-- CMonitorRuleParser(parseMode / parsePosition / parseScale)が受け付ける形のうち、行に書いてよいものに絞った。
-- Row value checks. Hyprland never throws on a bad hl.monitor value: it records an error and registers the rule
-- with the remaining fields updated (hlMonitor in Hyprland 0.57). Bad values are therefore rejected on load and
-- the whole file is treated as broken (a notification, then the default layout). The accepted forms are the subset
-- of what Hyprland 0.57's CMonitorRuleParser (parseMode / parsePosition / parseScale) takes that a row may hold.

-- mode の語。Hyprland は前方一致で見るが、行には語そのものだけを書く。modeline は受け付けない。
-- Mode keywords; Hyprland matches prefixes, but a row must hold the exact word. Modelines are not accepted.
M.MODE_WORDS = { "preferred", "highrr", "highres", "maxwidth" }

-- position の語 / position keywords
M.POSITION_WORDS = {
  "auto", "auto-right", "auto-left", "auto-up", "auto-down",
  "auto-center-right", "auto-center-left", "auto-center-up", "auto-center-down",
}

-- scale の範囲。下限は Hyprland の parseScale が拒む 0.25 未満に合わせる。Hyprland に上限は無いので、上限 10 は
-- 書き間違い(1.5 を 15 と書くなど)を拾うためにこのモジュールが置いたもの。
-- The scale range. The minimum matches parseScale, which rejects values below 0.25. Hyprland has no maximum;
-- 10 is this module's own cap to catch typos (15 for 1.5, say).
M.SCALE_MIN = 0.25
M.SCALE_MAX = 10

local function word_set(words)
  local set = {}
  for _, word in ipairs(words) do
    set[word] = true
  end
  return set
end
local MODE_WORD_SET = word_set(M.MODE_WORDS)
local POSITION_WORD_SET = word_set(M.POSITION_WORDS)

-- Hyprland は数を stoi で読むので、int の範囲に収まる整数だけを受け付ける
-- Hyprland reads the numbers with stoi, so only integers that fit an int are accepted
local INT_MAX = 2147483647
local function fits_int(text)
  local number = tonumber(text)
  return number ~= nil and number >= -INT_MAX - 1 and number <= INT_MAX
end

-- mode: 語、"幅x高さ"、"幅x高さ@リフレッシュレート"(保存の処理が書く形)。幅・高さ・リフレッシュレートは正の数。
-- mode: a keyword, "WIDTHxHEIGHT" or "WIDTHxHEIGHT@RATE" (the form the save writes); all three must be positive.
function M.valid_mode(mode)
  if type(mode) ~= "string" then
    return false
  end
  if MODE_WORD_SET[mode] then
    return true
  end
  local width, height, rate = mode:match("^(%d+)x(%d+)@(%d+%.?%d*)$")
  if width == nil then
    width, height = mode:match("^(%d+)x(%d+)$")
  end
  if width == nil or not fits_int(width) or not fits_int(height) then
    return false
  end
  return tonumber(width) > 0 and tonumber(height) > 0 and (rate == nil or tonumber(rate) > 0)
end

-- position: 語、または "整数x整数"(負の数を許す)。
-- position: a keyword, or "INTxINT" (negative numbers allowed).
function M.valid_position(position)
  if type(position) ~= "string" then
    return false
  end
  if POSITION_WORD_SET[position] then
    return true
  end
  local x, y = position:match("^(%-?%d+)x(%-?%d+)$")
  return x ~= nil and fits_int(x) and fits_int(y)
end

-- scale: "auto"、または SCALE_MIN 以上 SCALE_MAX 以下の数 / scale: "auto", or a number in [SCALE_MIN, SCALE_MAX]
function M.valid_scale(scale)
  if scale == "auto" then
    return true
  end
  return type(scale) == "number" and scale >= M.SCALE_MIN and scale <= M.SCALE_MAX
end

-- 読み込んだ表の形を確かめる。おかしければ nil と理由を返す。
-- Checks the shape of a loaded table; returns nil and the reason when it is wrong.
local function validate(profiles)
  if type(profiles) ~= "table" then
    return nil, "ファイルが表を返さない / the file does not return a table"
  end
  for key, entry in pairs(profiles) do
    local where = key_label(key)
    if type(key) ~= "string" then
      return nil, where .. ": キーが文字列ではない / key is not a string"
    end
    if type(entry) ~= "table" or type(entry.monitors) ~= "table" or #entry.monitors == 0 then
      return nil, where .. ": monitors の一覧が無い / no monitors list"
    end
    for index, row in ipairs(entry.monitors) do
      local at = string.format("%s monitors[%d]", where, index)
      if type(row) ~= "table" then
        return nil, at .. ": 行が表ではない / row is not a table"
      end
      if type(row.description) ~= "string" or row.description == "" then
        return nil, at .. ": description が無い / description is missing"
      end
      if not M.valid_mode(row.mode) then
        return nil, at .. ": mode は preferred / highrr / highres / maxwidth / 幅x高さ / 幅x高さ@レート のどれか"
          .. " / mode must be a keyword, WIDTHxHEIGHT or WIDTHxHEIGHT@RATE"
      end
      if not M.valid_position(row.position) then
        return nil, at .. ": position は auto などの語か 整数x整数 / position must be an auto keyword or INTxINT"
      end
      if not M.valid_scale(row.scale) then
        return nil, string.format("%s: scale は \"auto\" か %g〜%g の数 / scale must be \"auto\" or a number from %g to %g",
          at, M.SCALE_MIN, M.SCALE_MAX, M.SCALE_MIN, M.SCALE_MAX)
      end
      if row.transform ~= nil and (math.type(row.transform) ~= "integer" or row.transform < 0 or row.transform > 7) then
        return nil, at .. ": transform は 0〜7 の整数 / transform must be an integer from 0 to 7"
      end
      if row.role ~= nil and M.ROLE_LABELS[row.role] == nil then
        return nil, at .. ": role は workbench / depot / spare / none のどれか / role must be workbench, depot, spare or none"
      end
    end
    -- キーと行の description がずれていると、そのエントリは決して一致しないので、書き間違いとして知らせる
    -- A key that disagrees with its rows' descriptions could never match, so report it as a mistake
    if M.key(entry.monitors) ~= key then
      return nil, where .. ": キーと行の description が合わない / the key does not match the rows' descriptions"
    end
  end
  return profiles
end

-- Lua のソースからプロファイルを読む。壊れていれば nil と理由を返す。
-- テキストのチャンクだけを受け付け(mode "t")、空の環境で実行するので、ファイルからは os も io も呼べない。
-- Reads profiles from Lua source; returns nil and the reason when it is broken. Only text chunks are accepted
-- (mode "t") and they run in an empty environment, so the file can call neither os nor io.
function M.parse(source, chunkname)
  local chunk, load_error = load(source, chunkname or "=monitor_profiles", "t", {})
  if chunk == nil then
    return nil, load_error
  end
  local ok, result = pcall(chunk)
  if not ok then
    return nil, tostring(result)
  end
  return validate(result)
end

-- ファイルからプロファイルを読む。ファイルが無いのは正常で、空の表を返す。開けない・壊れているときは nil と理由を返す。
-- Reads profiles from a file. A missing file is normal and gives an empty table; a file that cannot be opened or
-- is broken gives nil and the reason.
local ENOENT = 2

function M.read_file(path)
  local file, open_error, code = io.open(path, "r")
  if file == nil then
    if code == ENOENT then
      return {}
    end
    return nil, open_error
  end
  local source = file:read("a")
  file:close()
  if source == nil then
    return nil, path .. ": 読めない / cannot be read"
  end
  return M.parse(source, "@" .. path)
end

-- シェルの引数として安全に渡せるよう、単一引用符で囲む / single-quotes a string for the shell
local function shell_quote(text)
  return "'" .. text:gsub("'", "'\\''") .. "'"
end

-- source を path に書く。同じディレクトリの一時ファイルに書いてから rename するので、
-- 書きかけのファイルが読まれることは無い。ディレクトリが無ければ作る。失敗したら nil と理由を返す。
-- Writes source to path via a temporary file in the same directory and a rename, so a half-written file is
-- never read. Creates the directory when missing; returns nil and the reason on failure.
--
-- mkdir の成否は os.execute の戻り値で判定せず、一時ファイルを開き直せたかで決める。Hyprland 0.57 は起動時に
-- SIGCHLD へ SA_NOCLDWAIT を付ける(src/main.cpp の reapZombieChildrenAutomatically)ので、終わった子プロセスは
-- 自動で回収される。そのため os.execute の中の waitpid は、子が終わるまで待ってから ECHILD で失敗し、
-- コマンドが成功しても os.execute は nil, "No child processes", 10 を返す(wait(2) の NOTES)。
-- waitpid は子が終わるまで待つので、os.execute が戻った時点で mkdir は終わっている。
-- The success of mkdir is decided by reopening the temporary file, not by os.execute's return value. Hyprland 0.57
-- sets SA_NOCLDWAIT on SIGCHLD at startup (reapZombieChildrenAutomatically in src/main.cpp), so finished children
-- are reaped automatically: the waitpid inside os.execute waits for the child to end and then fails with ECHILD,
-- and os.execute returns nil, "No child processes", 10 even when the command succeeded (see NOTES in wait(2)).
-- Since waitpid waits for the child to end, mkdir has finished by the time os.execute returns.
function M.write_file(path, source)
  local directory = path:match("^(.*)/[^/]*$")
  local temporary = path .. ".tmp"

  local file = io.open(temporary, "w")
  if file == nil and directory ~= nil and directory ~= "" then
    os.execute("mkdir -p -- " .. shell_quote(directory))
    file = io.open(temporary, "w")
  end
  if file == nil then
    return nil, temporary .. ": 書き込めない(ディレクトリを作れないか、書き込む権限が無い)"
      .. " / cannot be written (the directory cannot be created, or no write permission)"
  end

  local written, write_error = file:write(source)
  local closed, close_error = file:close()
  if not written or not closed then
    os.remove(temporary)
    return nil, tostring(write_error or close_error)
  end
  local renamed, rename_error = os.rename(temporary, path)
  if not renamed then
    os.remove(temporary)
    return nil, tostring(rename_error)
  end
  return true
end

------------------------------------
---- 適用 / applying a profile ----
------------------------------------

-- 組の名前に完全一致するエントリを返す。一部だけ一致する組(3 枚のうち 2 枚など)には当てない。
-- 3 枚の組の座標を 2 枚に当てると、画面が離れて配置されるからである。
-- Returns the entry whose key matches exactly. A set that only partly matches (two of three, say) gets nothing,
-- because three-monitor coordinates applied to two monitors leave the screens apart.
function M.find(profiles, key)
  local entry = profiles[key]
  if type(entry) == "table" then
    return entry
  end
  return nil
end

-- hl.monitor は、同じ output の既存のルールを写してから、渡した項目だけを更新する(Hyprland 0.57 の hlMonitor)。
-- 渡さない項目は前のルールの値が残るので、行のルールと既定に戻すルールには transform を必ず入れる。
-- transform を省いた行(手で書いた行)では既定の 0 を入れ、前の組の回転が残らないようにする。
-- disabled は渡さない。内蔵画面の disabled はフタの処理(monitors.lua の sync_internal_panel)が毎回明示する。
-- hl.monitor copies the existing rule of the same output and only updates the fields passed (hlMonitor in
-- Hyprland 0.57). Fields left out keep the previous rule's values, so row rules and default rules always pass
-- transform; a row without transform (written by hand) gets the default 0 so an old rotation cannot linger.
-- disabled is not passed: the lid handling (sync_internal_panel in monitors.lua) states it every time.

-- 行から hl.monitor に渡すルールを作る / builds the hl.monitor rule for a row
local function rule_from_row(row)
  return {
    output    = "desc:" .. row.description,
    mode      = row.mode,
    position  = row.position,
    scale     = row.scale,
    transform = row.transform or M.DEFAULT_LAYOUT.transform,
  }
end

-- エントリの各モニターに当てるルールの一覧 / the rules to apply to each monitor of an entry
function M.monitor_rules(entry)
  local rules = {}
  for _, row in ipairs(entry.monitors) do
    rules[#rules + 1] = rule_from_row(row)
  end
  return rules
end

-- output に既定の配置を当てるルール。transform も入れるので、前の組で回転していたモニターも回転が戻る。
-- A rule giving output the default layout; transform is included, so a monitor rotated in the previous set is
-- turned back too.
function M.default_rule(output)
  return {
    output    = output,
    mode      = M.DEFAULT_LAYOUT.mode,
    position  = M.DEFAULT_LAYOUT.position,
    scale     = M.DEFAULT_LAYOUT.scale,
    transform = M.DEFAULT_LAYOUT.transform,
  }
end

-- 本物の出力か。名前が無いものと、Hyprland がモニターが 1 枚も無いときに置く予備の出力(FALLBACK)は数えない。
-- Whether this is a real output: unnamed ones and FALLBACK, the placeholder Hyprland keeps when no monitor is
-- left, do not count.
M.FALLBACK_NAME = "FALLBACK"
function M.is_real_output(monitor)
  return type(monitor.name) == "string" and monitor.name ~= "" and monitor.name ~= M.FALLBACK_NAME
end

-- 画面が真っ暗か: 本物の出力がつながっているのに、有効なものが 1 枚も無い。
-- 出力が 1 つもつながっていないとき(全部抜いた)は真っ暗とは数えない。有効にできる相手が無いからである。
-- Whether the screen is dark: real outputs are connected, yet none is enabled. No connected output at all
-- (everything unplugged) does not count, as there is nothing to enable.
function M.is_dark(monitors)
  local connected = 0
  for _, monitor in ipairs(monitors) do
    if M.is_real_output(monitor) then
      if monitor.enabled then
        return false
      end
      connected = connected + 1
    end
  end
  return connected > 0
end

-- 救出のときに当てるルールの一覧。つないでいる全部の出力(無効なものを含む)を、出力名で指して既定の配置で有効にする。
-- 出力名で指すのは、description が空の出力や、プロファイルに行が無い出力にも届かせるためである。
-- disabled = false を明示する。hl.monitor は同じ output の既存のルールを写してから更新するので、省くと前の値が残る。
-- The rules applied on rescue: every connected output (disabled ones included), addressed by name, enabled with
-- the default layout. Names reach outputs with an empty description or without a profile row. disabled = false is
-- explicit because hl.monitor copies the same output's existing rule first, so an omitted field keeps its old value.
function M.rescue_rules(monitors)
  local rules = {}
  for _, monitor in ipairs(monitors) do
    if M.is_real_output(monitor) then
      local rule = M.default_rule(monitor.name)
      rule.disabled = false
      rules[#rules + 1] = rule
    end
  end
  return rules
end

-- 内蔵画面に当てるルール。内蔵画面が無ければ nil。
-- entry(いま当てているエントリ)に内蔵画面の行があればその行のルール、無ければ出力名に既定の配置を当てるルール。
-- 同じ output の文字列で宣言し直すとルールが置き換わるので、フタを開けたときに配置と scale が行のとおりに戻る。
-- The rule for the internal panel, or nil without one: its row in entry (the entry in effect) when present,
-- else the default layout under the output name. Re-declaring the same output string replaces the rule,
-- so opening the lid restores the row's position and scale.
function M.internal_rule(entry, monitors)
  for _, monitor in ipairs(monitors) do
    if M.is_internal(monitor) then
      if entry ~= nil then
        for _, row in ipairs(entry.monitors) do
          if row.description == monitor.description then
            return rule_from_row(row)
          end
        end
      end
      return M.default_rule(monitor.name)
    end
  end
  return nil
end

-- 役割ごとに、ワークスペースを割り当てる出力の指定を返す。2 つ目の戻り値は、役割を持つ有効なモニターの枚数。
--   一致するエントリがある: 行の role に従う。同じ役割の行が 2 つあれば、ファイルで先にある行が取る
--   (保存の処理が書いたファイルでは description の順)。
--   一致が無く、内蔵画面がある: ノート PC 単体と同じく、内蔵画面が作業台(詰め所と予備は割り当てない)。
--   一致が無く、内蔵画面も無い(デスクトップ機): nil を返し、役割のルールには触らない。
-- Returns, per role, the output selector that gets its workspaces; the second value counts the enabled monitors
-- that hold a role.
--   A matching entry: follow the rows' roles. When two rows share a role, the row earlier in the file wins
--   (description order in a file written by the save).
--   No match but an internal panel: like a lone laptop, the panel is the workbench (no depot, no spares).
--   No match and no internal panel (a desktop): returns nil and leaves the role rules alone.
function M.resolve_roles(entry, monitors)
  if entry ~= nil then
    local by_description = {}
    for _, monitor in ipairs(monitors) do
      by_description[monitor.description] = monitor
    end
    local assigned, enabled_count = {}, 0
    for _, row in ipairs(entry.monitors) do
      local monitor = by_description[row.description]
      if monitor ~= nil and M.FIRST_WORKSPACE[row.role] ~= nil and assigned[row.role] == nil then
        assigned[row.role] = "desc:" .. row.description
        if monitor.enabled then
          enabled_count = enabled_count + 1
        end
      end
    end
    return assigned, enabled_count
  end

  for _, monitor in ipairs(monitors) do
    if M.is_internal(monitor) then
      return { workbench = M.selector(monitor) }, monitor.enabled and 1 or 0
    end
  end
  return nil, 0
end

-- 役割のワークスペースのルールを、番号ごとの handle で宣言する係を作る。declare には hl.workspace_rule を渡す
-- (hl に触らないよう引数で受け取るので、テストでは偽の declare を渡せる)。返す表の assign(first, monitor, enabled) は、
-- first から 3 つのワークスペースを monitor に割り当てる(先頭をそのモニターが最初に表示するワークスペースにする)。
-- Hyprland 0.57 の hl.workspace_rule は、同じ番号の「有効な」ルールだけを探して上書きし(WorkspaceRuleManager の
-- replaceOrAdd)、見つからなければ新しいルールを足す。そのため、無効にしたルールを宣言し直して無効にすると、
-- 呼ぶたびに無効なルールが 1 つずつ増える。この係は次のようにして、割り当て直してもルールの数を増やさない。
--   無効にする: 宣言し直さず、持っている handle の set_enabled(false) だけを呼ぶ。一度も宣言していなければ何もしない
--   (無効なルールは Hyprland も hyprtasking も無いものとして扱うので、宣言しないのと同じ)。
--   有効にする: 無効にしてあった handle を先に set_enabled(true) で有効へ戻し、それから宣言する。宣言はその handle を
--   見つけて上書きする。set_enabled は反映を次の更新まで遅らせるので、戻した直後の古い割り当てが当たることは無い。
-- モニターの割り当ては空文字で上書きしても外れないので、「どのモニターにも割り当てない」は無効化で表す。
-- Builds the declarer of the role workspace rules, keeping a handle per workspace number. Pass hl.workspace_rule as
-- declare (taken as an argument so this module never touches hl and tests can pass a fake). The returned table's
-- assign(first, monitor, enabled) gives monitor the three workspaces from first (first is what it shows first).
-- In Hyprland 0.57, hl.workspace_rule only looks for an *enabled* rule of the same number to update
-- (WorkspaceRuleManager::replaceOrAdd) and adds a new rule otherwise, so re-declaring and disabling a disabled rule
-- adds one more disabled rule on every call. This declarer never grows the rule list:
--   disable: call set_enabled(false) on the handle without re-declaring; do nothing if never declared
--   (Hyprland and hyprtasking ignore disabled rules, so that equals not declaring them).
--   enable: first turn a disabled handle back on with set_enabled(true), then declare, which finds and updates it.
--   set_enabled defers its effect to the next refresh, so the old assignment never applies in between.
-- An empty monitor string does not clear an assignment, so "assigned to no monitor" is expressed by disabling.
function M.workspace_rules(declare)
  local handles = {}
  local rules = {}
  function rules.assign(first, monitor, enabled)
    for id = first, first + 2 do
      local handle = handles[id]
      if enabled then
        if handle ~= nil then
          handle:set_enabled(true)
        end
        handles[id] = declare({
          workspace  = tostring(id),
          monitor    = monitor,
          default    = id == first,
          persistent = true,
        })
      elseif handle ~= nil then
        handle:set_enabled(false)
      end
    end
  end
  return rules
end

-- 俯瞰(hyprtasking)のマスの数。役割を持つ有効なモニターが 2 枚以上なら、各モニターが 3 つずつ持つので 1 行 3 列。
-- そうでなければ作業台と詰め所が同じ画面に乗るので、plugins.lua の既定と同じ 3 行 2 列。
-- The overview (hyprtasking) slot count: 1 row x 3 columns when at least two enabled monitors hold a role (three
-- workspaces each), otherwise the plugins.lua default of 3 x 2, as the workbench and the depot share one screen.
function M.overview_grid(enabled_count)
  if enabled_count >= 2 then
    return 1, 3
  end
  return 3, 2
end

-- 保存したときの通知の文言。組の枚数と、各モニターの出力名と役割を並べる。
-- The notification text after a save: the size of the set, then each monitor's output name and role.
function M.summary(entry, monitors)
  local names = {}
  for _, monitor in ipairs(monitors) do
    names[monitor.description] = monitor.name
  end
  local japanese, english = {}, {}
  for _, row in ipairs(entry.monitors) do
    local name = names[row.description] or row.description
    local role = row.role or "none"
    japanese[#japanese + 1] = string.format("%s = %s", name, M.ROLE_LABELS[role] or role)
    english[#english + 1] = string.format("%s = %s", name, role)
  end
  return string.format("モニター %d 枚の組の並びを保存した: %s / Saved the layout of a %d-monitor set: %s",
    #entry.monitors, table.concat(japanese, ", "), #entry.monitors, table.concat(english, ", "))
end

return M
