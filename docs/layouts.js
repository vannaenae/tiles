// The layout playground: real app windows you can move. The maths is in frames.js.
// [name, width and height in points, how wide it is drawn next to the widest screen]
const SCREENS = [['MacBook 14″', 1512, 945, .62], ['27″', 2560, 1415, .8], ['34″ ultrawide', 3440, 1415, .92], ['49″', 5120, 1415, 1]];
const LAYOUTS = [['dwindle', 'Dwindle'], ['master', 'Master & Stack'], ['centered', 'Centered Master'], ['columns', 'Columns'], ['thirds', 'Thirds'], ['grid', 'Grid'], ['scrolling', 'Scrolling'], ['monocle', 'Monocle']];
// Real windows, cut from screenshots: [image, its width in points, background below the screenshot].
const WINDOWS = [['github', 784, '#fff'], ['claude', 714, '#faf9f5'], ['google', 708, '#fff'], ['terminal', 714, '#fff'], ['appstore', 784, '#fff']];
const MENU_BAR = 24;
// Like the app, every screen keeps its own view. order[slot] = which window sits in that tile.
const view = (layout, n, order) => ({ layout, n, order, focused: order[0] });
const views = [view('dwindle', 4, [0, 1, 2, 3, 4]), view('master', 5, [1, 0, 3, 2, 4]), view('centered', 5, [0, 1, 3, 2, 4]), view('columns', 5, [3, 0, 1, 2, 4])];
let screen = 0, v = views[0];
let slots = [], tried = false; // tried: the visitor has moved a window, so the hint can go quiet
const desk = document.getElementById('desk'), bar = desk.querySelector('.bar');
const wins = WINDOWS.map(([name, , bg], w) => {
  const d = document.createElement('div');
  d.className = 'win'; d.style.background = bg; d.innerHTML = `<img src="img/win-${name}.jpg" alt="" draggable="false">`;
  d.addEventListener('pointerdown', e => startDrag(e, w));
  d.addEventListener('dblclick', () => { makeMain(w); render(); });
  desk.appendChild(d); return d;
});

function seg(id, items, isOn, pick) {
  const el = document.getElementById(id);
  if (!el.children.length) {
    el.innerHTML = items.map(label => `<button>${label}</button>`).join('');
    [...el.children].forEach((b, i) => b.onclick = () => { pick(i); render(); });
  }
  [...el.children].forEach((b, i) => b.setAttribute('aria-pressed', isOn(i)));
}
function render() {
  seg('screens', SCREENS.map(s => s[0]), i => i === screen, i => v = views[screen = i]);
  seg('layouts', LAYOUTS.map(l => l[1]), i => LAYOUTS[i][0] === v.layout, i => v.layout = LAYOUTS[i][0]);
  const setup = document.getElementById('setup'), mac = desk.parentElement, avail = Math.min(setup.clientWidth - 20, 980);
  const fit = f => avail * (avail < 600 ? (5 + f) / 6 : f); // on a phone every screen is nearly full width
  const [, W, H, F] = SCREENS[screen], width = fit(F), s = width / W;
  setup.style.height = Math.max(...SCREENS.map(([, w, h, f]) => fit(f) * h / w)) + 76 + 'px'; // tallest screen plus bezel and stand
  mac.style.width = width + 20 + 'px'; mac.classList.toggle('laptop', screen === 0);
  desk.style.width = width + 'px'; desk.style.height = Math.round(H * s) + 'px'; bar.style.height = MENU_BAR * s + 'px'; desk.style.setProperty('--s', s);
  const { n, order } = v;
  if (order.indexOf(v.focused) >= n) v.focused = order[0];
  const tiled = frames(v.layout, n, W, H - MENU_BAR);
  if (v.layout === 'scrolling') { // the row slides just far enough to show the focused window
    const f = tiled[order.indexOf(v.focused)], last = tiled[n - 1], gap = tiled[0].x;
    v.off = Math.max(0, Math.min(v.off || 0, last.x + last.w + gap - W));
    v.off = Math.min(Math.max(v.off, f.x + f.w + gap - W), f.x - gap);
    tiled.forEach(r => r.x -= v.off);
  }
  slots = tiled.map(r => ({ x: r.x * s, y: (r.y + MENU_BAR) * s, w: r.w * s, h: r.h * s }));
  order.forEach((w, slot) => {
    const d = wins[w];
    d.classList.toggle('focus', w === v.focused && slot < n);
    d.classList.toggle('nudge', !tried && w === v.focused && slot < n);
    if (slot >= n) { d.style.opacity = 0; d.style.pointerEvents = 'none'; return; }
    const r = slots[slot];
    d.style.opacity = 1; d.style.pointerEvents = ''; d.style.zIndex = w === v.focused ? 2 : 1; d.style.borderRadius = Math.max(3, 10 * s) + 'px';
    // Like the app, a window that has slid away leaves a sliver at the edge.
    Object.assign(d.style, { left: Math.max(6 * s - r.w, Math.min(r.x, width - 6 * s)) + 'px', top: r.y + 'px', width: r.w + 'px', height: r.h + 'px' });
  });
  const [a, b] = slots.slice(-2), full = b && v.layout !== 'monocle' && v.layout !== 'scrolling' && a.x === b.x && a.y === b.y;
  document.getElementById('count').textContent = `${n} window${n === 1 ? '' : 's'} on the ${SCREENS[screen][0]}. ${full ? 'It’s full, so the last ones share a tile, as tabs in the app. ' : ''}Switch screens and come back: each one keeps its own view.`;
}

// Like the app: drag a window onto another to swap them, click to focus, double-click to make it the main window.
function swap(a, b) { [v.order[a], v.order[b]] = [v.order[b], v.order[a]]; }
function makeMain(w) { swap(0, v.order.indexOf(w)); v.focused = w; }
// The next window (or the one before) in the same tile: all of them in Monocle, the last ones on a full screen.
function sameTile(k, step) {
  for (let i = 1; i < v.n; i++) { const j = (k + step * i + v.n) % v.n; if (slots[j].x === slots[k].x && slots[j].y === slots[k].y) return j; }
  return -1;
}
function slotAt(x, y, except) { return slots.findIndex((r, k) => k !== except && x >= r.x && x <= r.x + r.w && y >= r.y && y <= r.y + r.h); }
function startDrag(e, w) {
  const d = wins[w], from = v.order.indexOf(w), x0 = e.clientX, y0 = e.clientY;
  let moved = false, target = -1;
  d.setPointerCapture(e.pointerId);
  const mark = k => wins.forEach((el, i) => el.classList.toggle('drop', k >= 0 && v.order[k] === i));
  const move = ev => {
    const dx = ev.clientX - x0, dy = ev.clientY - y0;
    if (!moved && Math.hypot(dx, dy) < 5) return;
    moved = true; d.classList.add('drag'); d.style.transform = `translate(${dx}px, ${dy}px)`;
    const box = desk.getBoundingClientRect();
    target = v.layout === 'monocle' ? -1 : slotAt(ev.clientX - box.left, ev.clientY - box.top, from); mark(target);
  };
  const up = () => {
    d.removeEventListener('pointermove', move); d.removeEventListener('pointerup', up); d.removeEventListener('pointercancel', up);
    d.classList.remove('drag'); d.style.transform = ''; mark(-1);
    tried = true; const hint = document.getElementById('hint'); hint.classList.add('done'); hint.textContent = 'Double-click a window to make it the main one.';
    if (moved && target >= 0) swap(from, target);
    // Clicking the front window of a shared tile brings the next one forward.
    const next = sameTile(from, 1);
    v.focused = !moved && w === v.focused && next >= 0 ? v.order[next] : w;
    render();
  };
  d.addEventListener('pointermove', move); d.addEventListener('pointerup', up); d.addEventListener('pointercancel', up);
}
// Keyboard, once the screen is focused: arrows move between windows, Return makes one the main window, Space changes layout.
desk.addEventListener('keydown', e => {
  const dir = { ArrowLeft: [-1, 0], ArrowRight: [1, 0], ArrowUp: [0, -1], ArrowDown: [0, 1] }[e.key];
  if (dir) {
    const here = slots[v.order.indexOf(v.focused)], cx = r => r.x + r.w / 2, cy = r => r.y + r.h / 2;
    const ahead = slots.map((r, k) => [k, (cx(r) - cx(here)) * dir[0] + (cy(r) - cy(here)) * dir[1], Math.hypot(cx(r) - cx(here), cy(r) - cy(here))]).filter(c => c[1] > 1).sort((a, b) => a[2] - b[2])[0];
    const k = ahead ? ahead[0] : sameTile(v.order.indexOf(v.focused), dir[0] + dir[1]);
    if (k >= 0) v.focused = v.order[k];
  } else if (e.key === 'Enter') makeMain(v.focused);
  else if (e.key === ' ') v.layout = LAYOUTS[(LAYOUTS.findIndex(l => l[0] === v.layout) + 1) % LAYOUTS.length][0];
  else return;
  e.preventDefault(); render();
});
document.getElementById('add').onclick = () => { v.n = Math.min(WINDOWS.length, v.n + 1); render(); };
document.getElementById('remove').onclick = () => { v.n = Math.max(1, v.n - 1); render(); };
addEventListener('resize', render); render();
