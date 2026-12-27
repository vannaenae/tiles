// The two moving screens on the features page. Real windows, arranged with the app's own maths (frames.js).
// Each one plays by itself while it is on screen, until the visitor presses its button.
const APPS = { github: '#fff', claude: '#faf9f5', google: '#fff', terminal: '#fff', appstore: '#fff' };
const BAR = 24, still = matchMedia('(prefers-reduced-motion:reduce)').matches;
const byId = id => document.getElementById(id);
function addWindows(stage, names) {
  return names.map(name => {
    const d = document.createElement('div');
    d.className = 'tile'; d.style.background = APPS[name]; d.innerHTML = `<img src="img/win-${name}.jpg" alt="">`;
    return stage.appendChild(d);
  });
}
// Puts a window where the app would, on a screen drawn at (x, y) and w wide inside a stage W units wide.
function put(el, r, [x, y, w, points], W) {
  const s = w / points, u = v => v / W * 100 + 'cqw';
  Object.assign(el.style, { left: u(x + r.x * s), top: u(y + (r.y + BAR) * s), width: u(r.w * s), height: u(r.h * s) });
}
function play(stage, button, step, every) {
  let timer, stopped = still;
  button.onclick = () => { stopped = true; clearInterval(timer); step(); };
  new IntersectionObserver(([e]) => {
    clearInterval(timer);
    if (e.isIntersecting && !stopped) timer = setInterval(step, every);
  }, { threshold: .5 }).observe(stage);
}

// Unplugging: two windows on each screen, then all four on the laptop.
{
  const stage = byId('dock'), button = byId('unplug'), caption = byId('dock-now');
  const [google, terminal, github, appstore] = addWindows(stage, ['google', 'terminal', 'github', 'appstore']);
  // x, y and width as drawn, then the screen's width in points. They match .monitor and .laptop in site.css.
  const MONITOR = [20, 10, 600, 2560], LAPTOP = [680, 205, 300, 1512];
  let plugged = false;
  const step = () => {
    plugged = !plugged; stage.classList.toggle('unplugged', !plugged);
    const lap = frames('dwindle', plugged ? 2 : 4, 1512, 945 - BAR);
    if (plugged) frames('columns', 2, 2560, 1440 - BAR).forEach((r, i) => put([google, terminal][i], r, MONITOR, 1000));
    (plugged ? [github, appstore] : [github, appstore, google, terminal]).forEach((el, i) => put(el, lap[i], LAPTOP, 1000));
    caption.textContent = plugged ? 'Plugged in: two windows on each screen.' : 'Unplugged: all four, in your laptop view.';
    button.textContent = plugged ? 'Unplug the monitor' : 'Plug it back in';
  };
  step(); play(stage, button, step, 3500);
}

// Layouts: the same four windows, one press of the shortcut at a time.
{
  const stage = byId('cycle'), button = byId('next'), caption = byId('cycle-now');
  const tiles = addWindows(stage, ['github', 'claude', 'google', 'terminal']);
  const LAYOUTS = [['dwindle', 'Dwindle'], ['master', 'Master & Stack'], ['columns', 'Columns'], ['grid', 'Grid'], ['scrolling', 'Scrolling: slide along to the rest']];
  let at = -1;
  const step = () => {
    at = (at + 1) % LAYOUTS.length;
    frames(LAYOUTS[at][0], 4, 1512, 945 - BAR).forEach((r, i) => put(tiles[i], r, [0, 0, 1512, 1512], 1512));
    caption.textContent = LAYOUTS[at][1];
  };
  step(); play(stage, button, step, 2600);
}
