import { strings } from "./labels.js";
export function mountFeed(el, repo, lang, initial = 0) {
  const words = strings[lang] || strings.en;
  const org = repo.split("/")[0],
    base = "https://github.com/" + repo;
  const endpoints = [
    "commits?per_page=12",
    "discussions?sort=updated&direction=desc&per_page=20",
    "issues?state=open&sort=updated&per_page=50",
    "projectsV2?per_page=30",
    "releases?per_page=10",
  ];
  const paths = ["commits", "discussions", "issues", "projects", "releases"];
  const labels = [...words.slice(1, 5), words[9]];
  const format = new Intl.DateTimeFormat(lang, {
    month: "short",
    day: "numeric",
  });
  const clock = new Intl.DateTimeFormat(lang, {
    hour: "2-digit",
    minute: "2-digit",
    second: "2-digit",
  });
  let limitedUntil = 0,
    active = initial,
    seq = 0,
    checked = 0,
    pending;
  const add = (p, tag, text) => {
    const node = document.createElement(tag);
    node.textContent = text;
    p.append(node);
    return node;
  };
  const bar = add(el, "div", ""),
    tabs = add(el, "nav", ""),
    list = add(el, "div", ""),
    foot = add(el, "div", "");
  bar.className = "line";
  foot.className = "line";
  list.className = "results";
  list.setAttribute("aria-live", "polite");
  const link = add(bar, "a", repo + " ↗");
  link.href = base;
  const refresh = add(bar, "button", "↻ " + words[5]);
  const status = add(foot, "small", ""),
    source = add(foot, "a", "");
  labels.forEach((label, i) => {
    add(tabs, "button", label).onclick = () => load(i);
  });
  function draw(data, index) {
    const items = data.filter(
      (x) =>
        !x.pull_request &&
        !x.draft &&
        !x.locked &&
        (index !== 3 || x.public === true) &&
        (index !== 1 ||
          !(
            /agenttown-dispatch/i.test(x.body) ||
            /agentTown 任务池/i.test(x.title)
          )),
    );
    if (index === 1 || index === 2)
      items.sort((a, b) => Date.parse(b.updated_at) - Date.parse(a.updated_at));
    const seen = new Set();
    for (const item of items) {
      const raw =
        item.commit?.message || item.title || item.name || item.tag_name || "";
      const title = raw
        .split("\n")[0]
        .replace(/^(fix|feat|chore|docs|refactor)(\([^)]*\))?:\s*/i, "")
        .replace(/(?:\s*\(#\d+\))+$/, "")
        .trim();
      if (!title || seen.has(title)) continue;
      seen.add(title);
      const url =
        index === 3
          ? "https://github.com/orgs/" +
            org +
            "/projects/" +
            Number(item.number)
          : item.html_url;
      const orgThread =
        index === 1 &&
        url?.startsWith("https://github.com/orgs/" + org + "/discussions/");
      if (
        !orgThread &&
        !url?.startsWith(
          index === 3
            ? "https://github.com/orgs/" + org + "/projects/"
            : base + "/",
        )
      )
        continue;
      const a = add(list, "a", "");
      a.href = url;
      a.target = "_blank";
      a.rel = "noopener";
      const date = new Date(
        item.commit?.committer.date ||
          item.updated_at ||
          item.published_at ||
          item.created_at,
      );
      const stamp = add(a, "time", isNaN(date) ? "" : format.format(date));
      if (!isNaN(date)) stamp.title = date.toLocaleString(lang);
      const copy = add(a, "span", "");
      copy.dir = "auto";
      add(copy, "b", title);
      const description = excerpt(
        item.short_description ||
          item.body ||
          raw.split("\n").slice(1).join("\n"),
        title,
      );
      const meta = [
        index === 0 ? topic(raw, lang) : item.category?.name,
        item.number ? "#" + item.number : "",
        item.comments != null ? "◌ " + item.comments : "",
        description.slice(0, 155),
      ]
        .filter(Boolean)
        .join(" · ");
      if (meta) add(copy, "small", meta);
      add(a, "i", "↗");
      if (list.children.length === 3) break;
    }
    if (!list.children.length) list.textContent = words[6];
  }
  async function load(index) {
    active = index;
    checked = Date.now();
    const id = ++seq;
    pending?.abort();
    pending = new AbortController();
    const abort = pending,
      timer = setTimeout(() => abort.abort(), 12000);
    Array.from(tabs.children).forEach((b, i) =>
      b.setAttribute("aria-pressed", i === index),
    );
    link.textContent = (index === 3 ? org : repo) + " ↗";
    link.href = index === 3 ? "https://github.com/" + org : base;
    source.href =
      index === 3
        ? "https://github.com/orgs/" + org + "/projects"
        : base + "/" + paths[index];
    source.textContent = labels[index] + " ↗";
    list.textContent = "…";
    status.textContent = "";
    try {
      const res = await fetch(
        "https://api.github.com/" +
          (index === 3 ? "orgs/" + org : "repos/" + repo) +
          "/" +
          endpoints[index],
        { signal: abort.signal, cache: "no-store", credentials: "omit" },
      );
      if (!res.ok) {
        if (
          (res.status === 403 || res.status === 429) &&
          res.headers.get("x-ratelimit-remaining") === "0"
        ) {
          limitedUntil =
            Number(res.headers.get("x-ratelimit-reset")) * 1000 ||
            Date.now() + 180000;
          status.textContent =
            "GitHub · ↻ " + clock.format(new Date(limitedUntil));
        }
        throw Error(String(res.status));
      }
      const data = await res.json();
      if (seq !== id) return;
      list.replaceChildren();
      draw(data, index);
      status.textContent = "GitHub · " + clock.format(new Date());
    } catch (e) {
      if (seq !== id) return;
      list.textContent =
        words[7] + (/^\d+$/.test(e.message) ? " · " + e.message : "");
    } finally {
      clearTimeout(timer);
    }
  }
  refresh.onclick = () => load(active);
  let visible = false;
  const check = () => {
    if (
      visible &&
      !document.hidden &&
      Date.now() > limitedUntil &&
      Date.now() - checked >= 180000
    )
      load(active);
  };
  const observer = new IntersectionObserver(
    ([entry]) => {
      visible = entry.isIntersecting;
      check();
    },
    { rootMargin: "180px" },
  );
  observer.observe(el);
  document.addEventListener("visibilitychange", check);
  const timer = setInterval(check, 30000);
  return () => {
    clearInterval(timer);
    observer.disconnect();
    pending?.abort();
    document.removeEventListener("visibilitychange", check);
  };
}

// Classify the source, never infer that a commit is a production release.
const categories = {
  en: "Documentation|Fix|Verification|Delivery|Feature|Maintenance",
  "zh-CN": "文档|修复|验证|交付|功能|维护",
  "zh-TW": "文件|修正|驗證|交付|功能|維護",
  es: "Documentación|Corrección|Pruebas|Entrega|Función|Mantenimiento",
  ar: "التوثيق|إصلاح|اختبار|تسليم|ميزة|صيانة",
  hi: "दस्तावेज़|सुधार|परीक्षण|वितरण|सुविधा|रखरखाव",
  "pt-BR": "Documentação|Correção|Testes|Entrega|Recurso|Manutenção",
  bn: "নথি|সংশোধন|পরীক্ষা|বিতরণ|বৈশিষ্ট্য|রক্ষণাবেক্ষণ",
  ru: "Документация|Исправление|Проверка|Поставка|Функция|Поддержка",
  ja: "ドキュメント|修正|検証|配布|機能|保守",
  fr: "Documentation|Correctif|Tests|Livraison|Fonctionnalité|Maintenance",
  de: "Dokumentation|Korrektur|Prüfung|Bereitstellung|Funktion|Wartung",
  ko: "문서|수정|검증|배포|기능|유지 관리",
  id: "Dokumentasi|Perbaikan|Pengujian|Pengiriman|Fitur|Pemeliharaan",
  tr: "Belgeler|Düzeltme|Test|Teslimat|Özellik|Bakım",
  vi: "Tài liệu|Sửa lỗi|Kiểm tra|Phân phối|Tính năng|Bảo trì",
  it: "Documentazione|Correzione|Verifica|Distribuzione|Funzione|Manutenzione",
  fa: "مستندات|اصلاح|آزمون|تحویل|ویژگی|نگهداری",
  ur: "دستاویزات|اصلاح|جانچ|ترسیل|خصوصیت|دیکھ بھال",
  th: "เอกสาร|แก้ไข|ตรวจสอบ|ส่งมอบ|ฟีเจอร์|บำรุงรักษา",
  pl: "Dokumentacja|Poprawka|Testy|Dostawa|Funkcja|Utrzymanie",
  fil: "Dokumentasyon|Pagwawasto|Pagsubok|Paghahatid|Tampok|Pagpapanatili",
  he: "תיעוד|תיקון|בדיקה|מסירה|תכונה|תחזוקה",
  ms: "Dokumentasi|Pembaikan|Ujian|Penghantaran|Ciri|Penyelenggaraan",
  nl: "Documentatie|Correctie|Controle|Levering|Functie|Onderhoud",
  sw: "Nyaraka|Marekebisho|Uthibitishaji|Uwasilishaji|Kipengele|Matengenezo",
  uk: "Документація|Виправлення|Перевірка|Доставка|Функція|Підтримка",
};
function topic(subject, lang) {
  const group = [
    /^(docs?\b)|\b(readme|documentation|wiki)\b|文档/i,
    /^(fix|repair|correct|restore|prevent)\b|修复/i,
    /^(test|verify|validate|check)\b|验证/i,
    /^(deploy|release|publish|ship)\b|发布/i,
    /^(feat|add|enable|support)\b|新增/i,
    /^(refactor|chore|deps|bump|update)\b|维护/i,
  ].findIndex((re) => re.test(subject));
  return (categories[lang] || categories.en).split("|")[group] || "";
}
function excerpt(body, title) {
  // Prefer a complete impact sentence. Omit machine trailers, code and contact details.
  const lines = String(body || "")
    .replace(/<!--[\s\S]*?(?:-->|$)|\x60{3}[\s\S]*?(?:\x60{3}|$)/g, " ")
    .split(/\r?\n/)
    .map((line) => line.trim())
    .filter(
      (line) =>
        !/^([\w-]+-(?:by|session|id|off|link)|signed-off-by|co-authored-by|reviewed-by|author|commit|generated by|https?:|#{1,6} |\|)/i.test(
          line,
        ),
    )
    .map((line) =>
      line
        .replace(/!?\[([^\]]*)\]\([^)]+\)/g, "$1")
        .replace(/https?:\/\/\S+|\S+@\S+|\b[a-f0-9]{16,}\b/gi, " ")
        .replace(/^[*+>-]\s+|[*_\x60]/g, "")
        .replace(/\s+/g, " ")
        .trim(),
    )
    .filter((line) => line.length > 12 && line !== title);
  const best =
    lines.find((line) =>
      /\b(users?|customers?|now|instead|previously|allows?|prevents?|avoids?|without)\b|用户|现在|避免|解决|支持/i.test(
        line,
      ),
    ) ||
    lines[0] ||
    "";
  const sentence =
    best.match(/^.{12,}?[。！？]|^.{12,}?[.!?](?=\s|$)/)?.[0] || best;
  return sentence.length > 130 ? sentence.slice(0, 127) + "…" : sentence;
}
