/* From RE8CH User Hub.
   Clear glass. Each glass panel redraws the page honeycomb as seen through a lens:
   slightly magnified in the flat middle, and bent, dispersed, lit and shaded at the rim.
   Every knob is a --lens-* or --grid-* token in hub.css. Pure 2D canvas: no WebGL,
   nothing to recompute on scroll because the lattice scrolls with the page. */
(() => {
  const HEX = 'M0 -16.17 14 -8.08 14 8.08 0 16.17 -14 8.08 -14 -8.08ZM28 -16.17 42 -8.08 42 8.08 28 16.17 14 8.08 14 -8.08ZM14 8.08 28 16.17 28 32.33 14 40.41 0 32.33 0 16.17ZM0 32.33 14 40.41 14 56.58 0 64.66 -14 56.58 -14 40.41ZM28 32.33 42 40.41 42 56.58 28 64.66 14 56.58 14 40.41Z';
  // The three rhombus faces of every hexagon (top, left, right) for the cube relief.
  const FACES = ['M0 0 -14 -8.08 0 -16.17 14 -8.08ZM28 0 14 -8.08 28 -16.17 42 -8.08ZM14 24.25 0 16.17 14 8.08 28 16.17ZM0 48.5 -14 40.42 0 32.33 14 40.42ZM28 48.5 14 40.42 28 32.33 42 40.42Z', 'M0 0 -14 -8.08 -14 8.08 0 16.17ZM28 0 14 -8.08 14 8.08 28 16.17ZM14 24.25 0 16.17 0 32.33 14 40.42ZM0 48.5 -14 40.42 -14 56.58 0 64.67ZM28 48.5 14 40.42 14 56.58 28 64.67Z', 'M0 0 14 -8.08 14 8.08 0 16.17ZM28 0 42 -8.08 42 8.08 28 16.17ZM14 24.25 28 16.17 28 32.33 14 40.42ZM0 48.5 14 40.42 14 56.58 0 64.67ZM28 48.5 42 40.42 42 56.58 28 64.67Z'];
  const TILE_W = 28, TILE_H = 97;

  // Where a pixel of a w×h rounded panel sits in the rim: null in the flat middle or outside,
  // otherwise k (0 at the inner edge of the rim, 1 at the panel edge) and the outward normal.
  function rim(px, py, w, h, radius, bevel) {
    const hx = w / 2, hy = h / 2;
    const qx = Math.abs(px - hx) - (hx - radius), qy = Math.abs(py - hy) - (hy - radius);
    const ax = Math.max(qx, 0), ay = Math.max(qy, 0), len = Math.hypot(ax, ay);
    const inside = radius - len - Math.min(Math.max(qx, qy), 0);
    if (inside <= 0 || inside >= bevel) return null;
    let nx, ny;
    if (qx > 0 && qy > 0) { nx = ax / len; ny = ay / len; } else if (qx > qy) { nx = 1; ny = 0; } else { nx = 0; ny = 1; }
    return { k: 1 - inside / bevel, nx: px < hx ? -nx : nx, ny: py < hy ? -ny : ny };
  }

  // The lattice point a panel pixel shows: the middle magnifies about the panel centre,
  // the rim adds a pull along the normal that grows towards the edge.
  function source(px, py, w, h, magnify, pull, edge) {
    const sx = w / 2 + (px - w / 2) / magnify, sy = h / 2 + (py - h / 2) / magnify;
    return edge ? [sx + edge.nx * pull * edge.k * edge.k, sy + edge.ny * pull * edge.k * edge.k] : [sx, sy];
  }

  function settings(style) {
    const number = (name, fallback) => { const value = parseFloat(style.getPropertyValue(name)); return Number.isFinite(value) ? value : fallback; };
    const light = (style.getPropertyValue('--lens-light').trim() || '-.5 -.86').split(/\s+/).map(Number);
    const norm = Math.hypot(light[0], light[1]) || 1;
    return {
      on: number('--lens', 1) > 0, bevel: number('--lens-bevel', 26), power: number('--lens-power', 1.9), magnify: Math.max(1, number('--lens-magnify', 1.06)),
      aberration: number('--lens-aberration', .14), specular: number('--lens-specular', .75), shade: number('--lens-shade', .22),
      lx: light[0] / norm, ly: light[1] / norm, line: style.getPropertyValue('--grid-line').trim() || '#808080', alpha: number('--hex-field', .5) * .7,
      inner: Math.min(1, Math.max(0, number('--lens-inner', .5))), fill: style.getPropertyValue('--lens-fill').trim() || '#ffffff',
      depth: Math.max(0, number('--hex-depth', 0)), shadeInk: style.getPropertyValue('--hex-shade').trim() || '#000',
      faces: (style.getPropertyValue('--hex-face-opacity').trim() || '0 1 .45').split(/\s+/).map(Number),
    };
  }

  if (typeof document === 'undefined') return { rim, source, settings };

  const root = document.documentElement;
  const targets = '.glass, .quick-link';
  const painted = new WeakMap();
  let tile = null, tileKey = '';

  function colour(css) { const c = document.createElement('canvas'); c.width = c.height = 1; const x = c.getContext('2d'); x.fillStyle = css; x.fillRect(0, 0, 1, 1); return x.getImageData(0, 0, 1, 1).data; }

  function lattice(s, scale) {
    const key = [s.line, s.alpha, s.depth, s.shadeInk, s.faces, scale].join();
    if (tile && key === tileKey) return tile;
    const c = document.createElement('canvas'); c.width = TILE_W * scale; c.height = TILE_H * scale;
    const x = c.getContext('2d'); x.scale(scale, scale);
    // Cube relief first, the same faces and greys as body::after, then the outline on top.
    if (s.depth > 0) {
      x.fillStyle = s.shadeInk;
      // Each 48.5px band shows one copy of the face tile, clipped to the band as the CSS mask is,
      // so a hexagon on the seam is not painted twice.
      for (const dy of [0, 48.5]) FACES.forEach((d, n) => { const a = s.depth * (s.faces[n] || 0); if (a > 0) { x.save(); x.beginPath(); x.rect(0, dy, TILE_W, 48.5); x.clip(); x.translate(0, dy); x.globalAlpha = a; x.fill(new Path2D(d)); x.restore(); } });
    }
    x.strokeStyle = s.line; x.globalAlpha = s.alpha; x.lineWidth = 1;
    const path = new Path2D(HEX); x.stroke(path); x.translate(0, 48.5); x.stroke(path);
    tileKey = key; tile = { canvas: c, w: c.width, h: c.height, a: x.getImageData(0, 0, c.width, c.height).data, ink: colour(s.line) };
    return tile;
  }

  function paint(el, s) {
    const r = el.getBoundingClientRect();
    if (r.width < 48 || r.height < 48) return;
    let scale = Math.min(2, Math.max(1, Math.round(window.devicePixelRatio || 1)));
    if (r.width * r.height * scale * scale > 6e6) scale = 1;
    const w = Math.round(r.width * scale), h = Math.round(r.height * scale);
    const ox = Math.round((r.left + window.scrollX) * scale), oy = Math.round((r.top + window.scrollY) * scale);
    const css = getComputedStyle(el), radius = Math.min(parseFloat(css.borderTopLeftRadius) || 0, r.width / 2, r.height / 2) * scale;
    const key = [w, h, ox, oy, radius, root.dataset.theme, JSON.stringify(s)].join();
    if (painted.get(el) === key) return;
    const t = lattice(s, scale), c = document.createElement('canvas'); c.width = w; c.height = h;
    const x = c.getContext('2d'), m = s.magnify, cx = w / 2, cy = h / 2;
    x.save(); x.translate(cx, cy); x.scale(m, m); x.translate(-(ox + cx), -(oy + cy)); x.fillStyle = x.createPattern(t.canvas, 'repeat'); x.globalAlpha = s.inner;
    x.fillRect(ox + cx - cx / m - 1, oy + cy - cy / m - 1, w / m + 2, h / m + 2); x.restore();
    const bevel = Math.min(s.bevel * scale, w / 3, h / 3), pull = bevel * s.power, img = x.getImageData(0, 0, w, h), o = img.data, ta = t.a, tw = t.w, th = t.h, ink = t.ink;
    // The panel's own fill says whether it is a dark or a light glass, whatever set the theme.
    const base = colour(s.fill), dark = base[0] * .299 + base[1] * .587 + base[2] * .114 < 128;
    const alphaAt = (u, v) => { u = ((u % tw) + tw) % tw; v = ((v % th) + th) % th; const x0 = u | 0, y0 = v | 0, x1 = (x0 + 1) % tw, y1 = (y0 + 1) % th, fx = u - x0, fy = v - y0;
      return ((ta[(y0 * tw + x0) * 4 + 3] * (1 - fx) + ta[(y0 * tw + x1) * 4 + 3] * fx) * (1 - fy) + (ta[(y1 * tw + x0) * 4 + 3] * (1 - fx) + ta[(y1 * tw + x1) * 4 + 3] * fx) * fy) / 255; };
    for (let py = 0; py < h; py += 1) {
      const band = py < bevel || py >= h - bevel;
      for (let px = 0; px < w; px += 1) {
        if (!band && px >= bevel && px < w - bevel) { px = Math.ceil(w - bevel) - 1; continue; }
        const edge = rim(px + .5, py + .5, w, h, radius, bevel);
        if (!edge) continue;
        const i = (py * w + px) * 4, at = (spread) => { const [sx, sy] = source(px + .5, py + .5, w, h, m, pull * spread, edge); return alphaAt(sx + ox, sy + oy); };
        // Each colour bends a little differently, as it does in real glass.
        const aR = at(1 - s.aberration), aG = at(1), aB = at(1 + s.aberration), top = Math.max(aR, aG, aB, 1e-4);
        const far = dark ? 0 : 255;
        let R = ink[0] * (aR / top) + far * (1 - aR / top), G = ink[1] * (aG / top) + far * (1 - aG / top), B = ink[2] * (aB / top) + far * (1 - aB / top), A = top;
        // Light catches the rim that faces it; the opposite rim falls into shade.
        const facing = edge.nx * s.lx + edge.ny * s.ly;
        const glow = Math.min(1, s.specular * Math.pow(Math.max(0, facing), 1.5) * Math.pow(edge.k, 2.5) * (dark ? .5 : 1)), dim = Math.min(1, s.shade * Math.max(0, -facing) * edge.k * edge.k);
        let next = A + glow * (1 - A); R = (R * A + 255 * glow * (1 - A)) / next; G = (G * A + 255 * glow * (1 - A)) / next; B = (B * A + 255 * glow * (1 - A)) / next; A = next;
        next = A + dim * (1 - A); R = R * A / next; G = G * A / next; B = B * A / next; A = next;
        // Fade into the flat middle so the rim has no hard inner line.
        const mix = Math.min(1, edge.k * 4), was = o[i + 3] / 255, out = A * mix + was * (1 - mix);
        if (out > 0) { o[i] = (R * A * mix + o[i] * was * (1 - mix)) / out; o[i + 1] = (G * A * mix + o[i + 1] * was * (1 - mix)) / out; o[i + 2] = (B * A * mix + o[i + 2] * was * (1 - mix)) / out; }
        o[i + 3] = 255 * out;
      }
    }
    x.putImageData(img, 0, 0);
    el.style.backgroundImage = `url("${c.toDataURL('image/png')}")`;
    painted.set(el, key);
  }

  let timer = 0;
  function refresh() {
    let s;
    try { s = settings(getComputedStyle(root)); } catch { return; }
    if (!s.on) { delete root.dataset.lens; document.querySelectorAll(targets).forEach((el) => { if (painted.has(el)) { el.style.backgroundImage = ''; painted.delete(el); } }); return; }
    try { document.querySelectorAll(targets).forEach((el) => paint(el, s)); root.dataset.lens = 'on'; } catch { delete root.dataset.lens; }
  }
  const schedule = () => { clearTimeout(timer); timer = setTimeout(refresh, 120); };
  new MutationObserver(schedule).observe(document.body, { childList: true, subtree: true, attributes: true, attributeFilter: ['class', 'hidden'] });
  new MutationObserver(schedule).observe(root, { attributes: true, attributeFilter: ['data-theme', 'class'] });
  if (typeof ResizeObserver === 'function') new ResizeObserver(schedule).observe(document.body);
  window.addEventListener('load', schedule);
  schedule();
  return { rim, source, settings, refresh };
})();
