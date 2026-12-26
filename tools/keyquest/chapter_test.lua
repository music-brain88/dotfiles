-- Headless check: every scene of a chapter can be cleared with a known key sequence.
-- headless の確認: 章のすべての場面が、既知のキー列でクリアできることを確かめる
--
-- Usage / 使い方: nvim --headless -u NONE -l tools/keyquest/chapter_test.lua <repo_root>
local repo_root = arg[1] or vim.fn.getcwd()
vim.opt.runtimepath:prepend(repo_root .. '/.config/nvim')

local engine = require('keyquest.engine')

-- One solution per scene. Other key sequences may clear a scene too.
-- 場面ごとの解の一例。ほかのキー列でクリアできてもよい
local solutions = {
  ['01_awakening'] = { '4j10l', '6w', '$', 'G' },
}

local failed = false

local function feed(keys)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), 'x', false)
  -- Let the scheduled judge run. / 予約された判定を走らせる
  vim.wait(50)
end

for name, keys_list in pairs(solutions) do
  local chapter = require('keyquest.chapters.' .. name)
  assert(#keys_list == #chapter.scenes, name .. ': 解の数と場面の数が合わない')
  engine.start(chapter, { advance_delay = 0 })
  for index, keys in ipairs(keys_list) do
    local before = engine.status()
    if before.index ~= index then
      failed = true
      io.stdout:write(string.format('FAIL %s 場面 %d: 場面 %d にいる\n', name, index, before.index))
      break
    end
    feed(keys)
    local after = engine.status()
    local cleared = after == nil or after.index > index or (index == #keys_list and after.cleared)
    io.stdout:write(string.format('%s %s 場面 %d (%s)\n', cleared and 'ok  ' or 'FAIL', name, index, keys))
    failed = failed or not cleared
  end
  engine.stop()
end

-- Regression checks for interruptions in the middle of a scene.
-- 場面の途中で割り込まれたときの回帰の確認
local function expect(label, ok)
  io.stdout:write(string.format('%s %s\n', ok and 'ok  ' or 'FAIL', label))
  failed = failed or not ok
end

local chapter = require('keyquest.chapters.01_awakening')

-- A retry during the delay must cancel the pending advance.
-- 待ちの間のやり直しは、予約された進行を取り消す
engine.start(chapter, { advance_delay = 150 })
feed('4j10l')
engine.retry()
vim.wait(400)
local status = engine.status()
expect('待ちの間に retry しても場面 1 のまま', status.index == 1 and not status.cleared)
engine.stop()

-- A retry after the chapter is finished can be cleared again.
-- 章を終えた後のやり直しも、もう一度クリアできる
engine.start(chapter, { advance_delay = 0 })
for _, keys in ipairs(solutions['01_awakening']) do
  feed(keys)
end
engine.retry()
expect('章を終えた後の retry で未クリアに戻る', engine.status().cleared == false)
feed('G')
expect('retry した最後の場面をもう一度クリアできる', engine.status().cleared == true)
engine.stop()

-- Replacing the work buffer ends the game instead of raising errors.
-- 作業のバッファを別のものに替えたら、エラーを出さずにゲームを終える
engine.start(chapter, { advance_delay = 0 })
vim.cmd('enew')
local ok = pcall(engine.check)
expect('作業のバッファが替わったらエラーなく終了する', ok and engine.status() == nil)
engine.stop()

-- The work buffer disappears during the delay: stop instead of advancing.
-- 待ちの間に作業のバッファが消えたら、進めずに終える
engine.start(chapter, { advance_delay = 150 })
feed('4j10l')
vim.cmd('enew')
vim.wait(400)
expect('待ちの間にバッファが替わったら終了する', engine.status() == nil and vim.v.errmsg == '')
engine.stop()

-- Automatic advance keeps the focus where the player moved it.
-- 自動の進行は、プレイヤーが移したフォーカスを動かさない
engine.start(chapter, { advance_delay = 150 })
feed('4j10l')
vim.cmd('tabnew')
local elsewhere = vim.api.nvim_get_current_win()
vim.wait(400)
expect('待ちの間に移ったタブからフォーカスを奪わない', engine.status().index == 2 and vim.api.nvim_get_current_win() == elsewhere)
engine.stop()

-- Exit closes the game even when it is the only tab.
-- ゲームが唯一のタブでも、終了でゲームの窓を閉じる
engine.start(chapter, { advance_delay = 0 })
vim.cmd('tabonly')
engine.stop()
local leftover = false
for _, win in ipairs(vim.api.nvim_list_wins()) do
  leftover = leftover or vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(win)):find('keyquest://', 1, true) ~= nil
end
expect('唯一のタブでも exit でゲームの窓が残らない', not leftover)

vim.cmd(failed and 'cquit 1' or 'qall!')
