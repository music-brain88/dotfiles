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

vim.cmd(failed and 'cquit 1' or 'qall!')
