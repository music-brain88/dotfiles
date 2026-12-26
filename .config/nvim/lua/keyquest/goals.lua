-- keyquest.goals: small builders for scene goals (state -> boolean)
-- keyquest.goals: 場面のゴール(状態を受け取って真偽を返す関数)を作る部品
local M = {}

--- True when the text under the cursor starts with `text`.
--- カーソルの下の文字列が `text` で始まるとき真
---@param text string
function M.cursor_on(text)
  return function(state)
    local line = state.lines[state.cursor[1]] or ''
    local col = state.cursor[2] -- 0-based byte index / 0 始まりのバイト位置
    return line:sub(col + 1, col + #text) == text
  end
end

--- True when the cursor is on the given 1-based row.
--- カーソルが指定の行(1 始まり)にあるとき真
---@param row integer negative counts from the end / 負の数は末尾から数える
function M.cursor_row(row)
  return function(state)
    local target = row < 0 and (#state.lines + row + 1) or row
    return state.cursor[1] == target
  end
end

--- True when every goal holds. / すべてのゴールが成り立つとき真
function M.all(...)
  local list = { ... }
  return function(state)
    for _, goal in ipairs(list) do
      if not goal(state) then
        return false
      end
    end
    return true
  end
end

return M
