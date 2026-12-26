import * as T from "./three.module.min.js";
const scene = new T.Scene(),
  camera = new T.PerspectiveCamera(34, 1, 0.1, 50),
  root = new T.Group();
const canvas = document
    .querySelector("#product-exhibit")
    .shadowRoot.querySelector("canvas"),
  renderer = new T.WebGLRenderer({ canvas, antialias: true, alpha: true });
scene.add(root, new T.HemisphereLight(0xffffff, 0x8191ae, 1.6));
camera.position.z = 9;
const env = document.createElement("canvas");
env.width = 1024;
env.height = 512;
const ctx = env.getContext("2d");
ctx.fillStyle = "#202636";
ctx.fillRect(0, 0, 1024, 512);
for (const [x, y, w, h] of [
  [0, 0, 1024, 154],
  [20, 150, 145, 230],
  [338, 80, 25, 330],
  [480, 140, 211, 120],
  [785, 180, 80, 290],
  [0, 415, 1024, 97],
]) {
  ctx.fillStyle = "white";
  ctx.fillRect(x, y, w, h);
}
scene.environment = new T.CanvasTexture(env);
scene.environment.mapping = T.EquirectangularReflectionMapping;
const light = new T.DirectionalLight(0xffffff, 2.3);
light.position.set(-3, 6, 4);
scene.add(light);
const V = (...a) => new T.Vector3(...a),
  tau = Math.PI * 2;
let yaw = 0,
  drag,
  spread = 0,
  phase = 0,
  spin = 0,
  part = 0;
canvas.onpointerdown = (e) => {
  drag = [e.clientX, yaw];
  canvas.setPointerCapture(e.pointerId);
};
canvas.onlostpointercapture = () => (drag = null);
canvas.onpointermove = (e) => {
  if (drag) yaw = drag[1] + (e.clientX - drag[0]) * 0.012;
};
export function reset() {
  yaw = 0;
  spin = 0;
}
export function build(i, color, page) {
  reset();
  part = page;
  lastFrame = "";
  root.traverse((m) => {
    m.geometry?.dispose();
    m.material?.dispose();
  });
  root.clear();
  const metal = new T.MeshStandardMaterial({
    color: 0xdde5ef,
    metalness: 0.93,
    roughness: 0.19,
  });
  const vivid = new T.MeshStandardMaterial({
    color,
    metalness: 0.36,
    roughness: 0.23,
    emissive: color,
    emissiveIntensity: 0.28,
  });
  const ink = new T.MeshStandardMaterial({
    color: 0x192333,
    metalness: 0.68,
    roughness: 0.31,
  });
  function add(g, m, p = V(), delta = V()) {
    const a = new T.Mesh(g, m);
    root.add(a);
    a.position.copy(p);
    a.userData = { p, delta };
    return a;
  }
  const ball = (p, r, m, d) => add(new T.SphereGeometry(r, 24, 16), m, p, d);
  const ring = (r, t, m, p, d) =>
    add(new T.TorusGeometry(r, t, 12, 120), m, p, d);
  const path = (pts, r, m, d) =>
    add(
      new T.TubeGeometry(new T.CatmullRomCurve3(pts), 100, r, 8, false),
      m,
      V(),
      d,
    );
  const seq = (n, f) => Array.from({ length: n }, (_, j) => f(j / (n - 1), j));
  if (i === 0) {
    ball(V(), 1.38, ink);
    const dots = [];
    for (let j = 0; j < 5600; j++) {
      const y = 1 - j / 2800,
        a = j * 2.39996,
        r = Math.sqrt(1 - y * y),
        x = r * Math.sin(a),
        z = r * Math.cos(a);
      if (
        Math.cos(x * 7 + y * 4) +
          Math.sin(y * 9 + z * 3) +
          Math.cos(z * 8 + x * 4) >
        -0.3
      )
        dots.push(x * 1.41, y * 1.41, z * 1.41);
    }
    const cloud = new T.Points(
      new T.BufferGeometry().setAttribute(
        "position",
        new T.Float32BufferAttribute(dots, 3),
      ),
      new T.PointsMaterial({ size: 0.032, color: 0xcbd8f1 }),
    );
    root.add(cloud);
    seq(14, (_, j) => {
      const a = j * 2.4,
        b = j * 0.69,
        u = V(Math.cos(a), Math.sin(a), 0.45 * Math.sin(b)).normalize(),
        v = V(-Math.sin(a), Math.cos(a), Math.cos(b)).normalize();
      const d = u.clone().multiplyScalar(0.36);
      path(
        seq(28, (t) =>
          u
            .clone()
            .multiplyScalar(
              1.43 + Math.sin(t * Math.PI) * (0.35 + (j % 4) * 0.12),
            )
            .addScaledVector(v, (t - 0.5) * 2.5)
            .normalize()
            .multiplyScalar(
              1.43 + Math.sin(t * Math.PI) * (0.35 + (j % 4) * 0.12),
            ),
        ),
        j % 3 ? 0.013 : 0.027,
        j % 3 ? metal : vivid,
        d,
      );
      ball(u.clone().multiplyScalar(1.78 + (j % 4) * 0.12), 0.064, vivid, d);
    });
    ring(2.18, 0.013, ink).rotation.x = 1.28;
  } else if (i === 1) {
    for (const s of [-1, 1]) {
      const d = V(s * 0.45, 0, 0);
      for (let k = 0; k < 7; k++)
        ring(
          0.94 - k * 0.035,
          0.085,
          k === 2 ? vivid : metal,
          V(s * (0.85 + k * 0.145), 0, 0),
          d,
        ).rotation.y = 1.57;
      ball(V(s * 1.4, 0, 0), 0.54, ink, d);
    }
    seq(18, (t) =>
      path(
        seq(20, (u) =>
          V(
            3 * u - 1.5,
            0.42 * Math.cos(t * tau + u * 3),
            0.42 * Math.sin(t * tau + u * 3),
          ),
        ),
        0.023,
        vivid,
      ),
    );
  } else if (i === 2 || i === 6) {
    seq(44, (t, j) => {
      const z = (t - 0.5) * 2.7;
      path(
        seq(80, (u) => {
          const x = 4.5 * u - 2.25;
          return i === 2
            ? V(
                x,
                1.14 * Math.sin(x * 1.42 + z) * Math.cos(z * 0.75),
                z * Math.cos(x * 1.2),
              )
            : V(
                x,
                Math.sin(x * 6 + z) * Math.exp(-x * x * 1.7) * 1.46 +
                  0.22 * Math.sin(3 * x + z),
                z,
              );
        }),
        0.021,
        j % 11 < 3 ? vivid : j % 11 === 4 ? ink : metal,
        V(0, z * 0.45, z * 0.27),
      );
    });
  } else if (i === 4) {
    seq(30, (t, j) =>
      path(
        seq(110, (u) => {
          const a = tau * u,
            b = t * tau + 2 * a;
          return V(
            1.75 * Math.cos(a) + 0.34 * Math.cos(b),
            1.04 * Math.sin(2 * a) + 0.3 * Math.sin(b),
            0.56 * Math.sin(a) + 0.32 * Math.cos(b),
          );
        }),
        0.038,
        j < 9 ? vivid : j < 13 ? ink : metal,
        V(0, (t - 0.5) * 1.6, 0),
      ),
    );
  } else {
    for (let j = -1; j <= 1; j++) {
      const d = V(0, j * 0.85, 0),
        y = j * 0.62;
      if (i === 3) {
        ring(1.32, 0.265, j === 0 ? vivid : metal, V(0, y, 0), d).rotation.x =
          1.57;
        for (let k = 0; k < 48; k++)
          ring(
            0.267,
            0.012,
            ink,
            V(
              1.32 * Math.cos((k * tau) / 48),
              y,
              1.32 * Math.sin((k * tau) / 48),
            ),
            d,
          ).rotation.y = (-k * tau) / 48;
      } else {
        for (let k = 0; k < 12; k++)
          add(
            new T.BoxGeometry(0.216, 0.52, 2.54),
            k === 5 + j ? vivid : metal,
            V((k - 5.5) * 0.24, y, 0),
            d,
          );
        for (let k = 0; k < 12; k++)
          ball(
            V((k - 5.5) * 0.24, y - 0.12, 1.28),
            0.035,
            k % 3 ? ink : vivid,
            d,
          );
      }
    }
    if (i === 3) ball(V(), 0.74, ink);
  }
  root.rotation.z = [-0.32, 0.36, -0.24, -0.39, 0.39, -0.15, 0.05][i];
}
const reduce = matchMedia("(prefers-reduced-motion: reduce)");
let last = 0,
  lastFrame = "";
function draw(now) {
  requestAnimationFrame(draw);
  if (document.hidden || document.querySelector(".exhibit-reader[open]"))
    return;
  if (now - last < 30) return;
  const dt = Math.min(0.08, (now - last) / 1000);
  last = now;
  const w = canvas.clientWidth,
    h = canvas.clientHeight;
  if (!w || !h) return;
  const ratio = Math.min(1.6, devicePixelRatio);
  if (
    canvas.width !== Math.floor(w * ratio) ||
    canvas.height !== Math.floor(h * ratio)
  ) {
    renderer.setPixelRatio(ratio);
    renderer.setSize(w, h, false);
    camera.aspect = w / h;
    camera.updateProjectionMatrix();
  }
  const t = Math.min(1, Math.max(0, scrollY) / Math.max(1, innerHeight - 90));
  const ease = reduce.matches ? 1 : 1 - Math.exp(-dt * 9);
  spread += (t - spread) * ease;
  spin += (yaw - spin) * ease;
  if (!reduce.matches && !drag) phase += dt * 0.32;
  root.rotation.y =
    -0.46 + part * 0.32 + spin + spread * 1.29 + 0.17 * Math.sin(phase);
  root.rotation.x = 0.43 + 0.26 * spread + 0.08 * Math.cos(phase);
  root.scale.setScalar(Math.min(1, w / h) * 1.03);
  for (const a of root.children)
    if (a.userData.p)
      a.position.copy(a.userData.p).addScaledVector(a.userData.delta, spread);
  const frame = [spin, spread, phase, w, h, part].join();
  if (reduce.matches && frame === lastFrame) return;
  lastFrame = frame;
  renderer.render(scene, camera);
}
requestAnimationFrame(draw);
export function rotate() {
  yaw -= 0.65;
}
