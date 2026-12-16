// node ansi2png.js out.png in.ansi [more.ansi ...]: render `tmux capture-pane -e -p` output to PNG
// with Playwright's Chromium. With several inputs, out.png contains %d (the frame number).
// Env: FONT_DIR (JetBrainsMono Nerd Font Mono .ttf files), COLS, SCALE, BG, FG, FONT_SIZE, LINE_H.
const fs = require('fs'), path = require('path');
const { chromium } = require(process.env.PW || 'playwright');
const FONT = process.env.FONT_DIR;
const BG = process.env.BG || '#0d1117', FG = process.env.FG || '#e6edf3';
const SIZE = +(process.env.FONT_SIZE || 15), LH = +(process.env.LINE_H || 20), PAD = +(process.env.PAD || 14);
const base16 = ['#000000','#cd3131','#0dbc79','#e5e510','#2472c8','#bc3fbc','#11a8cd','#e5e5e5',
  '#666666','#f14c4c','#23d18b','#f5f543','#3b8eea','#d670d6','#29b8db','#ffffff'];
function c256(n) {
  if (n < 16) return base16[n];
  if (n < 232) { n -= 16; const v = x => x ? 55 + x * 40 : 0; return `rgb(${v(Math.floor(n/36))},${v(Math.floor(n/6)%6)},${v(n%6)})`; }
  const g = 8 + (n - 232) * 10; return `rgb(${g},${g},${g})`;
}
const esc = s => s.replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/>/g,'&gt;');
function toHtml(text) {
  const lines = text.replace(/\n$/, '').split('\n');
  let st = {};
  return lines.map(line => {
    let out = '', buf = '';
    const flush = () => {
      if (!buf) return;
      let fg = st.fg || FG, bg = st.bg;
      if (st.rev) { const f = fg; fg = bg || BG; bg = f; }
      const css = [`color:${fg}`];
      if (bg) css.push(`background:${bg}`);
      if (st.bold) css.push('font-weight:700');
      if (st.it) css.push('font-style:italic');
      if (st.dim) css.push('opacity:.6');
      const dec = [st.ul && 'underline', st.strike && 'line-through'].filter(Boolean);
      if (dec.length) css.push(`text-decoration:${dec.join(' ')}`, `text-decoration-color:${st.ulc || fg}`, st.curl ? 'text-decoration-style:wavy' : '');
      out += `<span style="${css.join(';')}">${esc(buf)}</span>`; buf = '';
    };
    const re = /\x1b\[([0-9;:]*)m/g; let last = 0, m;
    while ((m = re.exec(line))) {
      buf += line.slice(last, m.index); last = re.lastIndex; flush();
      const p = m[1] === '' ? ['0'] : m[1].split(';');
      for (let i = 0; i < p.length; i++) {
        const x = p[i];
        if (x.includes(':')) { const [a, b] = x.split(':'); if (a === '4') { st.ul = b !== '0'; st.curl = b === '3'; } continue; }
        const n = +x;
        if (n === 0) st = {};
        else if (n === 1) st.bold = true; else if (n === 2) st.dim = true; else if (n === 3) st.it = true;
        else if (n === 4) st.ul = true; else if (n === 7) st.rev = true; else if (n === 9) st.strike = true;
        else if (n === 22) { st.bold = false; st.dim = false; } else if (n === 23) st.it = false;
        else if (n === 24) { st.ul = false; st.curl = false; } else if (n === 27) st.rev = false; else if (n === 29) st.strike = false;
        else if (n >= 30 && n <= 37) st.fg = base16[n-30]; else if (n >= 90 && n <= 97) st.fg = base16[n-82];
        else if (n >= 40 && n <= 47) st.bg = base16[n-40]; else if (n >= 100 && n <= 107) st.bg = base16[n-92];
        else if (n === 39) st.fg = null; else if (n === 49) st.bg = null; else if (n === 59) st.ulc = null;
        else if (n === 38 || n === 48 || n === 58) {
          let col;
          if (p[i+1] === '2') { col = `rgb(${p[i+2]},${p[i+3]},${p[i+4]})`; i += 4; }
          else if (p[i+1] === '5') { col = c256(+p[i+2]); i += 2; }
          if (n === 38) st.fg = col; else if (n === 48) st.bg = col; else st.ulc = col;
        }
      }
    }
    buf += line.slice(last); flush();
    return `<div class="l">${out || ' '}</div>`;
  }).join('');
}
function page(body, cols) {
  const f = (file, w, s) => `@font-face{font-family:T;src:url("file://${FONT}/${file}");font-weight:${w};font-style:${s}}`;
  return `<!doctype html><meta charset="utf-8"><style>
${f('JetBrainsMonoNerdFontMono-Regular.ttf',400,'normal')}${f('JetBrainsMonoNerdFontMono-Bold.ttf',700,'normal')}
${f('JetBrainsMonoNerdFontMono-Italic.ttf',400,'italic')}${f('JetBrainsMonoNerdFontMono-BoldItalic.ttf',700,'italic')}
html,body{margin:0;background:${BG}}
#t{display:inline-block;padding:${PAD}px ${PAD+4}px;font-family:T;font-size:${SIZE}px;line-height:${LH}px;color:${FG};
  white-space:pre;font-variant-ligatures:none;font-feature-settings:"liga" 0,"calt" 0}
.l{height:${LH}px;width:${cols}ch;overflow:hidden}
.l span{display:inline-block;height:${LH}px;vertical-align:top}
</style><div id="t">${body}</div>`;
}
(async () => {
  const [out, ...ins] = process.argv.slice(2);
  const browser = await chromium.launch();
  const pg = await browser.newPage({ deviceScaleFactor: +(process.env.SCALE || 2), viewport: { width: 400, height: 300 } });
  for (let k = 0; k < ins.length; k++) {
    const text = fs.readFileSync(ins[k], 'utf8');
    const cols = +(process.env.COLS || 200);
    const html = path.join(path.dirname(ins[k]), path.basename(ins[k]) + '.html');
    fs.writeFileSync(html, page(toHtml(text), cols));
    await pg.goto('file://' + html);
    await pg.evaluate(() => document.fonts.ready);
    const el = await pg.$('#t');
    const box = await el.boundingBox();
    await pg.setViewportSize({ width: Math.ceil(box.width), height: Math.ceil(box.height) });
    await el.screenshot({ path: ins.length > 1 ? out.replace('%d', String(k).padStart(4, '0')) : out });
  }
  await browser.close();
})();
