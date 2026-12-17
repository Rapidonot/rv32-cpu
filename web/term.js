// term.js - a small terminal for web/index.html.
//
// It understands what the operating system sends (os/bin/edit.c,
// os/kernel/console.c): printable characters, newline (which also returns
// the cursor to the left: the system sends no carriage return), carriage
// return, backspace, tab, the bell, and ESC [ ... with the finals
// H (cursor to row;column), J (2: clear the screen), K (clear to the end of
// the line), m (7: reverse video, nothing: normal) and A/B/C/D (cursor
// moves). The form feed is the system's sign that a picture is complete;
// here it does nothing. Anything else is shown as it comes or ignored.
"use strict";

class Term {
  constructor(el, rows, cols) {
    this.el = el;
    this.rows = rows;
    this.cols = cols;
    this.r = 0;
    this.c = 0;
    this.rev = false;
    this.esc = 0;           // 0, 1 after ESC, 2 inside ESC [
    this.params = "";
    this.dirty = true;
    this.text = "";         // everything shown since the start, for tests
    this.grid = [];
    for (let i = 0; i < rows; i++) this.grid.push(this.blank());
  }
  blank() {
    const row = [];
    for (let i = 0; i < this.cols; i++) row.push([" ", false]);
    return row;
  }
  newline() {
    this.c = 0;
    if (++this.r === this.rows) {
      this.grid.shift();
      this.grid.push(this.blank());
      this.r = this.rows - 1;
    }
  }
  put(b) {
    const ch = String.fromCharCode(b);
    this.text += ch;
    this.dirty = true;
    if (this.esc === 1) {
      this.esc = ch === "[" ? 2 : 0;
      this.params = "";
      return;
    }
    if (this.esc === 2) {
      if (/[0-9;?]/.test(ch)) { this.params += ch; return; }
      this.esc = 0;
      // ESC [ ? 7 7 h and l: a program says that it wants to be told when a
      // key is let go, and that it no longer does (os/bin/racer3d.c). Not a
      // terminal's mode; the page reads it (web/index.html).
      if (this.params === "?77" && (ch === "h" || ch === "l")) { this.keysUp = ch === "h"; return; }
      this.csi(ch, this.params.split(";").map((p) => parseInt(p, 10)));
      return;
    }
    switch (b) {
      case 0x1b: this.esc = 1; return;
      case 0x0a: this.newline(); return;
      case 0x0d: this.c = 0; return;
      case 0x08: if (this.c > 0) this.c--; return;
      case 0x09: do { this.write(" "); } while (this.c % 8 !== 0 && this.c < this.cols); return;
      case 0x07: this.bell(); return;
      case 0x0c: return;
    }
    if (b < 0x20) return;
    this.write(ch);
  }
  write(ch) {
    if (this.c >= this.cols) this.newline();
    this.grid[this.r][this.c] = [ch, this.rev];
    this.c++;
  }
  csi(f, p) {
    const n = (i, d) => (Number.isNaN(p[i]) || p[i] === undefined ? d : p[i]);
    const clampR = (v) => Math.max(0, Math.min(this.rows - 1, v));
    const clampC = (v) => Math.max(0, Math.min(this.cols - 1, v));
    switch (f) {
      case "H": case "f": this.r = clampR(n(0, 1) - 1); this.c = clampC(n(1, 1) - 1); break;
      case "A": this.r = clampR(this.r - n(0, 1)); break;
      case "B": this.r = clampR(this.r + n(0, 1)); break;
      case "C": this.c = clampC(this.c + n(0, 1)); break;
      case "D": this.c = clampC(this.c - n(0, 1)); break;
      case "J":
        if (n(0, 0) === 2) { for (let i = 0; i < this.rows; i++) this.grid[i] = this.blank(); }
        else if (n(0, 0) === 0) {
          for (let x = this.c; x < this.cols; x++) this.grid[this.r][x] = [" ", false];
          for (let i = this.r + 1; i < this.rows; i++) this.grid[i] = this.blank();
        }
        break;
      case "K": for (let x = this.c; x < this.cols; x++) this.grid[this.r][x] = [" ", false]; break;
      case "m": this.rev = p.some((v) => v === 7); break;
    }
  }
  bell() {
    this.el.classList.add("bell");
    setTimeout(() => this.el.classList.remove("bell"), 120);
  }
  render(focused) {
    if (!this.dirty) return;
    this.dirty = false;
    const esc = (s) => s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
    let html = "";
    for (let y = 0; y < this.rows; y++) {
      let run = "", runRev = false;
      const flush = () => {
        if (run) html += runRev ? `<span class="rev">${esc(run)}</span>` : esc(run);
        run = "";
      };
      for (let x = 0; x < this.cols; x++) {
        let [ch, rev] = this.grid[y][x];
        if (focused && y === this.r && x === this.c) rev = !rev;
        if (rev !== runRev) { flush(); runRev = rev; }
        run += ch;
      }
      flush();
      html += "\n";
    }
    this.el.innerHTML = html;
  }
}
