// Prefix key (tmux style): ctrl+g opens this popup, the next key runs a command
// on the pane that had focus, and the popup closes. ctrl+g again sends ctrl+g to
// the terminal (tmux: send-prefix), so a TUI herdr or tmux inside still gets it.
// "r" stays open as a resize mode until Esc, Enter or q. "w" stays open as the
// NAVIGATE mode: ↑/↓ walk the spaces, bare keys act, → or Esc leaves.
// prefix キー(tmux 流): ctrl+g でこの popup が開き、次の 1 キーで、元の pane に
// コマンドを流して閉じる。ctrl+g をもう一度押すと、端末へ ctrl+g を送る。
// "r" は resize のモードで、Esc・Enter・q で抜けるまで開いたままになる。
// "w" は NAVIGATE モードで、↑/↓ で space を歩き、prefix 無しのキーで操作する。
//
// keys.json:
//   "global":     { "ctrl-g": "mod.open:prefix" }
//   "mod:prefix": { "ctrl-g": "prefix.send" }

import { View } from "gpui-kit";
import { v_flex, h_flex } from "gpui-base";
import { run, theme, props, closeOverlay, focused, nextCommand, agents, notify } from "herdr";

// The table mirrors the TUI herdr's keys (docs/reference/keybindings.md). A row
// is [key, label, command, args]; `pane: true` is filled with the origin pane.
// A command of "resize" enters the resize mode instead of running anything.
// TUI の herdr のキーと同じ並び。`pane: true` は、元の pane の id に置き換わる。
const TABLE = [
  ["-", "split down / 水平分割", "pane.split", { direction: "down", pane: true }],
  ["|", "split right / 垂直分割", "pane.split", { direction: "right", pane: true }],
  ["v", "split right / 垂直分割", "pane.split", { direction: "right", pane: true }],
  ["h", "focus pane", "pane.go", { direction: "left" }],
  ["j", "focus pane", "pane.go", { direction: "down" }],
  ["k", "focus pane", "pane.go", { direction: "up" }],
  ["l", "focus pane", "pane.go", { direction: "right" }],
  ["z", "zoom", "pane.zoom", { pane: true }],
  ["x", "close pane", "pane.close", { pane: true }],
  ["r", "resize mode", "resize", {}],
  ["o", "agent that needs you / 呼んでる agent へ", "waiting", {}],
  ["w", "NAVIGATE mode", "navigate", {}],
  ["c", "new tab", "tab.new", {}],
  ["C", "new space", "space.new", {}],
  ["n", "next tab", "tab.next", {}],
  ["ctrl-l", "next tab", "tab.next", {}],
  ["p", "previous tab", "tab.prev", {}],
  ["ctrl-h", "previous tab", "tab.prev", {}],
  ["g", "navigator / 俯瞰", "mod.open", { name: "navigator" }],
  ["b", "sidebar", "layout.toggle", { id: "sidebar" }],
  ["?", "all keys", "app.help", {}],
];

// Indexed jumps: a digit alone, with shift, or with alt.
// 番号で直行: 数字だけ・shift 付き・alt 付き。
const INDEXED = { "": ["tab.select", "1..9", "tab"], "shift-": ["space.select", "shift+1..9", "space"], "alt-": ["agent.select", "alt+1..9", "agent"] };

// Keys that work bare in the NAVIGATE mode (the TUI's list), besides ↑/↓/→.
// NAVIGATE モードで prefix 無しで効くキー(TUI と同じ)。↑/↓/→ は別に扱う。
const NAVIGATE = ["g", "c", "v", "|", "-", "z", "r", "x"];

const RESIZE = { h: "left", j: "down", k: "up", l: "right", left: "left", down: "down", up: "up", right: "right" };

// The agent to jump to on "o" (the TUI's notification jump): blocked before
// done, the most recently changed first, never the one you are already in.
// "o" で飛ぶ先。blocked を done より先に、最近変わった物を先に選ぶ。今居る agent は除く。
function waitingAgent() {
  const rank = { blocked: 0, done: 1 };
  return agents()
    .filter((a) => a.status in rank && !a.focused)
    .sort((x, y) => rank[x.status] - rank[y.status] || y.seq - x.seq)[0] ?? null;
}

// The name a key press is looked up by. Shift alone only changes which character
// a key types, so the typed character carries it ("|", "C", "?"). With ctrl, alt
// or super held, or with shift on a digit, every held modifier is spelled out in
// a fixed order, so a key with an extra modifier never matches a binding that
// lacks it ("ctrl-shift-h" is not "ctrl-h").
// 引く名前。Shift だけのときは、打たれる文字で引く。Ctrl・Alt・Super が付くときと、
// 数字に Shift が付くときは、押している修飾キーを全部、決まった順で名前に入れる。
function nameOf(e) {
  const m = e.modifiers ?? {};
  if (m.control || m.alt || m.platform || (m.shift && /^[1-9]$/.test(e.key))) {
    return [m.control && "ctrl", m.alt && "alt", m.shift && "shift", m.platform && "super"].filter(Boolean).concat(e.key).join("-");
  }
  return e.key_char ?? e.key;
}

export default class Prefix extends View {
  init(_props, cx) {
    const f = focused();
    this.origin = { pane: f?.pane ?? null, terminal: f?.terminal ?? null };
    this.mode = "prefix";
    this.walked = false; // NAVIGATE moved to another space: the origin pane is stale
    this.unknown = null;
    this.handle = cx.focus_handle();
    this.handle.focus();
    cx.timer.after(50, () => this.handle.focus());
    // ctrl+g while this popup has the keyboard arrives here as "send".
    cx.spawn(async (cx) => {
      for (;;) {
        const c = await nextCommand();
        if (c === "send" || c.endsWith(".send")) this.sendPrefix();
        cx.notify();
      }
    });
  }

  close() {
    closeOverlay(props().overlay);
  }

  sendPrefix() {
    this.close();
    if (this.origin.terminal) run("terminal.send_key", { keys: "ctrl-g", terminal: this.origin.terminal });
  }

  withPane(args) {
    const out = { ...args };
    if (out.pane === true) {
      if (this.origin.pane && !this.walked) out.pane = this.origin.pane;
      else delete out.pane;
    }
    return out;
  }

  miss(e, name, cx) {
    // Stay open and show what arrived, so a missing key can be added by name.
    // 割り当ての無いキーは、届いた名前を出して開いたままにする。
    this.unknown = `${name}  (key: ${e.key}, keystroke: ${e.keystroke})`;
    cx.stop_propagation();
    cx.notify();
  }

  press(e, cx) {
    const name = nameOf(e);
    if (name === "escape") return this.close();
    if (name === "ctrl-g") return this.sendPrefix();

    if (this.mode === "resize") {
      if (name === "enter" || name === "q") return this.close();
      const direction = RESIZE[name];
      if (!direction) return this.miss(e, name, cx);
      run("pane.resize", this.withPane({ direction, pane: true }));
      this.unknown = null;
      cx.stop_propagation();
      cx.notify();
      return;
    }

    if (this.mode === "navigate") {
      if (name === "right" || name === "enter") return this.close();
      if (name === "down" || name === "up") {
        // The pane under the window changes with the space, so pane commands
        // after this act on the focused pane instead of the one ctrl+g saw.
        // space を移ると元の pane は古くなるので、以後は今の pane に流す。
        run(name === "down" ? "space.next" : "space.prev");
        this.walked = true;
        this.unknown = null;
        cx.stop_propagation();
        cx.notify();
        return;
      }
      if (!NAVIGATE.includes(name)) return this.miss(e, name, cx);
    }

    const indexed = /^(shift-|alt-)?([1-9])$/.exec(name);
    if (indexed && this.mode === "prefix") {
      this.close();
      run(INDEXED[indexed[1] ?? ""][0], { index: Number(indexed[2]) });
      cx.stop_propagation();
      return;
    }

    const row = TABLE.find((r) => r[0] === name);
    if (!row) return this.miss(e, name, cx);
    if (row[2] === "resize" || row[2] === "navigate") {
      this.mode = row[2];
      this.unknown = null;
      cx.stop_propagation();
      cx.notify();
      return;
    }
    this.close();
    if (row[2] === "waiting") {
      const a = waitingAgent();
      if (a) run("agent.focus", { terminal: a.address });
      else notify({ title: "No agent needs you", body: "blocked も done も居ない", level: "info", timeout: 2500 });
      cx.stop_propagation();
      return;
    }
    run(row[2], this.withPane(row[3]));
    cx.stop_propagation();
  }

  render() {
    const t = theme();
    const resize = this.mode === "resize";
    const navigate = this.mode === "navigate";
    const labels = [...new Set(TABLE.map((r) => r[1]))];
    const lines = resize
      ? [["h  j  k  l", "move the border 40px / 境界を動かす"], ["Esc  Enter  q", "leave / 抜ける"]]
      : navigate
      ? [
          ["↑  ↓", "switch space / space を切り替える"],
          ["→  Enter", "into the pane / pane へ入る"],
          ...labels.map((label) => [TABLE.filter((r) => r[1] === label && NAVIGATE.includes(r[0])).map((r) => r[0]).join("  "), label]).filter(([keys]) => keys),
          ["Esc", "back / 戻る"],
        ]
      : [
          ...labels.map((label) => [TABLE.filter((r) => r[1] === label).map((r) => r[0]).join("  "), label]),
          ...Object.values(INDEXED).map(([, keys, what]) => [keys, `${what} by number`]),
        ];
    return v_flex()
      .id("prefix")
      .track_focus(this.handle)
      .w_full()
      .p(14)
      .gap(3)
      .bg(t.popover)
      .text_size(12)
      .on_key_down((e, cx) => this.press(e, cx))
      .child(
        h_flex().pb(6).items_center()
          .child(v_flex().flex_1().text_size(13).font_semibold().text_color(resize || navigate ? t.working : t.foreground).child(resize ? "RESIZE" : navigate ? "NAVIGATE" : "ctrl+g …"))
          .child(v_flex().text_size(11).text_color(t.dim).child("ctrl+g: send ctrl+g   Esc: cancel")),
      )
      .children(lines.map(([keys, what]) =>
        h_flex().gap(10)
          .child(v_flex().w(120).text_color(t.accent).child(keys))
          .child(v_flex().flex_1().text_color(t.muted).child(what)),
      ))
      .when(this.unknown !== null, (el) => el.child(v_flex().pt(6).text_color(t.blocked).child(`unbound: ${this.unknown}`)));
  }
}
