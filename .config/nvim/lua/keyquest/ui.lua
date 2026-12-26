-- keyquest.ui: the story window (top) and the work window (bottom)
-- keyquest.ui: 物語の窓(上)と作業の窓(下)を配置する
local M = {}

local function scratch_buf(name)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = 'wipe'
  vim.bo[buf].swapfile = false
  pcall(vim.api.nvim_buf_set_name, buf, name)
  return buf
end

--- Open a new tab holding both windows. / 新しいタブに 2 つの窓を開く
---@return { story_buf: integer, story_win: integer, work_buf: integer, work_win: integer, tab: integer }
function M.open()
  vim.cmd('tabnew')
  local work_win = vim.api.nvim_get_current_win()
  local work_buf = scratch_buf('keyquest://work')
  vim.api.nvim_win_set_buf(work_win, work_buf)
  -- Spell marks would look like clues on the map. / spell の下線は地図の手がかりに見えてしまう
  vim.wo[work_win].spell = false

  vim.cmd('aboveleft split')
  local story_win = vim.api.nvim_get_current_win()
  local story_buf = scratch_buf('keyquest://story')
  vim.api.nvim_win_set_buf(story_win, story_buf)
  vim.api.nvim_win_set_height(story_win, 8)
  vim.wo[story_win].winfixheight = true
  vim.wo[story_win].wrap = true
  vim.wo[story_win].number = false
  vim.wo[story_win].spell = false
  vim.wo[story_win].cursorline = false
  vim.bo[story_buf].modifiable = false

  vim.api.nvim_set_current_win(work_win)
  return {
    story_buf = story_buf,
    story_win = story_win,
    work_buf = work_buf,
    work_win = work_win,
    tab = vim.api.nvim_get_current_tabpage(),
  }
end

--- Replace the story text. / 物語の文を差し替える
---@param view table
---@param lines string[]
function M.set_story(view, lines)
  if not vim.api.nvim_buf_is_valid(view.story_buf) then
    return
  end
  vim.bo[view.story_buf].modifiable = true
  vim.api.nvim_buf_set_lines(view.story_buf, 0, -1, false, lines)
  vim.bo[view.story_buf].modifiable = false
end

--- Reset the work buffer to a scene's initial state.
--- 作業のバッファを場面の初期状態に戻す
---@param view table
---@param setup { lines: string[], cursor?: integer[], readonly?: boolean }
---@param focus boolean move focus to the work window / 作業の窓へフォーカスを移すか
function M.set_work(view, setup, focus)
  local buf = view.work_buf
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, setup.lines)
  vim.bo[buf].modifiable = not setup.readonly
  if focus then
    vim.api.nvim_set_current_win(view.work_win)
  end
  vim.api.nvim_win_set_cursor(view.work_win, setup.cursor or { 1, 0 })
end

return M
