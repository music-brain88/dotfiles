-- keyquest: an adventure game for learning shortcut keys on Neovim
-- keyquest: ショートカットキーを覚えるアドベンチャー形式のゲーム
local engine = require('keyquest.engine')

local M = {}

M.chapters = { '01_awakening' }

--- Start a chapter by its number. / 章を番号で始める
---@param number? integer
function M.play(number)
  local name = M.chapters[number or 1]
  if not name then
    vim.notify(string.format('章 %s はまだ無い', tostring(number)), vim.log.levels.WARN, { title = 'KeyQuest' })
    return
  end
  engine.start(require('keyquest.chapters.' .. name))
end

-- Subcommands of :KeyQuest. A number starts that chapter instead.
-- :KeyQuest のサブコマンド。数字を渡すと、その章を始める
local actions = {
  hint = engine.hint,
  retry = engine.retry,
  exit = engine.stop,
  quit = engine.stop,
}

function M.setup()
  vim.api.nvim_create_user_command('KeyQuest', function(opts)
    local action = actions[opts.args]
    if action then
      action()
    elseif opts.args == '' or tonumber(opts.args) then
      M.play(tonumber(opts.args))
    else
      vim.notify('使い方: :KeyQuest [章の番号 | hint | retry | exit]', vim.log.levels.WARN, { title = 'KeyQuest' })
    end
  end, {
    nargs = '?',
    desc = 'KeyQuest: start a chapter, or hint / retry / exit / 章を始める、または hint / retry / exit',
    complete = function(lead)
      return vim.tbl_filter(function(name)
        return vim.startswith(name, lead)
      end, { 'exit', 'hint', 'retry' })
    end,
  })
end

return M
