import { CapacitorHttp } from "./capacitor.js";
import { createCatalog } from "./catalog.js";
import { createPlayer, episodeKey } from "./playback.js";
import { version } from "./version.js";

const storage = window.localStorage;
const catalog = createCatalog((url) => CapacitorHttp.get({
  url, responseType: "text", connectTimeout: 6000, readTimeout: 6000, disableRedirects: true,
}), storage);
const details = new Map();
const progressKey = "atp.mobile.progress";
const rows = () => JSON.parse(storage.getItem(progressKey) || "[]");
const position = (item) => {
  const saved = rows().find((row) => row.episode_key === episodeKey(item));
  return saved && !saved.finished ? saved.seconds : 0;
};

const player = createPlayer({
  catalog, storage, position, onClose: () => window.desktopRefresh?.(),
  save({ title, line, index }, seconds, duration, finished) {
    const episode = line.episodes[index];
    const key = episodeKey(episode);
    const saved = rows().filter((row) => row.episode_key !== key);
    const length = Number.isFinite(duration) ? duration : 0;
    saved.unshift({
      title_id: title.id, name: title.name, poster: title.poster, label: episode.episode,
      line_id: line.id, episode_key: key, seconds, duration: length, finished: finished || (length > 0 && seconds >= length * 0.95),
      updated_at: Date.now() / 1000,
    });
    storage.setItem(progressKey, JSON.stringify(saved.slice(0, 150)));
  },
});

function searchKind(value) {
  if (/短剧/.test(value)) return "shorts";
  if (/动漫|动画/.test(value)) return "anime";
  if (/电视|剧集/.test(value)) return "series";
  if (/电影/.test(value)) return "movie";
  if (/综艺|纪录/.test(value)) return "variety";
  return "other";
}

function tryResume(title, chosen) {
  const recent = rows().find((row) => row.title_id === title.id);
  if (!recent) return { selected: chosen, resume_index: null };
  const preferred = title.lines.find((line) => line.id === recent.line_id);
  for (const line of [preferred, ...title.lines.filter((item) => item !== preferred)].filter(Boolean)) {
    const index = line.episodes.findIndex((item) => episodeKey(item) === recent.episode_key);
    if (index >= 0 && index + Number(recent.finished) < line.episodes.length) {
      return { selected: line, resume_index: index + Number(recent.finished) };
    }
  }
  return { selected: chosen, resume_index: null };
}

async function api(path, { signal } = {}) {
  if (signal?.aborted) throw signal.reason;
  const result = await data(path);
  if (signal?.aborted) throw signal.reason;
  return result;
}

async function data(path) {
  const url = new URL(path, "https://atp.local");
  const params = url.searchParams;
  const [, , type, section, resource] = url.pathname.split("/");
  if (type === "online") {
    if (section === "recommendations") {
      const shelves = await catalog.recommendations(resource, params.has("cached"));
      return params.has("with_status") ? { shelves, error: "" } : shelves;
    }
    if (section === "catalog") return catalog.catalog(resource, params);
    if (section === "search") {
      const matches = await catalog.search(params.get("q") || "");
      return matches.slice(0, Number(params.get("limit")) || 20);
    }
    if (section === "titles" && /^\d+$/.test(resource)) {
      const title = await catalog.details(resource, params.get("name") || "");
      details.set(resource, title);
      if (details.size > 30) details.delete(details.keys().next().value);
      const preferred = title.lines.find((line) => line.id === params.get("line")) || title.lines[0];
      const { selected, resume_index } = params.has("resume") ? tryResume(title, preferred) : { selected: preferred, resume_index: null };
      const episodes = selected?.episodes || [];
      return { ...title, playback_ref: resource, line_id: selected?.id || "", resume_index,
        lines: title.lines.map(({ id, name, episodes }) => ({ id, name, episode_count: episodes.length })),
        episodes, positions: episodes.map(position) };
    }
  }
  if (type === "search" && section === "suggest") return { items: [], popular: [] };
  if (type === "search") {
    const response = { items: [], total: 0, facets: { kind: {}, genre: [], year: [] } };
    if (!params.has("include_online")) return response;
    const matches = await catalog.search(params.get("q") || "");
    const kind = params.get("kind");
    const filtered = matches.map((item) => {
      const search_kind = searchKind(item.category);
      response.facets.kind[search_kind] = (response.facets.kind[search_kind] || 0) + 1;
      return { ...item, search_kind };
    }).filter((item) => !kind || item.search_kind === kind);
    const size = Number(params.get("size")) || 12;
    const offset = ((Number(params.get("page")) || 1) - 1) * size;
    return { ...response, total: filtered.length, online_total: filtered.length, online_items: filtered.slice(offset, offset + size) };
  }
  if (type === "home") {
    const latest = new Map();
    for (const item of rows()) {
      if (!latest.has(item.title_id)) latest.set(item.title_id, item);
    }
    return { continue: [], recent: [], genres: [], online_continue: [...latest.values()] };
  }
  throw new Error("该页面在移动版暂不可用。");
}

function sources(view) {
  const panel = document.createElement("section");
  panel.className = "atp-sources";
  const title = document.createElement("h1");
  title.textContent = "播放片源";
  const form = document.createElement("form");
  const input = document.createElement("input");
  input.type = "url";
  input.required = true;
  input.placeholder = "输入 HTTPS 视频地址";
  input.setAttribute("aria-label", "视频地址");
  const play = document.createElement("button");
  play.textContent = "播放";
  const status = document.createElement("p");
  status.role = "status";
  form.append(input, play);
  form.addEventListener("submit", (event) => {
    event.preventDefault();
    try {
      const url = new URL(input.value.trim());
      if (url.protocol === "https:" && !url.username && !url.password) {
        status.textContent = "";
        player.direct(url.href);
        return;
      }
    } catch { /* 在表单旁提示格式 */ }
    status.textContent = "请输入不带账号信息的 HTTPS 视频地址。";
  });
  const file = document.createElement("input");
  file.type = "file";
  file.accept = "video/*";
  file.setAttribute("aria-label", "选取本机视频");
  file.addEventListener("change", () => { if (file.files[0]) player.direct("", file.files[0]); });
  const fileLabel = document.createElement("label");
  fileLabel.append("本机视频 ", file);
  const choice = document.createElement("input");
  choice.type = "checkbox";
  choice.checked = storage.getItem("atp.auto-speed") !== "off";
  choice.addEventListener("change", () => storage.setItem("atp.auto-speed", choice.checked ? "on" : "off"));
  const preference = document.createElement("label");
  preference.append(choice, " 选集时自动测速和换线");
  const about = document.createElement("small");
  about.textContent = `ATP ${version}`;
  panel.append(title, form, status, fileLabel, preference, about);
  view.replaceChildren(panel);
}

window.atpMobile = {
  api, sources,
  send(action, params) {
    if (action !== "play-online") return;
    const title = details.get(params.ref);
    const line = title?.lines.find((item) => item.id === params.line);
    if (!line?.episodes[params.index]) {
      alert("剧集列表已过期，请重新打开详情后选集。");
      return;
    }
    void player.open({ title, line, index: params.index }, params.manual);
  },
};

const app = document.createElement("script");
app.src = "/app.js";
document.head.append(app);
