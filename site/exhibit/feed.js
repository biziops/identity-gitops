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
        .replace(/\s*\(#\d+\)$/, "")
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
      const description = (
        item.short_description ||
        item.body ||
        raw.split("\n").slice(1).join(" ")
      )
        .replace(/<!--[\s\S]*?-->|\x60{3}[\s\S]*?\x60{3}|https?:\/\/\S+/g, " ")
        .replace(/[#*_\x60>]/g, "")
        .replace(/\s+/g, " ")
        .trim();
      const meta = [
        item.category?.name,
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
