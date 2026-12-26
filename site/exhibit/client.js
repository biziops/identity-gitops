const root = "https://github.srn.observer/v1/";
const memory = new Map(),
  pending = new Map();
const paths = {
  commits: "commits?per_page=100",
  activity: "activity?per_page=20",
  issues: "issues?state=open&sort=updated&per_page=60",
  discussions: "discussions?sort=updated&direction=desc&per_page=25",
  projects: "projectsV2?per_page=50",
  tags: "tags?per_page=20",
  releases: "releases?per_page=12",
  insights: "stats/commit_activity",
};
let limit = 0;
async function request(repo, kind, old) {
  const direct =
    "https://api.github.com/" +
    (kind === "projects" ? "orgs/" + repo.split("/")[0] : "repos/" + repo) +
    "/";
  const path =
    kind === "runs"
      ? "actions/workflows/" +
        (repo === "8iops/agent-gitops"
          ? "agent-town-task"
          : "agent-federation-task") +
        ".yml/runs?per_page=100"
      : paths[kind];
  for (const upstream of [false, true]) {
    if (upstream && (!path || Date.now() < limit)) break;
    try {
      const url = upstream ? direct + path : root + repo + "/" + kind;
      const headers =
        !upstream && old?.etag ? { "If-None-Match": old.etag } : {};
      const r = await fetch(url, {
        headers,
        credentials: "omit",
        cache: "no-store",
        signal: AbortSignal.timeout(upstream ? 10000 : 6500),
      });
      const at = Date.parse(r.headers.get("X-Feed-Checked")) || Date.now();
      if (r.status === 304 && old) return { ...old, at };
      if (upstream && r.headers.get("x-ratelimit-remaining") === "0")
        limit = Number(r.headers.get("x-ratelimit-reset")) * 1000;
      if (!upstream && r.status === 404) break;
      if (r.status !== 200) continue;
      const json = await r.json(),
        rows = json.workflow_runs || json;
      if (!Array.isArray(rows)) continue;
      return { rows, at, etag: upstream ? null : r.headers.get("etag") };
    } catch {}
  }
  throw Error("unavailable");
}
export function read(repo, kind, force = false) {
  const key = repo + "/" + kind,
    old = memory.get(key);
  if (pending.has(key)) return pending.get(key);
  if (!force && old && Date.now() - old.at < 60000) return Promise.resolve(old);
  const job = request(repo, kind, old)
    .then((data) => {
      memory.set(key, data);
      return data;
    })
    .finally(() => pending.delete(key));
  pending.set(key, job);
  return job;
}
export async function versions(repo) {
  return Object.fromEntries((await read(repo, "changes", true)).rows);
}
export function expire(repo, kind) {
  memory.delete(repo + "/" + kind);
}
