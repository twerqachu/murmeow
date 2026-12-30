// The squares of the app, see PixelScene.swift, PixelBoard.swift and NotebookCover.swift: the same sums, so that the same
// note and the same notebook look alike here and there.
export const ROWS = 16;
const U64 = (1n << 64n) - 1n, known = new Map();

function hash(x, y, z) {
  let h = BigInt.asUintN(64, BigInt(x * 73856093) ^ BigInt(y * 19349663) ^ BigInt(z * 83492791));
  h = ((h ^ (h >> 33n)) * 0xff51afd7ed558ccdn) & U64;
  h = ((h ^ (h >> 33n)) * 0xc4ceb9fe1a85ec53n) & U64;
  return Number((h ^ (h >> 33n)) >> 11n) / 2 ** 53;
}
/** A strip asks for the same thousands of numbers fourteen times a second. */
function noise(x, y, z) {
  const k = `${x},${y},${z}`;
  let v = known.get(k);
  if (v === undefined) { if (known.size > 60000) known.clear(); known.set(k, (v = hash(x, y, z))); }
  return v;
}
const clamp = (v) => Math.max(0, Math.min(1, v)), smooth = (x) => { const v = clamp(x); return v * v * (3 - 2 * v); };

/** As the app counts it: by the letters of the number, in capitals. */
export function seedOf(id) {
  let h = 2166136261;
  for (const c of new TextEncoder().encode(id.toUpperCase())) h = Math.imul(h ^ c, 16777619) >>> 0;
  return h % 1000000;
}

// MARK: The cat

export const HEAD = ["#.....#", "##...##", "#######", "#.###.#", "###.###", ".#####."];
function sitting({ shut, ear, meow, tail = 0 }) {
  const head = [ear ? "#......" : "#.....#", "##...##", "#######", shut ? "#######" : "#.###.#", shut ? "#..#..#" : "###.###", meow ? ".##.##." : ".#####."];
  const sound = meow ? ["....", "....", "...#", ".#.#", "...#", "...."] : Array(6).fill("....");
  const tip = [["..#.", "..#.", "..#."], ["...#", "...#", "..#."], [".#..", "..#.", "..#."]][tail];
  return [...head.map((l, i) => l + sound[i]), ...["..###..", ".#####.", ".######"].map((l, i) => l + tip[i]), ".########..", ".##.##....."];
}
export const asleep = (breath = false, dream = 0) => ["...........", dream > 1 ? ".........##" : "...........", "...........", dream > 0 ? "........#.." : "...........", "#.....#....",
  breath ? "##...##.##." : "##...##....", breath ? "###########" : "#######.##.", "###########", "#..#..#####", "###########", ".#########."];
function walk(step) {
  const n = step % 4, tail = [["..##", "...#", "...#"], [".##.", "..##", "...#"], ["##..", ".##.", "..##"], [".##.", "..##", "...#"]][n];
  const legs = [["...##.##...##.##....", "..##...##.##...##..."], ["....###.....###.....", "....#.##....#.##...."], ["....##......##......", "....##......##......"], ["....###.....###.....", "...##.#....##.#....."]][n];
  return [...["#.....#.........", "##...##.........", "#######........."].map((l, i) => l + tail[i]), "#.###.#.........##..", "###.#############...", ".################...", "...#############....", "...#############....", ...legs];
}
/** Comes in from the right, sits, sleeps a little and goes on. */
function cat(out, columns, time) {
  const speed = 9, sit = 9, sleep = 12, spot = columns * 0.3, coming = (columns - spot) / speed, going = (spot + 20) / speed, rest = sit + sleep + 2, now = time % (coming + rest + going + 6);
  if (now >= coming + rest + going) return;
  let left, picture;
  if (now < coming || now > coming + rest) {
    left = Math.round(now < coming ? columns - now * speed : spot - (now - coming - rest) * speed);
    picture = walk(Math.floor(now * 8));
  } else {
    left = Math.round(spot);
    const s = now - coming, tick = Math.floor(s * 5);
    picture = s > sit && s < sit + sleep ? asleep(Math.floor(s / 1.3) % 2 === 1, Math.floor(s / 1.1) % 4)
      : sitting({ shut: [14, 15, 31].includes(tick), ear: [20, 22].includes(tick), meow: tick >= 35 && tick <= 39, tail: [0, 1, 0, 2][Math.floor(tick / 3) % 4] });
  }
  const top = ROWS - 1 - picture.length;
  picture.forEach((line, r) => { for (let c = 0; c < line.length; c++) if (line[c] === "#" && left + c >= 0 && left + c < columns) out[(top + r) * columns + left + c] = 0.92; });
}

// MARK: The sky

const MOON = ["..##.", ".##..", ".##..", ".###.", "..###"];
function star(x, y, time) {
  if (noise(x, y, 1) >= 0.17) return 0;
  const size = noise(x, y, 2), period = 5 + 9 * noise(x, y, 3), phase = (time / period + noise(x, y, 4)) % 1;
  return 0.03 + 0.06 * size + (0.1 + 0.28 * size * size) * Math.exp(-(((phase - 0.5) * period / 0.55) ** 2));
}
const sky = (x, y, time) => (noise(x, y, 11) < 0.4 ? star(x, y, time) : 0);

function scene(columns, time, still) {
  const drift = time * 0.4, whole = Math.floor(drift), part = drift - whole, out = new Float64Array(columns * ROWS);
  for (let y = 0; y < ROWS; y++) for (let x = 0; x < columns; x++) {
    let v = 0;
    if (y < ROWS - 2) v = sky(x + whole, y, time) * (1 - part) + sky(x + whole + 1, y, time) * part;
    else if (y === ROWS - 1) v = 0.1 + 0.1 * noise(x, 0, 12);
    else if (noise(x, 1, 12) < 0.1) v = 0.14;
    if (MOON[y - 2]?.[x - 5] === "#") v = Math.max(v, 0.42);
    out[y * columns + x] = v;
  }
  cat(out, columns, still ? columns * 0.7 / 9 + 1 : time);
  return out;
}

/** What has just been done, as a picture for a moment. */
const SHAPES = {
  check: ["......#", ".....##", "#...##.", "##.##..", ".###..."], trash: ["..###..", "#######", ".#.#.#.", ".#.#.#.", ".#####."], pencil: ["....##.", "...####", "..###..", ".###...", "##....."],
  heart: [".##.##.", "#######", ".#####.", "..###..", "...#..."], fish: ["..###...#", ".#####.##", "#.#######", ".#####.##", "..###...#"], mouse: ["..##......", ".#####....", "#.######..", "########.#", ".#....#.##"],
  yarn: [".###......", "#+#+#.....", "##+##.....", "#+#+#.....", ".###.#####"], bird: ["##.....##", ".##...##.", "..##.##..", "...###...", "....#...."], house: ["...#...", "..###..", ".#####.", ".#.###.", ".#.###."],
};
const SURPRISES = ["fish", "mouse", "yarn", "heart", "bird", "house"];
function gather(out, columns, shape, age) {
  const p = SHAPES[shape], w = p[0].length * 2, left = Math.floor((columns - w) / 2), top = (ROWS - p.length * 2) / 2, back = smooth((age - 2.5) / 0.8);
  const dim = 1 - 0.8 * smooth(age / 0.8) * (1 - back);
  for (let i = 0; i < out.length; i++) out[i] *= dim;
  for (let r = 0; r < p.length * 2; r++) for (let c = 0; c < w; c++) {
    const m = p[r >> 1][c >> 1];
    if (m === ".") continue;
    const n = noise(c, r, 50), there = smooth((age - 0.3 * n) / 0.5), far = back || 1 - there, z = back ? 70 : 60;
    const x = Math.round((left + c) * (1 - far) + (columns - 1) * noise(c, r, z) * far), y = Math.round((top + r) * (1 - far) + (ROWS - 1) * noise(c, r, z + 1) * far);
    out[y * columns + x] = Math.max(out[y * columns + x], (m === "+" ? 0.45 : 1) * (back ? (1 - back) ** 1.5 : 0.15 + 0.85 * there));
  }
}
let done = null;
export const show = (shape) => { done = { shape, at: performance.now() }; };

// MARK: On the page

const motion = matchMedia("(prefers-reduced-motion: reduce)"), dark = matchMedia("(prefers-color-scheme: dark)");
const ink = () => (dark.matches ? "255,255,255" : "0,0,0");

function paint(canvas, levels, columns, rows, { pitch, side, grid, width, height }) {
  const k = Math.min(3, devicePixelRatio || 1), w = Math.round(width * k), h = Math.round(height * k), c = canvas.getContext("2d"), rgb = ink();
  if (canvas.width !== w || canvas.height !== h) { canvas.width = w; canvas.height = h; }
  c.clearRect(0, 0, w, h);
  for (let y = 0; y < rows; y++) for (let x = 0; x < columns; x++) {
    const a = Math.max(grid, levels[y * columns + x]);
    if (a < 0.02) continue;
    c.fillStyle = `rgba(${rgb},${Math.min(1, a).toFixed(3)})`;
    const x0 = Math.round(x * pitch * k), y0 = Math.round(y * pitch * k);
    c.fillRect(x0, y0, Math.max(1, Math.round((x * pitch + side) * k) - x0), Math.max(1, Math.round((y * pitch + side) * k) - y0));
  }
}

/** Draws while the canvas is on the page and in sight. */
function alive(canvas, every, draw) {
  let seen = true, last = 0;
  const watch = new IntersectionObserver((e) => { seen = e.at(-1).isIntersecting; });
  watch.observe(canvas);
  const frame = (now) => {
    if (!canvas.isConnected) return watch.disconnect();
    if (seen && now - last >= every() && canvas.clientWidth) { last = now; draw(now / 1000); }
    requestAnimationFrame(frame);
  };
  requestAnimationFrame(frame);
}

const born = performance.now() / 1000;
export function strip() {
  const canvas = document.createElement("canvas");
  canvas.className = "strip";
  canvas.setAttribute("aria-hidden", "true");
  let next = Math.floor(Math.random() * SURPRISES.length);
  canvas.addEventListener("click", () => show(SURPRISES[next++ % SURPRISES.length]));
  const shape = () => (done && performance.now() - done.at < 3300 ? done : null);
  alive(canvas, () => (motion.matches ? 1000 : shape() ? 33 : 71), (now) => {
    const width = canvas.clientWidth, gap = 1.25, columns = Math.max(12, Math.floor((width + gap) / 6)), pitch = (width + gap) / columns, height = pitch * ROWS - gap;
    canvas.style.height = `${height}px`;
    const s = shape(), levels = scene(columns, motion.matches ? 0 : now - born, motion.matches);
    if (s) gather(levels, columns, s.shape, motion.matches ? 1 : (performance.now() - s.at) / 1000);
    paint(canvas, levels, columns, ROWS, { pitch, side: pitch - gap, grid: 0.035, width, height });
  });
  return canvas;
}

/** A drawing of `#`, as the cat that sleeps where there is nothing to show. */
export function drawing(rows, width, frames) {
  const canvas = document.createElement("canvas"), n = rows[0].length, side = width / n;
  canvas.style.width = `${width}px`;
  canvas.style.height = `${side * rows.length}px`;
  canvas.setAttribute("aria-hidden", "true");
  alive(canvas, () => 200, (now) => {
    const p = frames && !motion.matches ? frames(now) : rows;
    paint(canvas, p.flatMap((l) => [...l].map((m) => (m === "#" ? 1 : 0))), n, p.length, { pitch: side, side, grid: 0, width, height: side * p.length });
  });
  return canvas;
}
export const sleeper = () => drawing(asleep(), 88, (now) => asleep(Math.floor(now / 1.2) % 2 === 1, Math.floor(now / 1.2) % 4));

/** The pattern behind a row: drops that flow into each other. */
function clay(columns, rows, seed) {
  const wide = columns / rows, now = seed % 97, own = (k, z) => (seed ? noise(k, seed % 9973, z) : 0), out = new Float64Array(columns * rows);
  const drops = Array.from({ length: seed ? 3 + Math.floor(own(9, 90) * 5) : 5 }, (_, a) => ({
    x: wide * (0.5 + 0.33 * Math.sin(now * (0.31 + 0.07 * a) + 1.9 * a + 2 * Math.PI * own(a, 91))), y: 0.5 + 0.3 * Math.sin(now * (0.43 - 0.05 * a) + 2.7 * a + 2 * Math.PI * own(a, 92)),
    r: 0.105 + 0.04 * Math.sin(now * 0.6 + 1.3 * a) + (seed ? 0.07 * own(a, 93) - 0.03 : 0),
  }));
  for (let y = 0; y < rows; y++) for (let x = 0; x < columns; x++) {
    const u = (x + 0.5) / rows, v = (y + 0.5) / rows;
    let field = 0;
    for (const d of drops) field += (d.r * d.r) / ((u - d.x) ** 2 + (v - d.y) ** 2 + 0.002);
    const body = clamp((field - 0.55) / 0.9), rim = Math.exp(-(((field - 0.8) / 0.22) ** 2)), me = hash(x, y, 31 + seed), g = 0.5 + 0.5 * Math.sin(40 * me);
    out[y * columns + x] = Math.max(me > 0.93 ? 0.22 * g : 0, body * (0.3 + 0.3 * g) + rim * (0.12 + 0.5 * g * g));
  }
  return out;
}
const patterns = new Map();
/** The picture of a recording: 96 by 48 marks from 0 to 3, as `SquareArt`. */
const lit = (lines) => [...lines.join("")].map((m) => [0, 0.3, 0.6, 1][m] ?? 0), pictures = new WeakMap();
/** Drawn when the row comes into sight; the style sheet fades it out towards the words. */
const rowsInSight = new IntersectionObserver((all) => {
  for (const e of all) {
    if (!e.isIntersecting) continue;
    rowsInSight.unobserve(e.target);
    const seed = Number(e.target.dataset.seed), own = pictures.get(e.target);
    if (own) { paint(e.target, lit(own), 96, 48, { pitch: 3, side: 2.4, grid: 0, width: 288, height: 144 }); continue; }
    if (!patterns.has(seed)) patterns.set(seed, clay(96, 48, seed));
    paint(e.target, patterns.get(seed), 96, 48, { pitch: 3, side: 2.4, grid: 0, width: 288, height: 144 });
  }
}, { rootMargin: "200px" });
export function backdrop(id, squares) {
  const canvas = document.createElement("canvas");
  if (squares?.length === 48 && squares.every((l) => l.length === 96)) pictures.set(canvas, squares);
  canvas.className = "backdrop";
  canvas.dataset.seed = seedOf(id);
  canvas.setAttribute("aria-hidden", "true");
  rowsInSight.observe(canvas);
  return canvas;
}

// MARK: Covers

const SIDE = 32;
const creature = (seed) => Array.from({ length: 18 }, (_, y) => {
  const half = Array.from({ length: 9 }, (_, x) => { const edge = 0.2 + 0.08 * x - 0.03 * Math.abs(y - 8.5), n = hash(x, y, 900 + seed); return n < edge ? "#" : n < edge + 0.14 ? "+" : "."; });
  return [...half, ...half.toReversed()].join("");
});
export function cover({ seed, drawn }, stars = []) {
  const art = drawn ?? creature(seed), top = Math.floor((SIDE - art.length) / 2), left = Math.floor((SIDE - (art[0]?.length ?? 0)) / 2), at = (x, y) => art[y - top]?.[x - left] ?? ".";
  const free = (x, y) => [-1, 0, 1].every((b) => [-1, 0, 1].every((a) => at(x + a, y + b) === "."));
  const own = stars.slice(0, 24).map((s) => seedOf(s)), places = [];
  for (const s of own) for (let i = 0; i < 12; i++) {
    const x = Math.floor(hash(s, i, 5) * SIDE), y = Math.floor(hash(s, i, 6) * SIDE);
    if (free(x, y) && !places.some((p) => p.x === x && p.y === y)) { places.push({ x, y, pace: 0.5 + hash(s, 1, 7), turn: 6.3 * hash(s, 2, 7) }); break; }
  }
  const canvas = document.createElement("canvas");
  canvas.className = "cover";
  canvas.setAttribute("aria-hidden", "true");
  alive(canvas, () => (motion.matches ? 1000 : 100), (now) => {
    const time = motion.matches ? 0 : now - born, out = new Float64Array(SIDE * SIDE), pitch = canvas.clientWidth / (SIDE - 0.2);
    for (let y = 0; y < SIDE; y++) for (let x = 0; x < SIDE; x++) {
      const m = at(x, y);
      out[y * SIDE + x] = m === "#" ? 1 : m === "." ? (free(x, y) ? 0.5 * star(x + (seed % 997), y, time) : 0) : 0.42 + 0.14 * Math.sin(time * 1.3 + 6.3 * noise(x, y, 50 + seed));
    }
    for (const p of places) out[p.y * SIDE + p.x] = 0.34 + 0.3 * (0.5 + 0.5 * Math.sin(time * p.pace + p.turn));
    paint(canvas, out, SIDE, SIDE, { pitch, side: pitch * 0.8, grid: 0.06, width: canvas.clientWidth, height: canvas.clientWidth });
  });
  return canvas;
}
