-- keyquest.engine: opens scenes, watches the state, judges goals, advances
-- keyquest.engine: 場面を開き、状態を監視し、ゴールを判定して次へ進める
--
-- The engine knows nothing about chapters. A scene is plain data:
-- エンジンは章の中身を知らない。場面は次のデータだけで書く:
--   { story = string[], setup = { lines, cursor?, readonly? },
--     goal = function(state) -> boolean, hint = string }
local ui = require('keyquest.ui')

local M = {}

local ns = vim.api.nvim_create_namespace('keyquest')

---@class KeyquestSession
---@field chapter table
---@field index integer
---@field view table
---@field cleared boolean
---@field attempt integer counts scene openings, to drop stale timers / 場面を開いた回数。古い予約を捨てるために数える
---@field opts { advance_delay: integer }
local session = nil

--- Snapshot what goals are allowed to look at.
--- ゴールが見てよい状態を写し取る
---@return { lines: string[], cursor: integer[], mode: string }
local function read_state()
  return {
    lines = vim.api.nvim_buf_get_lines(session.view.work_buf, 0, -1, false),
    cursor = vim.api.nvim_win_get_cursor(session.view.work_win),
    mode = vim.api.nvim_get_mode().mode,
  }
end

--- True while the work buffer is still shown in the work window.
--- 作業のバッファが作業の窓に表示されている間だけ真
--- The buffer is wiped when another file replaces it in the window.
--- 作業の窓に別のファイルを開くと、作業のバッファは消える
local function view_alive(view)
  return vim.api.nvim_win_is_valid(view.work_win)
    and vim.api.nvim_buf_is_valid(view.work_buf)
    and vim.api.nvim_win_get_buf(view.work_win) == view.work_buf
end

--- Decide whether this moment is a fair time to judge the goal.
--- いまがゴールを判定してよい瞬間かを決める
---@param state { lines: string[], cursor: integer[], mode: string }
---@return boolean
function M.should_judge(state)
  -- Judge only in Normal mode: an edit counts once it is settled with <Esc>,
  -- and a half-typed text never clears a scene by accident.
  -- Normal モードのときだけ判定する。編集は <Esc> で確定してから数え、
  -- 打っている途中の文字列で誤ってクリアにならないようにする
  return state.mode == 'n'
end

local function story_lines(scene, footer)
  local lines = {
    string.format('【%s】 %d / %d', session.chapter.title, session.index, #session.chapter.scenes),
    '',
  }
  vim.list_extend(lines, scene.story)
  vim.list_extend(lines, { '', footer })
  return lines
end

---@param index integer
---@param focus boolean move focus to the work window / 作業の窓へフォーカスを移すか
local function open_scene(index, focus)
  session.index = index
  session.cleared = false
  session.attempt = session.attempt + 1
  local scene = session.chapter.scenes[index]
  ui.set_work(session.view, scene.setup, focus)
  ui.set_story(session.view, story_lines(scene, 'ヒント :KeyQuest hint ／ やり直し :KeyQuest retry ／ 終了 :KeyQuest exit'))
end

local function finish_chapter()
  ui.set_story(session.view, {
    string.format('【%s】 クリア！', session.chapter.title),
    '',
    'この章の冒険はここまで。 :KeyQuest exit で閉じる。',
  })
  -- The watcher stays until stop(), so :KeyQuest retry still works here.
  -- 監視は stop() まで外さない。ここからの :KeyQuest retry も判定できるようにする
end

--- Advance only if the scene that scheduled this is still the live one.
--- 予約した場面がいまも続いているときだけ、次へ進める
---@param owner KeyquestSession
---@param attempt integer
local function advance(owner, attempt)
  if session ~= owner or session.attempt ~= attempt then
    return
  end
  -- The view may have gone away during the delay. / 待ちの間に窓やバッファが消えていることがある
  if not view_alive(session.view) then
    M.stop()
    return
  end
  if session.index >= #session.chapter.scenes then
    finish_chapter()
  else
    -- Automatic advance never steals focus. / 自動の進行ではフォーカスを奪わない
    open_scene(session.index + 1, false)
  end
end

--- Read the state and judge the current scene.
--- 状態を読み、いまの場面を判定する
function M.check()
  if not session or session.cleared then
    return
  end
  if not view_alive(session.view) then
    M.stop()
    return
  end
  if vim.api.nvim_get_current_win() ~= session.view.work_win then
    return
  end
  local state = read_state()
  if not M.should_judge(state) then
    return
  end
  local scene = session.chapter.scenes[session.index]
  if scene.goal(state) then
    session.cleared = true
    ui.set_story(session.view, story_lines(scene, '✔ クリア！'))
    local owner, attempt = session, session.attempt
    if session.opts.advance_delay > 0 then
      vim.defer_fn(function()
        advance(owner, attempt)
      end, session.opts.advance_delay)
    else
      advance(owner, attempt)
    end
  end
end

--- Start a chapter. / 章を始める
---@param chapter { title: string, scenes: table[] }
---@param opts? { advance_delay?: integer } delay in ms before the next scene / 次の場面までの待ち(ミリ秒)
function M.start(chapter, opts)
  M.stop()
  session = {
    chapter = chapter,
    index = 1,
    view = ui.open(),
    cleared = false,
    attempt = 0,
    opts = vim.tbl_extend('force', { advance_delay = 900 }, opts or {}),
  }
  open_scene(1, true)
  -- on_key fires before the key is processed, so judge on the next tick.
  -- on_key はキーが処理される前に呼ばれるので、判定は次の周回に回す
  vim.on_key(function()
    vim.schedule(M.check)
  end, ns)
end

function M.retry()
  if session then
    open_scene(session.index, true)
  end
end

function M.hint()
  if session then
    local scene = session.chapter.scenes[session.index]
    vim.notify('ヒント: ' .. (scene.hint or 'なし'), vim.log.levels.INFO, { title = 'KeyQuest' })
  end
end

--- Current position, for tests and status lines. / いまの位置(試験と表示のため)
---@return { index: integer, total: integer, cleared: boolean }|nil
function M.status()
  if not session then
    return nil
  end
  return { index = session.index, total = #session.chapter.scenes, cleared = session.cleared }
end

function M.stop()
  if not session then
    return
  end
  vim.on_key(nil, ns)
  local view = session.view
  session = nil
  if not vim.api.nvim_tabpage_is_valid(view.tab) then
    return
  end
  -- Neovim cannot close its last tab, so open an empty one first.
  -- Neovim は最後のタブを閉じられないので、先に空のタブを開く
  if #vim.api.nvim_list_tabpages() == 1 then
    vim.cmd('tabnew')
  end
  pcall(vim.cmd, 'tabclose ' .. vim.api.nvim_tabpage_get_number(view.tab))
end

return M
