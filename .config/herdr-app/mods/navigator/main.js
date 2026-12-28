// Navigator: every space, tab and pane as one tree, nothing folded, with the
// TUI herdr's session navigator keys (prefix+g there, ctrl+g g here through the
// prefix mod). j/k or ↑/↓ move, Enter goes, / searches, b/w/i/d filter by agent
// status, a shows all, Esc leaves.
// ナビゲーター: 全部の space・tab・pane を 1 本の木で出す。キーは TUI の herdr の
// セッションナビゲーターと同じ。j/k か ↑/↓ で移動、Enter で飛ぶ、/ で検索、
// b/w/i/d で状態を絞る、a で全部、Esc で閉じる。

import { View, div } from "gpui-kit";
import { v_flex, h_flex } from "gpui-base";
import { spaces, panes, run, theme, props, closeOverlay, focused } from "herdr";

const FILTERS = { b: "blocked", w: "working", i: "idle", d: "done" };
const ROW = 23; // px per row
const SHOWN = 27; // rows that fit the popup

export default class Navigator extends View {
  init(_props, cx) {
    this.status = null; // null = all
    this.query = "";
    this.searching = false;
    this.at = null;
    this.handle = cx.focus_handle();
    this.handle.focus();
    cx.timer.after(50, () => this.handle.focus());
  }

  close() {
    closeOverlay(props().overlay);
  }

  // The tree as flat rows. A pane is kept when it passes the status filter and
  // the search; a tab or space is kept when it has a kept pane (or matches the
  // search itself, with no status filter).
  // 木を平らな行にする。pane は状態と検索の両方を通った物を残し、tab と space は
  // 残った pane が在るときに残す。
  rows() {
    const q = this.query.toLowerCase();
    const hit = (...texts) => !q || texts.filter(Boolean).join(" ").toLowerCase().includes(q);
    const all = panes();
    const out = [];
    for (const s of spaces()) {
      const tabs = [];
      for (const tab of s.tabs) {
        const mine = all.filter((p) => p.tab === tab.id);
        const kept = mine.filter((p) =>
          (!this.status || p.status === this.status) &&
          hit(s.name, tab.name, p.name, p.title, p.program?.name, p.mod, p.cwd, p.branch));
        if (kept.length || (!this.status && !mine.length && hit(s.name, tab.name))) tabs.push({ tab, kept });
      }
      if (!tabs.length) continue;
      out.push({ kind: "space", s });
      for (const { tab, kept } of tabs) {
        out.push({ kind: "tab", s, tab });
        for (const p of kept) out.push({ kind: "pane", s, tab, p });
      }
    }
    return out;
  }

  go(r) {
    if (!r) return;
    this.close();
    if (r.kind === "space") run("space.select", { id: r.s.id });
    else run("tab.select", { id: r.tab.id });
    if (r.kind === "pane") run("pane.focus", { pane: r.p.pane });
  }

  press(e, cx, rows) {
    const m = e.modifiers ?? {};
    const k = e.key;
    const n = rows.length;
    const move = (by) => { if (n) this.at = (this.at + by + n) % n; };

    if (k === "escape") return this.close();
    if (k === "enter") {
      if (this.searching) this.searching = false;
      else return this.go(rows[this.at]);
    } else if (k === "down") move(1);
    else if (k === "up") move(-1);
    else if (this.searching) {
      // An empty query keeps the search mode: only Enter and Esc leave it, so a
      // letter typed after clearing is still part of the query, never a filter.
      // 検索語が空でも検索モードに留まる。抜けるのは Enter と Esc だけ。
      if (k === "backspace") this.query = this.query.slice(0, -1);
      else if (!m.control && !m.alt && !m.platform && e.key_char?.length === 1) this.query += e.key_char;
      else return;
      this.at = 0;
    } else if (m.control || m.alt || m.platform) return;
    else if (k === "j") move(1);
    else if (k === "k") move(-1);
    else if (e.key_char === "/") { this.searching = true; this.query = ""; this.at = 0; }
    else if (k === "a") { this.status = null; this.query = ""; this.at = 0; }
    else if (FILTERS[k]) { this.status = this.status === FILTERS[k] ? null : FILTERS[k]; this.at = 0; }
    else return;
    cx.stop_propagation();
    cx.notify();
  }

  glyph(t, st) {
    return div().w(12).flex_none().text_color(t[st] ?? t.dim).child(st === "idle" ? "○" : st ? "●" : "·");
  }

  render() {
    const t = theme();
    const rows = this.rows();
    // Opens on the pane you are in. / 開いたときは、今居る pane に合わせる。
    if (this.at === null) {
      const f = focused();
      this.at = Math.max(0, rows.findIndex((r) => r.kind === "pane" && r.p.pane === f?.pane));
    }
    this.at = Math.max(0, Math.min(this.at, rows.length - 1));
    const first = Math.max(0, Math.min(this.at - Math.floor(SHOWN / 2), rows.length - SHOWN));
    const shown = rows.slice(first, first + SHOWN);

    const count = (st) => panes().filter((p) => p.status === st).length;
    const chip = (key, st) =>
      h_flex().gap(4).px(6).py(1).rounded(5).items_center()
        .when(this.status === st, (el) => el.bg(t.hover))
        .child(div().text_color(t.dim).child(key))
        .child(div().text_color(st ? t[st] ?? t.muted : t.muted).child(st ? `${st} ${count(st)}` : "all"));

    const line = (r, i) => {
      const on = first + i === this.at;
      const base = h_flex()
        .id(`nav-${first + i}`)
        .h(ROW).flex_none().px(8).gap(8).items_center().rounded(5)
        .cursor_pointer()
        .when(on, (el) => el.bg(t.hover))
        .hover((s) => s.bg(t.hover))
        .on_click(() => this.go(r));
      if (r.kind === "space") {
        return base
          .child(this.glyph(t, r.s.status))
          .child(div().font_semibold().text_color(t.foreground).child(r.s.name))
          .child(div().flex_1().truncate().text_size(11).text_color(t.dim).child([r.s.machine, r.s.branch].filter(Boolean).join(" · ")))
          .when(r.s.active, (el) => el.child(div().text_size(11).text_color(t.accent).child("shown")));
      }
      if (r.kind === "tab") {
        return base.pl(28)
          .child(this.glyph(t, r.tab.status))
          .child(div().flex_1().truncate().text_color(t.foreground).child(r.tab.named ? r.tab.name : `tab ${r.tab.name}`))
          .when(r.tab.zoomed, (el) => el.child(div().text_size(11).text_color(t.dim).child("zoomed")))
          .when(r.tab.settled, (el) => el.child(div().text_size(11).text_color(t.dim).child("settled")));
      }
      const p = r.p;
      const where = [p.cwd?.split("/").filter(Boolean).pop(), p.branch].filter(Boolean).join(" · ");
      return base.pl(48)
        .child(this.glyph(t, p.status))
        .child(div().w(110).flex_none().truncate().text_color(t.muted).child(p.mod ?? p.program?.name ?? "terminal"))
        .child(div().flex_1().truncate().text_color(p.focused ? t.foreground : t.muted).child(p.name ?? p.title ?? ""))
        .child(div().text_size(11).text_color(t.dim).child(where));
    };

    return v_flex()
      .id("navigator")
      .track_focus(this.handle)
      .w_full()
      .p(14)
      .gap(8)
      .bg(t.popover)
      .text_size(12.5)
      .on_key_down((e, cx) => this.press(e, cx, rows))
      .child(
        h_flex().items_center().gap(6)
          .child(div().text_size(14).font_semibold().text_color(t.foreground).child("Navigator"))
          .child(div().flex_1())
          .child(chip("b", "blocked")).child(chip("w", "working")).child(chip("i", "idle")).child(chip("d", "done")).child(chip("a", null)),
      )
      .child(
        h_flex().h(26).flex_none().px(8).gap(6).items_center().rounded(6).border_1()
          .border_color(this.searching ? t.accent : t.border)
          .child(div().text_color(t.dim).child("/"))
          .child(div().flex_1().text_color(this.query ? t.foreground : t.dim)
            .child(this.query || (this.searching ? "type to search, Enter to keep, Esc to close" : "j/k move   Enter go   / search   Esc close")))
          .child(div().text_size(11).text_color(t.dim).child(rows.length ? `${this.at + 1}/${rows.length}` : "0")),
      )
      .child(v_flex().children(shown.map(line)))
      .when(!rows.length, (el) => el.child(div().px(8).text_color(t.dim).child("nothing matches / 当てはまる物が無い")));
  }
}
