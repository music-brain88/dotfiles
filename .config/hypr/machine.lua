---------------------------------------------------
---- 機械ごとの機能表 / per-machine features ----
---------------------------------------------------
-- 全部の機械に同じ .config/hypr を symlink するので、機械によって有無を変えたい機能はここで決める(#843)。
-- ホスト名で機械を見分け、MACHINES にある行の機能だけを DEFAULTS から変える。
-- MACHINES に無い機械と、ホスト名を読めなかった場合は、すべての機能が DEFAULTS(無効)のままになる。
-- 機能を足すときは、DEFAULTS に無効の既定値を書き、使う機械の行に有効の値を書く。
-- 行の機能名は DEFAULTS にある名前だけを読むので、書き間違えた名前は何も有効にしない。
-- The same .config/hypr is symlinked to every machine, so features that some machines lack are decided here (#843).
-- Machines are told apart by hostname; only the features in a machine's MACHINES row differ from DEFAULTS.
-- Machines missing from MACHINES, and an unreadable hostname, leave every feature at DEFAULTS (disabled).
-- To add a feature, give it a disabled default in DEFAULTS and enable it on the rows of the machines that use it.
-- A name missing from DEFAULTS is ignored, so a typo in a row never enables anything.
--
-- 使う側 / usage:
--   local machine = require("machine")
--   if machine.enabled("animated_wallpaper") then ... end

local M = {}

-- すべての機能の既定値。MACHINES に無い機械はこの値になる。
-- Defaults for every feature; machines missing from MACHINES get exactly these.
local DEFAULTS = {
  -- 背景の層に端末を貼る動く壁紙(scripts/animated_wallpaper.sh)
  -- Animated wallpaper: a terminal on the background layer (scripts/animated_wallpaper.sh)
  animated_wallpaper = false,
}

-- 機械ごとに既定値から変える機能。キーはホスト名(/proc/sys/kernel/hostname の値)。
-- Per-machine overrides of DEFAULTS, keyed by hostname (the value of /proc/sys/kernel/hostname).
local MACHINES = {
  -- デスクトップ機。外付けの GPU があるので動く壁紙を使う
  -- Desktop with a discrete GPU, so it runs the animated wallpaper
  hexagon = { animated_wallpaper = true },
}

-- ホスト名を読む。読めなければ nil。
-- /proc/sys/kernel/hostname はカーネルが今使っている名前、/etc/hostname は起動時に設定される名前で、前者を先に見る。
-- Reads the hostname, or nil when it cannot be read.
-- /proc/sys/kernel/hostname is the name the kernel uses now and /etc/hostname the one set at boot; the former wins.
local function read_hostname()
  for _, path in ipairs({ "/proc/sys/kernel/hostname", "/etc/hostname" }) do
    local file = io.open(path)
    if file then
      local line = file:read("l")
      file:close()
      local name = line and line:match("^%s*(.-)%s*$")
      if name and name ~= "" then
        return name
      end
    end
  end
  return nil
end

-- この機械のホスト名(読めなければ nil) / this machine's hostname, or nil
M.hostname = read_hostname()

-- この機械の機能表。DEFAULTS の各機能に、この機械の行に値があればそれを使う。
-- This machine's features: each feature in DEFAULTS, taken from this machine's row when the row sets it.
M.features = {}
local row = (M.hostname and MACHINES[M.hostname]) or {}
for name, default in pairs(DEFAULTS) do
  if row[name] ~= nil then
    M.features[name] = row[name]
  else
    M.features[name] = default
  end
end

-- 機能 name がこの機械で有効か / whether feature name is enabled on this machine
function M.enabled(name)
  return M.features[name] == true
end

return M
