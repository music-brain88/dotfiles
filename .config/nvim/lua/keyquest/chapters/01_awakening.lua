-- Chapter 1: basic motions (hjkl, w/b/e, 0/$, gg/G)
-- 第 1 章: 基本の移動(hjkl、w/b/e、0/$、gg/G)
local goals = require('keyquest.goals')

local tower = {}
for floor = 40, 1, -1 do
  tower[#tower + 1] = string.format('  %2d 階 │ … │', floor)
end
table.insert(tower, 1, '  屋上  │ ☀ │')
tower[#tower + 1] = '  地下  │ ⚿ │'

return {
  title = '第 1 章 目覚めの部屋',
  scenes = {
    {
      story = {
        '冷たい石の床で目を覚ました。手足は動く。',
        '部屋の奥に、鍵 * が落ちているのが見える。',
        '壁 # を避けて、鍵の上まで歩こう。 (h ← j ↓ k ↑ l →)',
      },
      setup = {
        lines = {
          '#############',
          '#@    #     #',
          '# ### # ### #',
          '# #   #   # #',
          '# # ##### # #',
          '# #       #*#',
          '#############',
        },
        cursor = { 2, 1 },
        readonly = true,
      },
      goal = goals.cursor_on('*'),
      hint = 'h j k l で 1 マスずつ動く。 5j のように数を前に付けると一気に進める',
    },
    {
      story = {
        '鍵で扉を開けると、壁一面に古い言葉が刻まれていた。',
        '1 文字ずつ歩くには長すぎる。単語から単語へ跳ぼう。',
        '「lantern」の頭に立てば、灯りがともる。 (w 次の単語 / b 前の単語 / e 単語の末尾)',
      },
      setup = {
        lines = { 'the old keeper left a rusty lantern beside the iron gate' },
        cursor = { 1, 0 },
        readonly = true,
      },
      goal = goals.cursor_on('lantern'),
      hint = 'w を何回か。行き過ぎたら b で戻る',
    },
    {
      story = {
        '灯りが照らした廊下は、果てが見えないほど長い。',
        '突き当たりの扉 ▶ まで、一息で駆け抜けよう。 ($ 行末 / 0 行頭)',
      },
      setup = {
        lines = { '◀ ' .. string.rep('· ', 60) .. '▶' },
        cursor = { 1, 0 },
        readonly = true,
      },
      goal = goals.cursor_on('▶'),
      hint = '$ で行の末尾へ。 0 で行の先頭へ戻れる',
    },
    {
      story = {
        '扉の先は、塔の屋上だった。出口の鍵穴 ⚿ は、はるか下の地下にある。',
        '階段を 1 段ずつ降りる暇はない。塔の底まで飛び降りよう。 (G 最後の行 / gg 最初の行)',
      },
      setup = { lines = tower, cursor = { 1, 0 }, readonly = true },
      goal = goals.cursor_row(-1),
      hint = 'G で最後の行へ。 gg で最初の行へ戻れる',
    },
  },
}
