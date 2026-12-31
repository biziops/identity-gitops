import { mountFeed } from "./feed.js?v=stream1";
import { strings } from "./labels.js?v=stream1";
import { repo, name, index, color } from "./product.js?v=stream1";
const doc = document.documentElement,
  lang = doc.lang || "en",
  words = strings[lang] || strings.en;
const main = document.querySelector("main");
if (main && main.querySelector("h1")) start();
function start() {
  const host = document.createElement("div");
  host.style.display = "none";
  host.id = "product-exhibit";
  const root = host.attachShadow({ mode: "open" });
  const $ = (q) => root.querySelector(q);
  const sheet = document.createElement("link");
  sheet.rel = "stylesheet";
  sheet.href = new URL("stage.css?v=stream2", import.meta.url);
  root.innerHTML = `<div class="stage"><aside><canvas aria-label="3D"></canvas><footer><button id="rotate" aria-label="3D ↶">↶</button><button id="reset"></button></footer></aside>
 <section><small></small><h1></h1><p></p><div class="actions"><a id="primary" hidden></a><button id="open"></button><button id="down">GitHub ↓</button></div></section>
 <section><article></article><button id="up" aria-label="↑">↑</button></section></div>`;
  host.style.setProperty("--accent", color);
  const original = main.querySelector("h1");
  const dialog = document.createElement("dialog");
  dialog.className = "exhibit-reader";
  const close = document.createElement("button");
  close.type = "button";
  close.textContent = "×";
  close.setAttribute("aria-label", "Esc");
  close.onclick = () => dialog.close();
  const style = document.createElement("style");
  style.textContent = `
 html:has(#product-exhibit),body:has(#product-exhibit){overflow-x:clip}
 body:has(#product-exhibit) re8ch-footer{display:block;max-height:72svh;overflow:auto}
 body:has(#product-exhibit)>footer{max-height:20svh;overflow:auto}
 html:has(.exhibit-reader[open]){overflow:hidden}
 dialog.exhibit-reader{position:fixed;inset:0;width:100%;max-width:none;max-height:none;height:100dvh;background:var(--bg,Canvas);color:inherit;border:0;margin:0;padding:46px 0 20px;overflow:auto;overscroll-behavior:contain}
 .exhibit-reader:not([open]){display:none!important}
 dialog.exhibit-reader>button:first-child{position:fixed;z-index:999;inset:10px 16px auto auto;border:1px solid #8886;border-radius:50%;background:Canvas;color:CanvasText;font:28px/40px Arial;width:42px;padding:0;cursor:pointer}
 #product-exhibit{display:block;width:100%;max-width:none;margin:auto;position:relative}
 `;
  const reduce = matchMedia("(prefers-reduced-motion: reduce)");
  let topic = main,
    model;
  const go = (y) =>
    scrollTo({ top: y, behavior: reduce.matches ? "instant" : "smooth" });
  function open() {
    if (!dialog.open) dialog.showModal();
    dialog.scrollTop = 0;
    if (topic !== main) topic.scrollIntoView({ block: "start" });
  }
  $("#open").textContent = words[0] + " ↗";
  $("#open").onclick = open;
  $("#reset").textContent = words[8];
  $("#down").onclick = () =>
    go(scrollY + $("section+section").getBoundingClientRect().top - 64);
  $("#up").onclick = () => go(0);
  function route() {
    let hash = location.hash.slice(1);
    try {
      hash = decodeURIComponent(hash);
    } catch {}
    const target = hash && document.getElementById(hash);
    topic = target && main.contains(target) ? target : main;
    const block =
      topic === main
        ? original.closest("header,section,article,main")
        : topic.closest("section,header,article") || topic;
    const title = block.querySelector("h1,h2,h3") || original;
    const lead =
      block.querySelector(".lede,.lead,.wide,p:not(.eyebrow)") ||
      main.querySelector(".lede,.lead");
    const copy = title.cloneNode(true);
    copy
      .querySelectorAll("br")
      .forEach((br) => br.replaceWith(/^zh|^ja/.test(lang) ? "" : " "));
    $("h1").textContent = copy.textContent.trim() || name;
    $("h1").classList.toggle("long", $("h1").textContent.length > 42);
    $("p").textContent = lead?.textContent.trim() || "";
    // The page's own call to action leads; opening the full page comes second.
    const action = topic === main && block.querySelector(".links a[href]");
    $("#primary").hidden = !action;
    if (action) {
      $("#primary").href = action.href;
      $("#primary").textContent = action.textContent.trim();
    }
    $("section small").textContent =
      name + "   /   " + (hash && topic !== main ? hash.toUpperCase() : "01");
    if (model)
      model.build(index, color, topic === main ? 0 : 1 + (hash.length % 4));
    if (dialog.open) {
      open();
      return;
    }
    scrollTo(0, 0);
    if (topic !== main && !topic.matches("section,header,article")) open();
  }
  sheet.onload = () => {
    document.head.append(style);
    sheet.onload = null;
    main.before(dialog);
    dialog.append(close, main);
    host.style.removeProperty("display");
    route();
    window.addEventListener("hashchange", route);
    mountFeed(
      $("article"),
      repo,
      lang,
      location.pathname.includes("/community") ? 1 : 0,
    );
    import("./model.js")
      .then((m) => {
        model = m;
        m.build(index, color, topic === main ? 0 : 1);
        $("#rotate").onclick = m.rotate;
        $("#reset").onclick = m.reset;
      })
      .catch(() => {
        $("aside").className = "fallback";
        $("aside").textContent = name;
      });
  };
  root.prepend(sheet);
  // Load the stylesheet before replacing the original, usable document.
  main.before(host);
}
