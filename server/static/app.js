"use strict";

/* ============ 基础工具 ============ */

const $ = (sel, root = document) => root.querySelector(sel);
const view = $("#view");
const IS_MAC = navigator.platform.startsWith("Mac");

const glassSelect = (selectEl) => h("span", { class: "lg-select" }, selectEl);

function h(tag, props = {}, ...children) {
  const el = document.createElement(tag);
  for (const [key, value] of Object.entries(props || {})) {
    if (value == null || value === false) continue;
    if (key === "class") el.className = value;
    else if (key === "style") el.style.cssText = value;
    else if (key.startsWith("on")) el.addEventListener(key.slice(2), value);
    else if (key in el && typeof value !== "string") el[key] = value;
    else el.setAttribute(key, value === true ? "" : value);
  }
  for (const child of children.flat(Infinity)) {
    if (child == null || child === false) continue;
    el.append(child instanceof Node ? child : document.createTextNode(String(child)));
  }
  return el;
}

function svgIcon(pathData, viewBox = "0 0 24 24") {
  const ns = "http://www.w3.org/2000/svg";
  const svg = document.createElementNS(ns, "svg");
  svg.setAttribute("viewBox", viewBox);
  svg.setAttribute("aria-hidden", "true");
  const path = document.createElementNS(ns, "path");
  path.setAttribute("d", pathData);
  svg.append(path);
  return svg;
}

function strokeIcon(pathData, cls = "ui-icon", viewBox = "0 0 16 16") {
  const svg = svgIcon(pathData, viewBox);
  svg.setAttribute("class", cls);
  return svg;
}

function makeIcon(shapes, cls = "ui-icon", viewBox = "0 0 24 24") {
  const ns = "http://www.w3.org/2000/svg";
  const svg = document.createElementNS(ns, "svg");
  svg.setAttribute("viewBox", viewBox);
  svg.setAttribute("class", cls);
  svg.setAttribute("aria-hidden", "true");
  for (const [tag, attrs] of shapes) {
    const node = document.createElementNS(ns, tag);
    for (const [k, v] of Object.entries(attrs)) node.setAttribute(k, String(v));
    svg.append(node);
  }
  return svg;
}

const ICON_PLAY = "M8 5.5v13l11-6.5-11-6.5Z";
const ICON_STAR = "M12 2.4l2.92 6.08 6.7.92-4.88 4.68 1.2 6.66L12 17.55l-5.94 3.19 1.2-6.66-4.88-4.68 6.7-.92L12 2.4Z";
const ICON_CLOCK = "M12 2a10 10 0 1 0 0 20 10 10 0 0 0 0-20Zm0 2a8 8 0 1 1 0 16 8 8 0 0 1 0-16Zm-.9 3.5v5.1l4.1 2.4.9-1.5-3.2-1.9V7.5h-1.8Z";
const ICON_TREND = "M13.5 3.2c.4 2.5-.6 4.4-2.2 5.9-1.4 1.3-2.3 2.7-2.3 4.6a4.5 4.5 0 0 0 9 0c0-3.4-1.8-6.7-4.5-10.5Zm-1 14.3a2.2 2.2 0 0 1-2.2-2.2c0-1.1.7-2 1.8-2.9.9.9 1.6 2 1.6 3.1 0 1.1-.5 2-1.2 2Z";
const ICON_CLOSE = "M4.2 3.2 8 7l3.8-3.8 1 1L9 8l3.8 3.8-1 1L8 9l-3.8 3.8-1-1L7 8 3.2 4.2l1-1Z";
const ICON_HISTORY = "M12 3a9 9 0 1 1-7.79 4.5H2.5V5.5h5v5H5.66A7 7 0 1 0 12 5a6.97 6.97 0 0 0-4.46 1.62L6.1 5.18A8.96 8.96 0 0 1 12 3Zm-1 5h2v4.4l3.1 1.85-1 1.72L11 13.5V8Z";
const ICON_BOOKMARK_GLYPH = "M6.5 4h11A1.5 1.5 0 0 1 19 5.5v15l-7-4.3-7 4.3v-15A1.5 1.5 0 0 1 6.5 4Zm0 1.8v11.55l5.5-3.38 5.5 3.38V5.8h-11Z";
const ICON_CHEVRON_LEFT = "M10 3.5 5.5 8 10 12.5";
const ICON_CHEVRON_RIGHT = "M6 3.5 10.5 8 6 12.5";
const ICON_ARROW_LEFT = "M12.5 8H3.5M7.5 4 3.5 8l4 4";
const ICON_ARROW_RIGHT = "M3.5 8h9M8.5 4l4 4-4 4";
const ICON_WATCH_EYE = [
  ["path", { d: "M2.5 12c2.15-4.05 5.45-6.25 9.5-6.25s7.35 2.2 9.5 6.25c-2.15 4.05-5.45 6.25-9.5 6.25S4.65 16.05 2.5 12Z" }],
  ["circle", { cx: 12, cy: 12, r: 3.1 }],
  ["circle", { cx: 12, cy: 12, r: 1.05, fill: "currentColor", stroke: "none" }],
];
const ICON_WATCHED_EYE = [
  ["path", { d: "M11.4 17c-3.8 0-6.9-2.1-9-6 2.1-3.9 5.3-6 9.1-6s7 2.1 9.1 6" }],
  ["circle", { cx: 11.5, cy: 11, r: 2.9 }],
  ["circle", { cx: 11.5, cy: 11, r: 1, fill: "currentColor", stroke: "none" }],
  ["path", { d: "M14.5 16.9 16.8 19.2 21.7 14.2" }],
];
const ICON_SOURCE_LINK = [
  ["path", { d: "M11.25 6.25H6.5a2.75 2.75 0 0 0-2.75 2.75v8.5A2.75 2.75 0 0 0 6.5 20.25H15a2.75 2.75 0 0 0 2.75-2.75v-4.75" }],
  ["path", { d: "M14.5 3.75h5.75V9.5" }],
  ["path", { d: "M10.5 13.5 20.25 3.75" }],
];
const ICON_BOOKMARK = [
  ["path", { d: "M6.5 4.25h11a1.5 1.5 0 0 1 1.5 1.5v14.2l-7-4.35-7 4.35V5.75a1.5 1.5 0 0 1 1.5-1.5Z" }],
];
const ICON_BOOKMARK_FILLED = [
  ["path", { d: "M6.5 4.25h11a1.5 1.5 0 0 1 1.5 1.5v14.2l-7-4.35-7 4.35V5.75a1.5 1.5 0 0 1 1.5-1.5Z", fill: "currentColor" }],
];
const ICON_FILM = "M3 5.5A1.5 1.5 0 0 1 4.5 4h15A1.5 1.5 0 0 1 21 5.5v13a1.5 1.5 0 0 1-1.5 1.5h-15A1.5 1.5 0 0 1 3 18.5v-13ZM7 4v16M17 4v16M3 9h4M3 15h4M17 9h4M17 15h4";

function starIcon() {
  const svg = svgIcon(ICON_STAR);
  svg.setAttribute("class", "star-icon");
  return svg;
}

function formatWatchTime(ts) {
  if (!ts) return "";
  const d = new Date(ts * 1000);
  if (Number.isNaN(d.getTime())) return "";
  const pad = (n) => String(n).padStart(2, "0");
  return `${d.getMonth() + 1}月${d.getDate()}日 ${pad(d.getHours())}:${pad(d.getMinutes())}`;
}

/** 替换页面内容时跳过未生成的可选节点。 */
function replaceRenderedChildren(parent, ...children) {
  parent.replaceChildren(...children.filter((child) => child != null && child !== false));
}

/** 按服务端返回的高亮区间渲染 <mark>，全程用文本节点，杜绝 XSS。 */
function highlighted(text, ranges = []) {
  const frag = document.createDocumentFragment();
  let cursor = 0;
  for (const [start, end] of ranges) {
    if (start < cursor) continue;
    frag.append(text.slice(cursor, start), h("mark", {}, text.slice(start, end)));
    cursor = end;
  }
  frag.append(text.slice(cursor));
  return frag;
}

const clock = (s) => {
  s = Math.max(0, Math.floor(s || 0));
  const hh = Math.floor(s / 3600), mm = Math.floor((s % 3600) / 60), ss = s % 60;
  return (hh ? `${hh}:${String(mm).padStart(2, "0")}` : mm) + ":" + String(ss).padStart(2, "0");
};
const kindName = (k) => (k === "series" ? "剧集" : "电影");
const SEARCH_KINDS = { series: "剧集", movie: "电影", anime: "动漫", variety: "综艺·纪录", shorts: "短剧", other: "其他" };
const SEARCH_PAGE_SIZE = 12;
const MATCH_NAMES = { pinyin: "拼音", initials: "首字母", homophone: "同音", original_name: "原名", genres: "类型", overview: "简介", fuzzy: "模糊匹配" };

let toastTimer = 0;
function showToast(message, isError = false) {
  const el = $("#toast");
  if (!el) return;
  clearTimeout(toastTimer);
  el.textContent = message;
  el.className = isError ? "toast error" : "toast";
  el.hidden = false;
  toastTimer = setTimeout(() => { el.hidden = true; }, 3200);
}

class ApiError extends Error {}

async function api(path, { method = "GET", body, signal, keepalive } = {}) {
  if (window.atpMobile) return window.atpMobile.api(path, { method, signal });
  const res = await fetch(path, {
    method, signal, keepalive, credentials: "same-origin",
    headers: body ? { "Content-Type": "application/json" } : {},
    body: body ? JSON.stringify(body) : undefined,
  });
  if (res.status === 401) throw new ApiError("会话已失效，请重启程序");
  if (res.status === 204) return null;
  const data = await res.json().catch(() => ({}));
  if (!res.ok) throw new ApiError(typeof data.detail === "string" ? data.detail : "请求失败，请重试");
  return data;
}

const titleCache = new Map();
async function titleDetail(id, fresh = false) {
  if (fresh || !titleCache.has(id)) {
    titleCache.set(id, api(`/api/titles/${id}`));
    if (titleCache.size > 30) titleCache.delete(titleCache.keys().next().value);
  }
  try { return await titleCache.get(id); } catch (e) { titleCache.delete(id); throw e; }
}

/* ============ 卡片与悬停预览 ============ */

function ratingBadge(rating, label = "评分") {
  if (!Number.isFinite(rating) || rating <= 0) return null;
  const score = rating.toFixed(1);
  return h("span", { class: "corner rating", role: "img", "aria-label": `${label} ${score} 分`, title: `${label} ${score} 分` },
    starIcon(), score);
}

function posterCard(item, { progress } = {}) {
  const sub = [item.year, SEARCH_KINDS[item.search_kind] || kindName(item.kind), item.kind === "series" ? `${item.episode_count} 集` : null]
    .filter(Boolean).join(" · ");
  const card = h("a", { class: "card", href: `#/title/${item.id}` },
    h("div", { class: "poster" },
      h("img", { src: item.poster, alt: "", loading: "lazy" }),
      ratingBadge(item.rating),
      progress != null ? h("div", { class: "progress" }, h("i", { style: `width:${progress}%` })) : null),
    h("div", { class: "label" }, item.name),
    h("div", { class: "sub" }, sub));
  attachHover(card, item);
  return card;
}

const hover = { timer: 0, card: $("#hover-card"), hls: null, owner: null };

function attachHover(el, item) {
  el.addEventListener("mouseenter", () => {
    clearTimeout(hover.timer);
    hover.timer = setTimeout(() => showHover(el, item), 550);
  });
  el.addEventListener("mouseleave", (e) => {
    clearTimeout(hover.timer);
    if (!hover.card.contains(e.relatedTarget)) hideHover();
  });
}
hover.card.addEventListener("mouseleave", (e) => { if (!hover.owner?.contains(e.relatedTarget)) hideHover(); });
addEventListener("scroll", () => { if (!hover.card.hidden) hideHover(); }, { passive: true });
document.addEventListener("keydown", (e) => { if (e.key === "Escape" && !hover.card.hidden) hideHover(); });

function hideHover() {
  clearTimeout(hover.timer);
  hover.hls?.destroy(); hover.hls = null; hover.owner = null;
  hover.card.hidden = true; hover.card.replaceChildren();
}

async function showHover(el, item) {
  if (!el.isConnected) return;
  hideHover();
  hover.owner = el;
  const video = h("video", { muted: true, playsInline: true, loop: true });
  const card = hover.card;
  const play = h("button", { class: "primary", onclick: () => detail && openPlayer(detail.resume.episode_id) }, "播放");
  let detail = null;
  card.replaceChildren(
    h("div", { class: "media" }, h("img", { src: item.poster, alt: "" }), video),
    h("div", { class: "body" },
      h("p", { class: "preview-title" }, item.name),
      h("div", { class: "muted" }, [item.year, kindName(item.kind), item.genres?.slice(0, 3).join(" / ")].filter(Boolean).join(" · ")),
      h("p", { class: "preview-copy" }, item.overview || "暂无简介"),
      h("div", { class: "actions" }, play,
        h("a", { class: "ghost", href: `#/title/${item.id}` }, "详情"))));
  const rect = el.getBoundingClientRect();
  const left = Math.min(Math.max(10, rect.left + rect.width / 2 - 160), innerWidth - 330);
  const top = Math.min(Math.max(68, rect.top - 26), innerHeight - 360);
  Object.assign(card.style, { left: `${left}px`, top: `${top}px` });
  card.hidden = false;
  try {
    detail = await titleDetail(item.id);
    if (hover.owner !== el || !detail.resume) return;
    if (detail.resume.label) play.textContent = `${detail.episodes.some((e) => e.seconds) ? "继续" : "播放"} ${detail.resume.label}`;
    const info = await api(`/api/episodes/${detail.resume.episode_id}`);
    if (hover.owner !== el) return;
    attachSource(video, info, { onHls: (instance) => { hover.hls = instance; } });
    video.addEventListener("loadedmetadata", () => {
      if (isFinite(video.duration)) video.currentTime = video.duration * 0.15; // 跳过片头做预览
    }, { once: true });
    video.addEventListener("playing", () => video.classList.add("on"), { once: true });
    video.play().catch(() => {});
  } catch { /* 预览失败不影响主流程 */ }
}

const RELAY_HOSTS_KEY = "hls.relay-hosts";
const relayHosts = new Set(JSON.parse(sessionStorage.getItem(RELAY_HOSTS_KEY) || "[]"));

/**
 * 根据剧集类型挂载播放源：HLS 用 hls.js（Safari 原生），本地文件走后端流式接口。
 * 先直连片源；若因跨域被拦（状态码 0），自动切换到后端同源中继，并记住该域名。
 */
function attachSource(video, info, { onHls, onFatal } = {}) {
  if (info.type === "hls" && window.Hls?.isSupported()) {
    const host = new URL(info.address).host;
    let relayed = Boolean(info.relay && relayHosts.has(host));
    const hls = new Hls({ capLevelToPlayerSize: true, startLevel: -1 });
    hls.on(Hls.Events.ERROR, (_, data) => {
      if (!data.fatal) return;
      const blocked = data.type === Hls.ErrorTypes.NETWORK_ERROR && !(data.response?.code >= 400);
      if (blocked && info.relay && !relayed) {
        relayed = true;
        relayHosts.add(host);
        sessionStorage.setItem(RELAY_HOSTS_KEY, JSON.stringify([...relayHosts]));
        const at = video.currentTime;
        hls.loadSource(info.relay);
        if (at > 0) hls.once(Hls.Events.MANIFEST_PARSED, () => { video.currentTime = at; });
        return;
      }
      onFatal?.(data, hls);
    });
    hls.loadSource(relayed ? info.relay : info.address);
    hls.attachMedia(video);
    onHls?.(hls);
    return hls;
  }
  video.src = info.type === "hls" ? info.address : info.stream;
  return null;
}

/* ============ 搜索框：持久化记录 + 热门发现 + 边输边搜 ============ */

const recent = {
  items: [],
  sync(list) {
    if (Array.isArray(list)) this.items = list.filter((x) => typeof x === "string" && x.trim());
    return this.items;
  },
  list() { return this.items; },
  add(q) {
    q = (q || "").trim();
    if (!q) return;
    this.items = [q, ...this.items.filter((x) => x !== q)].slice(0, 10);
    api("/api/search/history", { method: "POST", body: { query: q }, keepalive: true }).catch(() => {});
  },
  async remove(q) {
    this.items = this.items.filter((x) => x !== q);
    await api(`/api/search/history?${new URLSearchParams({ q })}`, { method: "DELETE" }).catch(() => {});
  },
  async clear() {
    this.items = [];
    await api("/api/search/history", { method: "DELETE" }).catch(() => {});
  },
  async load() {
    const res = await api("/api/search/history").catch(() => null);
    if (res?.items) this.sync(res.items);
    return this.items;
  },
};

const browseCategories = { movies: "电影", series: "电视剧", anime: "动漫", variety: "综艺·纪录", shorts: "短剧" };
const browseOrders = (category) => (category === "shorts"
  ? [["3", "热度"], ["2", "最新"], ["1", "综合"]]
  : [["3", "热度"], ["4", "评分"], ["2", "最新"], ["1", "综合"]]);

const onlinePreviewCache = new Map();
const onlineTitleCache = new Map();
const onlineTitleInflight = new Map();
const onlineEnrichCache = new Map();
const onlineEnrichInflight = new Map();
const ONLINE_TITLE_TTL_MS = 60_000;
const ONLINE_ENRICH_TTL_MS = 10 * 60_000;

function rememberOnlinePreview(item) {
  if (!item || item.id == null) return;
  const key = String(item.id);
  const prev = onlinePreviewCache.get(key) || {};
  const merged = {
    id: key,
    name: item.name || prev.name || "",
    poster: item.poster || prev.poster || "",
    overview: item.overview || prev.overview || "",
    tags: item.tags?.length ? item.tags : (prev.tags || []),
    status: item.status || prev.status || "",
    category: item.category || prev.category || "",
    rating: Number.isFinite(item.rating) && item.rating > 0 ? item.rating : (prev.rating ?? null),
  };
  onlinePreviewCache.set(key, merged);
  if (onlinePreviewCache.size > 120) onlinePreviewCache.delete(onlinePreviewCache.keys().next().value);
}

function guessEpisodeCountHint(preview, fallbackName = "") {
  const status = String(preview?.status || "");
  const match = status.match(/(?:全|共|更新至第?|更新第?)\s*0*(\d{1,4})\s*[集话話期]/);
  if (match) return Math.max(2, Number(match[1]) || 2);
  const category = String(preview?.category || "");
  if (/剧|动漫|综艺|短剧|series|anime|variety|shorts/i.test(category)) return 2;
  if (/第\s*\d+\s*季|第[一二三四五六七八九十]+季|season\s*\d+|\bS\d+\b/i.test(fallbackName || preview?.name || "")) return 2;
  if (/电影|movie/i.test(category) || /正片|HD|TC|抢先/i.test(status)) return 1;
  return 2;
}

function preloadImage(url, timeoutMs = 420) {
  if (!url) return Promise.resolve(false);
  return new Promise((resolve) => {
    const img = new Image();
    let settled = false;
    const finish = (ok) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      resolve(ok);
    };
    const timer = setTimeout(() => finish(false), timeoutMs);
    img.decoding = "async";
    img.onload = () => {
      if (typeof img.decode === "function") img.decode().then(() => finish(true), () => finish(true));
      else finish(true);
    };
    img.onerror = () => finish(false);
    img.src = url;
    if (img.complete && img.naturalWidth > 0) finish(true);
  });
}

function peekOnlineTitleCache(id, line = "", resume = false) {
  const key = `${id}::${line || ""}${resume ? "::resume" : ""}`;
  const entry = onlineTitleCache.get(key);
  if (entry && Date.now() - entry.ts < ONLINE_TITLE_TTL_MS) return entry.data;
  onlineTitleCache.delete(key);
  return null;
}

function fetchOnlineTitleData(id, name, line = "", { fresh = false, resume = false } = {}) {
  const key = `${id}::${line || ""}${resume ? "::resume" : ""}`;
  if (!fresh) {
    const cached = peekOnlineTitleCache(id, line, resume);
    if (cached) return Promise.resolve(cached);
    const inflight = onlineTitleInflight.get(key);
    if (inflight) return inflight;
  }
  const query = new URLSearchParams({ name: name || "", playback: "true" });
  if (line) query.set("line", line);
  if (resume) query.set("resume", "true");
  const promise = api(`/api/online/titles/${id}?${query}`).then((data) => {
    onlineTitleCache.set(key, { ts: Date.now(), data });
    if (data.line_id && !resume) onlineTitleCache.set(`${id}::${data.line_id}`, { ts: Date.now(), data });
    while (onlineTitleCache.size > 24) onlineTitleCache.delete(onlineTitleCache.keys().next().value);
    return data;
  }).finally(() => {
    if (onlineTitleInflight.get(key) === promise) onlineTitleInflight.delete(key);
  });
  onlineTitleInflight.set(key, promise);
  return promise;
}

function peekOnlineEnrichCache(id, name, episodeHint = 2) {
  const key = `${id}::${(name || "").trim()}::${episodeHint > 1 ? 1 : 0}`;
  const entry = onlineEnrichCache.get(key);
  if (entry && Date.now() - entry.ts < ONLINE_ENRICH_TTL_MS) return entry.data;
  onlineEnrichCache.delete(key);
  return null;
}

function fetchOnlineEnrichData(id, name, tags = [], episodeHint = 2) {
  const trimmed = (name || "").trim();
  if (!trimmed) return Promise.resolve({ available: false });
  const key = `${id}::${trimmed}::${episodeHint > 1 ? 1 : 0}`;
  const cached = peekOnlineEnrichCache(id, trimmed, episodeHint);
  if (cached) return Promise.resolve(cached);
  const inflight = onlineEnrichInflight.get(key);
  if (inflight) return inflight;
  const qs = new URLSearchParams({
    name: trimmed,
    tags: (tags || []).join(","),
    episodes: String(Math.max(1, episodeHint)),
  });
  const promise = api(`/api/online/titles/${id}/enrich?${qs}`).then((data) => {
    const payload = data || { available: false };
    onlineEnrichCache.set(key, { ts: Date.now(), data: payload });
    while (onlineEnrichCache.size > 40) onlineEnrichCache.delete(onlineEnrichCache.keys().next().value);
    if (payload.available) {
      if (payload.backdrop) preloadImage(payload.backdrop, 2500);
      if (payload.logo) preloadImage(payload.logo, 2500);
    }
    return payload;
  }).catch(() => ({ available: false })).finally(() => {
    if (onlineEnrichInflight.get(key) === promise) onlineEnrichInflight.delete(key);
  });
  onlineEnrichInflight.set(key, promise);
  return promise;
}

let activeHoverPrefetchId = "";
function prefetchOnlineTitle(item, line = "") {
  if (!item || item.id == null || !item.name) return;
  rememberOnlinePreview(item);
  const id = String(item.id);
  const preview = onlinePreviewCache.get(id) || item;
  const hint = guessEpisodeCountHint(preview, item.name);
  fetchOnlineTitleData(id, item.name, line).catch(() => {});
  fetchOnlineEnrichData(id, item.name, preview.tags || [], hint).catch(() => {});
}

function bindOnlinePrefetch(el, item, line = "") {
  if (!el || !item || item.id == null) return el;
  let timer = 0;
  const run = () => {
    clearTimeout(timer);
    activeHoverPrefetchId = String(item.id);
    prefetchOnlineTitle(item, line);
  };
  el.addEventListener("pointerenter", () => {
    clearTimeout(timer);
    timer = setTimeout(() => {
      if (activeHoverPrefetchId === String(item.id)) return;
      run();
    }, 130);
  }, { passive: true });
  el.addEventListener("pointerleave", () => clearTimeout(timer), { passive: true });
  el.addEventListener("pointerdown", run, { passive: true });
  return el;
}

function onlinePath(item, { q, from, back, line, resume } = {}) {
  rememberOnlinePreview(item);
  const params = new URLSearchParams({ name: item.name });
  if (q) params.set("q", q);
  if (from) params.set("from", from);
  if (back) params.set("back", back);
  if (resume) params.set("resume", "true");
  if (line) params.set("line", line);
  return `#/online/${item.id}?${params}`;
}

function onlineArt(item, loading = "eager", showRating = true, showFallbackTitle = false) {
  const badge = showRating ? ratingBadge(item.rating, "豆瓣评分（片源提供）") : null;
  const fallback = h("span", { class: "online-art-fallback", hidden: Boolean(item.poster), "aria-hidden": "true" },
    strokeIcon(ICON_FILM, "ui-icon", "0 0 24 24"),
    showFallbackTitle && item.name ? h("span", {}, item.name) : null);
  const img = item.poster ? h("img", {
    src: item.poster, alt: "", loading, decoding: "async",
    onerror: (e) => { e.currentTarget.hidden = true; fallback.hidden = false; },
  }) : null;
  return h("span", { class: "online-art", "aria-hidden": badge ? null : "true" }, img, fallback, badge);
}

function posterSkeletonGrid(count = 12) {
  return h("div", { class: "skeleton-grid", role: "status", "aria-label": "正在加载影片" },
    Array.from({ length: count }, () => h("div", { class: "skeleton-card", "aria-hidden": "true" },
      h("div", { class: "skeleton skeleton-poster" }),
      h("div", { class: "skeleton skeleton-line" }),
      h("div", { class: "skeleton skeleton-line short" }))));
}

function keywordHighlight(text, query) {
  const terms = query.split(/[\s,，、;；/／]+/u).filter(Boolean).sort((a, b) => b.length - a.length);
  if (!terms.length) return text;
  const pattern = terms.map((term) => term.replace(/[.*+?^$\{\}()|[\]\\]/g, "\\$&")).join("|");
  const matches = Array.from(text.matchAll(new RegExp(pattern, "giu")),
    (match) => [match.index, match.index + match[0].length]);
  return highlighted(text, matches);
}

const search = {
  wrap: $("#search"), input: $("#q"), clearBtn: $("#search-clear"),
  box: $("#suggest"), list: $("#suggest-list"), preview: $("#suggest-preview"),
  options: [], active: -1, keyboardChoice: false, controller: null, timer: 0, onlineTimer: 0, lastQuery: null,

  init() {
    const { input, clearBtn } = this;
    $("#search-shortcut").textContent = IS_MAC ? "⌘ K" : "Ctrl K";
    input.setAttribute("aria-keyshortcuts", IS_MAC ? "Meta+K /" : "Control+K /");
    const inputChanged = (event) => {
      this.syncClear();
      clearTimeout(this.timer);
      if (!event.isComposing) this.timer = setTimeout(() => this.fetch(), 120);
    };
    input.addEventListener("input", inputChanged);
    input.addEventListener("compositionend", inputChanged);
    input.addEventListener("focus", () => this.fetch(true));
    input.addEventListener("keydown", (e) => this.key(e));
    clearBtn.addEventListener("click", () => {
      input.value = "";
      this.syncClear();
      input.focus();
      this.fetch(true);
    });
    document.addEventListener("mousedown", (e) => { if (!this.wrap.contains(e.target)) this.close(); });
    document.addEventListener("keydown", (e) => {
      const typing = /INPUT|TEXTAREA|SELECT/.test(document.activeElement?.tagName);
      if ((e.key === "/" && !typing) || (e.key === "k" && (e.ctrlKey || e.metaKey))) {
        e.preventDefault(); input.focus(); input.select();
      }
    });
    this.syncClear();
  },

  syncClear() {
    const hasValue = Boolean(this.input.value);
    this.wrap.dataset.hasValue = String(hasValue);
    this.clearBtn.hidden = !hasValue;
  },

  async fetch(force = false) {
    const q = this.input.value.trim();
    if (!force && q === this.lastQuery && !this.box.hidden) return;
    this.lastQuery = q;
    clearTimeout(this.onlineTimer);
    this.controller?.abort(); // 只保留最新一次请求，旧响应直接丢弃
    const controller = new AbortController();
    this.controller = controller;
    const { signal } = controller;
    const keywordText = q.replace(/[\s,，、;；/／]+/gu, "");
    const data = {
      items: [], online: [], online_instant: [], recent: recent.list(), trending: [],
      localPending: true, onlinePending: keywordText.length >= 2 || /\p{Script=Han}/u.test(keywordText),
    };
    if (q && this.box.hidden) this.render(q, data);
    if (data.onlinePending) {
      this.onlineTimer = setTimeout(() => this.fetchOnline(q, data, signal), 280);
    }
    try {
      const local = await api(`/api/search/suggest?${new URLSearchParams({ q, limit: 5 })}`, { signal });
      Object.assign(data, local);
      if (Array.isArray(local.recent)) recent.sync(local.recent);
    } catch (e) {
      data.localError = e.message;
    }
    data.localPending = false;
    if (!signal.aborted) {
      this.render(q, data);
      if (!q && !data.trending?.length && !this.warmingTrending) {
        this.warmTrending(data, signal);
      }
    }
  },

  async warmTrending(data, signal) {
    this.warmingTrending = true;
    try {
      const shelves = await api("/api/online/recommendations/home", { signal });
      if (signal.aborted) return;
      const seen = new Set();
      const picks = [];
      const queues = (shelves || []).map((s) => [...(s.items || [])]).filter((q) => q.length);
      while (queues.length && picks.length < 8) {
        for (let i = queues.length - 1; i >= 0; i -= 1) {
          const item = queues[i].shift();
          if (item && !seen.has(item.id)) {
            seen.add(item.id);
            picks.push(item);
          }
          if (!queues[i].length) queues.splice(i, 1);
          if (picks.length >= 8) break;
        }
      }
      if (picks.length && !this.input.value.trim() && !this.box.hidden) {
        data.trending = picks;
        this.render("", data);
      }
    } catch { /* 离线或网络异常时不打扰空态 */ } finally {
      this.warmingTrending = false;
    }
  },

  async fetchOnline(q, data, signal) {
    try {
      data.online = await api(`/api/online/search?${new URLSearchParams({ q, limit: 6 })}`, { signal });
    } catch (e) {
      data.onlineError = e.message;
    }
    data.onlinePending = false;
    if (!signal.aborted) this.render(q, data);
  },

  render(q, data) {
    const selectedKey = this.keyboardChoice ? this.options[this.active]?.key : null;
    this.options = [];
    this.active = -1;
    this.keyboardChoice = false;
    const rows = [];
    if (!q) {
      const recents = recent.list();
      if (recents.length) {
        rows.push(h("div", { class: "suggest-section" }, "最近搜索",
          h("button", { type: "button", onclick: async () => { await recent.clear(); this.fetch(true); } }, "清除")));
        recents.forEach((t) => rows.push(this.termOption(t, ICON_CLOCK, true)));
      }
      if (data.trending?.length) {
        rows.push(h("div", { class: "suggest-section" }, "热门发现"));
        data.trending.slice(0, 6).forEach((item) => rows.push(this.trendingOption(item)));
      } else if (data.popular?.length) {
        const extra = data.popular.filter((t) => !recents.includes(t));
        if (extra.length) {
          rows.push(h("div", { class: "suggest-section" }, "热门搜索"));
          extra.forEach((t) => rows.push(this.termOption(t, ICON_TREND, false)));
        }
      }
      if (!rows.length) rows.push(h("div", { class: "suggest-empty" }, "输入部分片名、拼音首字母、演员或题材。多个关键词可用空格分开。"));
    } else {
      const mergedOnline = [];
      const seenOnline = new Set();
      for (const item of [...(data.online || []), ...(data.online_instant || [])]) {
        if (!seenOnline.has(item.id)) {
          seenOnline.add(item.id);
          mergedOnline.push(item);
        }
      }
      if (data.items.length) {
        rows.push(h("div", { class: "suggest-section" }, "本地片库"));
        data.items.forEach((item) => rows.push(this.titleOption(item, q)));
      }
      if (mergedOnline.length) {
        rows.push(h("div", { class: "suggest-section" }, "在线片源"));
        mergedOnline.slice(0, 6).forEach((item) => rows.push(this.onlineOption(item, q)));
      }
      if (data.localError) rows.push(h("div", { class: "suggest-section" }, "本地候选暂时无法读取"));
      if (data.onlinePending || data.localPending) {
        rows.push(h("div", { class: "suggest-section", role: "status" },
          data.onlinePending ? "正在查询在线候选…" : "正在查找本地候选…"));
      } else if (data.onlineError && !mergedOnline.length) {
        rows.push(h("div", { class: "suggest-section" }, data.onlineError));
      } else if (!data.items.length && !mergedOnline.length && !data.localError) {
        rows.push(h("div", { class: "suggest-empty" }, `没有找到「${q}」。`,
          data.suggestion ? h("span", {}, " 你要找的是 ",
            this.register(h("button", { type: "button", class: "suggest-correction",
              onclick: () => this.setQuery(data.suggestion) }, data.suggestion),
            { key: "correction", correction: data.suggestion }), "？") : null));
      }
      rows.push(this.register(h("button", { type: "button", class: "suggest-all", onclick: () => this.submit() },
        h("span", {}, "查看全部搜索结果"), strokeIcon(ICON_ARROW_RIGHT)), { key: "all-results" }));
    }
    this.list.replaceChildren(...rows);
    this.preview.replaceChildren();
    this.input.removeAttribute("aria-activedescendant");
    this.open();
    const restored = selectedKey ? this.options.findIndex((option) => option.key === selectedKey) : -1;
    if (restored >= 0) this.select(restored, true);
    else if (q && this.options[0]?.item) this.select(0);
  },

  register(el, option) {
    const index = this.options.length;
    el.id = `opt-${index}`;
    el.setAttribute("role", "option");
    el.addEventListener("mousemove", () => this.active !== index && this.select(index));
    this.options.push({ el, ...option });
    return el;
  },

  termOption(term, iconPath, removable = false) {
    const delBtn = removable ? h("button", {
      type: "button", class: "suggest-term-del", "aria-label": `删除搜索记录 ${term}`, title: "删除",
      onclick: async (e) => {
        e.stopPropagation();
        await recent.remove(term);
        this.fetch(true);
      },
    }, svgIcon(ICON_CLOSE, "0 0 16 16")) : null;
    return this.register(h("div", { class: "suggest-term", onclick: () => this.setQuery(term, true) },
      svgIcon(iconPath), h("span", { class: "suggest-term-text" }, term), delBtn), { term, key: "term:" + term });
  },

  trendingOption(item) {
    const el = h("div", { class: "suggest-item online-suggestion", onclick: () => {
      recent.add(item.name);
      this.close();
      this.input.blur();
      location.hash = onlinePath(item, { from: "home" });
    } },
      onlineArt(item, "eager", false),
      h("div", {},
        h("div", { class: "name" }, item.name),
        h("div", { class: "meta" }, [item.category, item.status].filter(Boolean).join(" · "))),
      Number.isFinite(item.rating) && item.rating > 0
        ? h("span", { class: "suggest-rating" }, starIcon(), item.rating.toFixed(1)) : null);
    return this.register(el, { item, onlineTitle: true, key: "trending:" + item.id });
  },

  titleOption(item, q) {
    const meta = [item.year, kindName(item.kind), item.kind === "series" ? `${item.episode_count} 集` : null].filter(Boolean).join(" · ");
    const el = h("div", { class: "suggest-item", onclick: () => {
      if (this.input.value.trim() === q) this.choose(item);
    } },
      h("img", { src: item.poster, alt: "", loading: "lazy" }),
      h("div", { style: "min-width:0" },
        h("div", { class: "name" }, highlighted(item.name, item.highlight),
          MATCH_NAMES[item.matched] ? h("span", { class: "badge" }, MATCH_NAMES[item.matched]) : null),
        h("div", { class: "meta" }, meta)),
      item.jump ? h("span", { class: "chip-jump" }, `直达 ${item.jump.label}`) : null);
    return this.register(el, { item, key: "local:" + item.id });
  },

  onlineOption(item, q) {
    const el = h("div", { class: "suggest-item online-suggestion", onclick: () => {
      if (this.input.value.trim() === q) this.choose(item, true);
    } }, onlineArt(item, "eager", false), h("div", {},
      h("div", { class: "name" }, keywordHighlight(item.name, q),
        MATCH_NAMES[item.matched] ? h("span", { class: "badge" }, MATCH_NAMES[item.matched]) : null),
      h("div", { class: "meta" }, [item.category, ...item.tags.slice(0, 2)].filter(Boolean).join(" · "))));
    return this.register(el, { item, onlineTitle: true, key: "online:" + item.id });
  },

  select(index, keyboard = false) {
    this.options[this.active]?.el.setAttribute("aria-selected", "false");
    this.active = index;
    this.keyboardChoice = keyboard;
    const option = this.options[index];
    if (!option) return;
    option.el.setAttribute("aria-selected", "true");
    option.el.scrollIntoView({ block: "nearest" });
    this.input.setAttribute("aria-activedescendant", option.el.id);
    if (option.onlineTitle) this.showOnlinePreview(option.item);
    else if (option.item) this.showPreview(option.item);
    else this.preview.replaceChildren();
  },

  showOnlinePreview(item) {
    this.preview.replaceChildren(h("div", { class: "online-preview" },
      h("div", { class: "suggest-preview-head online-preview-head" }, onlineArt(item, "eager", false),
        h("div", { style: "min-width:0" },
          h("p", { class: "preview-title" }, item.name),
          h("div", { class: "muted" }, [item.category, item.status, ...(item.tags || []).slice(0, 2)].filter(Boolean).join(" · ")))),
      item.overview ? h("p", { class: "preview-copy" }, item.overview) : null,
      item.cast ? h("div", { class: "online-preview-cast muted" }, "主演 ", item.cast.replaceAll(",", "、")) : null));
  },

  /** 右侧预览统一为紧凑横向头图，消除本地与在线切换时的高度跳变。 */
  async showPreview(item) {
    const resume = h("div");
    this.preview.replaceChildren(
      h("div", { class: "suggest-preview-head" },
        h("img", { src: item.poster, alt: "" }),
        h("div", { style: "min-width:0" },
          h("p", { class: "preview-title" }, item.name),
          h("div", { class: "muted" }, [item.year, kindName(item.kind), item.rating ? `评分 ${item.rating.toFixed(1)}` : null].filter(Boolean).join(" · ")))),
      item.genres?.length ? h("div", { class: "tags" }, item.genres.slice(0, 4).map((g) => h("span", { class: "tag" }, g))) : null,
      h("p", { class: "preview-copy" }, item.overview || "暂无简介"),
      resume);
    try {
      const detail = await titleDetail(item.id);
      const watched = detail.episodes.find((e) => e.id === detail.resume?.episode_id && e.seconds > 0);
      if (watched && this.options[this.active]?.item === item) {
        resume.replaceChildren(h("p", { class: "preview-resume" }, `上次看到 ${watched.label || ""} ${clock(watched.seconds)}`));
      }
    } catch { /* 忽略 */ }
  },

  key(e) {
    if (e.isComposing) return;
    const n = this.options.length;
    if (e.key === "ArrowDown" || e.key === "ArrowUp") {
      e.preventDefault();
      if (this.box.hidden) this.fetch(true);
      if (n) {
        const step = e.key === "ArrowDown" ? 1 : -1;
        const current = this.keyboardChoice ? this.active : step > 0 ? -1 : 0;
        this.select((current + step + n) % n, true);
      }
    } else if (e.key === "Enter") {
      e.preventDefault();
      const option = this.keyboardChoice ? this.options[this.active] : null;
      if (option?.item) this.choose(option.item, option.onlineTitle);
      else if (option?.term) this.setQuery(option.term, true);
      else if (option?.correction) this.setQuery(option.correction);
      else this.submit();
    } else if (e.key === "Escape") {
      if (!this.box.hidden) this.close(); else this.input.blur();
    }
  },

  choose(item, onlineTitle = false) {
    const q = this.input.value.trim();
    recent.add(q || item.name);
    this.close();
    this.input.blur();
    if (onlineTitle) location.hash = onlinePath(item, { q });
    else if (item.jump) openPlayer(item.jump.episode_id);
    else location.hash = `#/title/${item.id}`;
  },

  setQuery(q, submit = false) {
    this.input.value = q;
    this.syncClear();
    if (submit) this.submit(); else { this.input.focus(); this.fetch(true); }
  },

  submit() {
    const q = this.input.value.trim();
    if (!q) return;
    recent.add(q);
    this.close();
    this.input.blur();
    const hash = "#/search?q=" + encodeURIComponent(q);
    if (location.hash === hash) route();
    else location.hash = hash;
  },

  open() { this.box.hidden = false; this.input.setAttribute("aria-expanded", "true"); },
  close() {
    clearTimeout(this.timer);
    clearTimeout(this.onlineTimer);
    this.controller?.abort();
    this.lastQuery = null;
    this.options = [];
    this.active = -1;
    this.keyboardChoice = false;
    this.box.hidden = true; this.input.setAttribute("aria-expanded", "false");
    this.input.removeAttribute("aria-activedescendant");
  },
};

/* ============ 页面 ============ */

async function renderHome() {
  const heroSlot = h("div", { class: "discover-home" });
  const continueSlot = h("div", { class: "home-continue" });
  const favoritesSlot = h("div", { class: "home-favorites" });
  const shelvesSlot = h("div", { class: "discover-shelves" });
  const librarySlot = h("div", { class: "home-library" });
  view.replaceChildren(h("div", { class: "discover-layout" }, heroSlot, continueSlot, favoritesSlot, shelvesSlot, librarySlot));
  await Promise.all([
    loadHomeRecommendations(heroSlot, shelvesSlot),
    renderHomeLibrary(continueSlot, favoritesSlot, librarySlot),
  ]);
}

function syncFavoriteCache(kind, ref, favorited) {
  const idStr = String(ref);
  if (kind === "online") {
    for (const [key, entry] of onlineTitleCache) {
      if (key.startsWith(`${idStr}::`) && entry?.data) entry.data.favorited = favorited;
    }
  } else {
    const cached = titleCache.get(Number(ref));
    if (cached) cached.favorited = favorited;
  }
}

async function toggleFavoriteItem(payload, currentlyFavorited) {
  const ref = payload.kind === "online" ? payload.work_id : payload.title_id;
  if (currentlyFavorited) {
    await api(`/api/favorites/${payload.kind}/${encodeURIComponent(String(ref))}`, { method: "DELETE" });
    syncFavoriteCache(payload.kind, ref, false);
    return false;
  }
  await api("/api/favorites", { method: "PUT", body: payload });
  syncFavoriteCache(payload.kind, ref, true);
  return true;
}

function favoriteShelfCard(item, from = "home") {
  const isOnline = item.kind === "online";
  const onlineRef = isOnline
    ? { id: item.work_id, name: item.name, poster: item.poster, status: item.status, rating: item.rating }
    : null;
  const href = isOnline
    ? onlinePath(onlineRef, { from, line: item.line_id })
    : `#/title/${item.title_id}`;
  const card = h("a", { class: "recommendation-card", href, title: item.name },
    onlineArt(item, "lazy", true, true),
    h("div", { class: "recommendation-name" }, item.name),
    item.status ? h("div", { class: "recommendation-status muted" }, item.status) : null);
  return isOnline ? bindOnlinePrefetch(card, onlineRef, item.line_id || "") : card;
}

function continueWatchingCard(c) {
  const isOnline = c.kind === "online";
  const onlineItem = isOnline ? { id: c.work_id, name: c.name, poster: c.poster, status: c.label } : null;
  const detailHref = isOnline
    ? onlinePath(onlineItem, { from: "home", line: c.line_id, resume: true })
    : `#/title/${c.title_id}`;
  const pct = c.duration && !c.finished ? Math.min(100, (c.seconds / c.duration) * 100) : 0;
  const sub = c.finished
    ? `${c.label ? c.label + " · " : ""}已看完`
    : `${c.label ? c.label + " · " : ""}看到 ${clock(c.seconds)}`;
  const mainLink = h("a", {
    class: "card",
    href: detailHref,
    onclick: isOnline ? null : (e) => { e.preventDefault(); openPlayer(c.episode_id); },
  },
    h("div", { class: "poster" },
      c.poster ? h("img", { src: c.poster, alt: "", loading: "lazy", style: "object-position:center 30%", onerror: (e) => { e.currentTarget.hidden = true; } }) : null,
      h("span", { class: "cw-kind" }, isOnline ? "在线" : "本地"),
      h("div", { class: "cw-play-badge", "aria-hidden": "true" }, h("span", {}, svgIcon(ICON_PLAY))),
      pct ? h("div", { class: "progress" }, h("i", { style: `width:${pct}%` })) : null),
    h("div", { class: "label" }, c.name),
    h("div", { class: "sub" }, sub));
  if (isOnline) bindOnlinePrefetch(mainLink, onlineItem, c.line_id || "");
  return h("div", { class: "cw-card" },
    mainLink,
    h("a", { class: "cw-detail-link", href: detailHref, title: `查看 ${c.name} 详情` }, "详情"));
}

async function renderHomeLibrary(continueSlot, favoritesSlot, librarySlot) {
  const [data, terms] = await Promise.all([
    api("/api/home").catch(() => null),
    recent.load(),
  ]);
  if (!librarySlot.isConnected) return;
  const localResume = (data?.online_continue || []).map((c) => ({
    ...c, kind: "online", work_id: String(c.title_id),
  }));
  const resumeIds = new Set(localResume.map((c) => c.work_id));
  const recentPlayback = [
    ...localResume,
    ...(data?.continue || []).filter((c) => !(c.kind === "online" && resumeIds.has(String(c.work_id)))),
  ].sort((a, b) => (b.updated_at || 0) - (a.updated_at || 0)).slice(0, 12);
  if (recentPlayback.length) {
    const cwRail = h("div", { class: "rail cw" }, recentPlayback.map(continueWatchingCard));
    const cwWrap = h("div", { class: "rail-wrap" }, cwRail);
    bindHScrollFade(cwRail, cwWrap);
    continueSlot.replaceChildren(
      h("section", { class: "row" },
        h("h2", {}, "继续观看", h("a", { href: "#/history" }, h("span", {}, "全部记录"), strokeIcon(ICON_CHEVRON_RIGHT, "ui-icon chevron-inline"))),
        cwWrap));
  } else {
    continueSlot.replaceChildren();
  }
  if (data?.favorites?.length) {
    const posters = h("div", { class: "recommendation-list", "aria-label": "我的收藏" },
      data.favorites.map((item) => favoriteShelfCard(item, "home")));
    const viewport = h("div", { class: "shelf-viewport" }, posters);
    const shift = (direction) => posters.scrollBy({ left: direction * Math.max(160, posters.clientWidth - 160), behavior: "smooth" });
    const previous = h("button", { type: "button", class: "shelf-arrow", "aria-label": "我的收藏上一组", disabled: true,
      onclick: () => shift(-1) }, strokeIcon(ICON_CHEVRON_LEFT));
    const next = h("button", { type: "button", class: "shelf-arrow", "aria-label": "我的收藏下一组", onclick: () => shift(1) },
      strokeIcon(ICON_CHEVRON_RIGHT));
    const controls = h("div", { class: "shelf-controls" }, previous, next);
    bindHScrollFade(posters, viewport, { controls, previous, next });
    favoritesSlot.replaceChildren(
      h("section", { class: "recommendation-shelf" },
        h("header", { class: "shelf-heading" },
          h("h2", {}, "我的收藏"),
          h("a", { href: "#/favorites" }, h("span", {}, "全部收藏"), strokeIcon(ICON_CHEVRON_RIGHT, "ui-icon chevron-inline")),
          controls),
        viewport));
  } else {
    favoritesSlot.replaceChildren();
  }
  const blocks = [];
  if (data?.recent?.length) blocks.push(rail("本地片库 · 最近添加", data.recent, "#/search?sort=added"));
  for (const g of data?.genres || []) blocks.push(rail(g.genre, g.items, `#/search?genre=${encodeURIComponent(g.genre)}`));
  if (terms.length) {
    blocks.push(h("section", { class: "row" }, h("h2", {}, "最近搜索"),
      h("div", { class: "online-list" }, terms.map((term) => h("button", {
        type: "button", class: "ghost", onclick: () => search.setQuery(term, true),
      }, term)))));
  }
  librarySlot.replaceChildren(...blocks);
}

async function loadHomeRecommendations(heroSlot, shelvesSlot) {
  const path = "/api/online/recommendations/home";
  let finished = false;
  heroSlot.replaceChildren(h("div", { class: "skeleton skeleton-hero", role: "status", "aria-label": "正在加载推荐" }));
  shelvesSlot.replaceChildren(h("section", { class: "recommendation-shelf" }, posterSkeletonGrid(7)));
  const paint = (shelves, noticeText = "") => {
    const filmShelf = shelves.find((shelf) => shelf.category === "movies");
    const spotlight = filmShelf?.items.slice(0, 3) || [];
    heroSlot.replaceChildren(spotlight.length ? movieSpotlight(spotlight) : h("h1", { class: "discover-title" }, "推荐"));
    const rows = shelves.flatMap((shelf) => {
      const items = shelf === filmShelf ? shelf.items.slice(spotlight.length) : shelf.items;
      return items.length ? [recommendationShelf(shelf.title, items, "home", shelf.category)] : [];
    });
    const notice = noticeText ? h("p", { class: "muted", role: "status" }, noticeText) : null;
    shelvesSlot.replaceChildren(...(notice ? [notice] : []), ...rows);
  };
  const cached = api(`${path}?cached=true`).catch(() => []);
  cached.then((shelves) => {
    if (!finished && heroSlot.isConnected && shelves.length) {
      paint(shelves, "正在更新上次加载的推荐");
    }
  });
  try {
    const { shelves, error } = await api(`${path}?with_status=true`);
    finished = true;
    if (!heroSlot.isConnected) return;
    paint(shelves, error ? `${error} 已显示上次加载的推荐。` : "");
  } catch (error) {
    finished = true;
    const shelves = await cached;
    if (!heroSlot.isConnected) return;
    if (shelves.length) {
      paint(shelves, `${error.message} 已显示上次加载的推荐。`);
      return;
    }
    heroSlot.replaceChildren(h("div", { class: "discover-unavailable", role: "status" },
      h("p", {}, error.message || "推荐暂时无法加载。"),
      h("button", { type: "button", class: "ghost", onclick: () => loadHomeRecommendations(heroSlot, shelvesSlot) }, "重试"),
      h("button", { type: "button", class: "ghost", onclick: () => search.input.focus() }, "搜索片名")));
    shelvesSlot.replaceChildren();
  }
}

async function loadRecommendations(container, category, render) {
  const path = `/api/online/recommendations/${category}`;
  let finished = false;
  container.replaceChildren(posterSkeletonGrid(14));
  const retry = () => loadRecommendations(container, category, render);
  const notice = (message, canRetry) => h("p", { class: "muted", role: "status" }, message,
    canRetry ? h("button", { type: "button", class: "ghost", onclick: retry }, "重试") : null);
  const cached = api(`${path}?cached=true`).catch(() => []);
  cached.then((shelves) => {
    if (!finished && container.isConnected && shelves.length) {
      container.replaceChildren(notice("正在更新上次加载的推荐", false), ...render(shelves));
    }
  });
  try {
    const { shelves, error } = await api(`${path}?with_status=true`);
    if (!container.isConnected) return;
    const blocks = render(shelves);
    if (error) blocks.unshift(notice(`${error} 已显示上次加载的推荐。`, true));
    container.replaceChildren(...blocks);
  } catch (error) {
    const shelves = await cached;
    if (!container.isConnected) return;
    if (shelves.length) {
      container.replaceChildren(notice(`${error.message} 已显示上次加载的推荐。`, true), ...render(shelves));
      return;
    }
    container.replaceChildren(h("div", { class: "discover-unavailable", role: "status" },
      h("p", {}, error.message || "推荐暂时无法加载。"),
      h("button", { type: "button", class: "ghost", onclick: retry }, "重试"),
      h("button", { type: "button", class: "ghost", onclick: () => search.input.focus() }, "搜索片名")));
  } finally {
    finished = true;
  }
}

function movieSpotlight(items) {
  let selected = -1;
  let request;
  const stage = h("div", { class: "spotlight-stage" });
  const picks = items.map((item, index) => h("button", {
    type: "button", class: "spotlight-pick", "aria-pressed": "false", onclick: () => select(index),
  }, onlineArt(item, "eager", false), h("span", {}, item.name)));

  function select(index) {
    if (selected === index) return;
    selected = index;
    request?.abort();
    request = new AbortController();
    const { signal } = request;
    const item = items[index];
    const ambient = h("div", { class: "spotlight-ambient", "aria-hidden": "true" });
    if (item.poster) {
      const poster = h("img", {
        class: "spotlight-ambient-poster", src: item.poster, alt: "", decoding: "async", referrerPolicy: "no-referrer",
      });
      poster.addEventListener("error", () => poster.remove(), { once: true });
      ambient.appendChild(poster);
    }
    const mountBackdrop = (url) => {
      if (!url || signal.aborted || ambient.parentNode !== stage) return;
      const backdrop = h("img", {
        class: "spotlight-ambient-backdrop", src: url, alt: "", decoding: "async", referrerPolicy: "no-referrer",
      });
      const reveal = () => {
        if (signal.aborted || backdrop.parentNode !== ambient) return;
        backdrop.classList.add("loaded");
        ambient.classList.add("has-backdrop");
      };
      backdrop.addEventListener("load", reveal, { once: true });
      backdrop.addEventListener("error", () => backdrop.remove(), { once: true });
      ambient.appendChild(backdrop);
      if (backdrop.complete && backdrop.naturalWidth > 0) reveal();
    };
    const synopsis = h("p", { class: "spotlight-synopsis", hidden: !item.overview }, item.overview);
    picks.forEach((pick, i) => pick.setAttribute("aria-pressed", String(i === index)));
    const meta = h("div", { class: "spotlight-meta" },
      Number.isFinite(item.rating) && item.rating > 0 ? h("span", { class: "rating" }, starIcon(), `豆瓣 ${item.rating.toFixed(1)}`) : null,
      item.status ? h("span", { class: "spotlight-status" }, item.status) : null);
    const detailBtn = bindOnlinePrefetch(
      h("a", { class: "primary", href: onlinePath(item, { from: "home" }) }, "查看详情"),
      item,
    );
    replaceRenderedChildren(stage,
      ambient,
      h("div", { class: "spotlight-copy" },
        h("h1", {}, item.name), meta.childNodes.length ? meta : null,
        synopsis,
        h("div", { class: "spotlight-actions" }, detailBtn)));
    const cachedEnrich = peekOnlineEnrichCache(item.id, item.name, 1);
    if (cachedEnrich?.available && cachedEnrich.backdrop) {
      mountBackdrop(cachedEnrich.backdrop);
    } else {
      fetchOnlineEnrichData(item.id, item.name, item.tags || [], 1).then((enrich) => {
        if (enrich?.available && enrich.backdrop && stage.isConnected) mountBackdrop(enrich.backdrop);
      });
    }
    if (!item.overview) {
      api(`/api/online/titles/${item.id}?${new URLSearchParams({ name: item.name })}`, { signal }).then((title) => {
        if (title.overview && synopsis.isConnected) {
          synopsis.textContent = title.overview;
          synopsis.hidden = false;
        }
      }).catch(() => {});
    }
  }

  select(0);
  if (items.length > 1) {
    setTimeout(() => {
      if (!stage.isConnected) return;
      for (const item of items.slice(1)) {
        fetchOnlineEnrichData(item.id, item.name, item.tags || [], 1);
      }
    }, 350);
  }
  return h("section", { class: "movie-spotlight" }, stage,
    picks.length > 1 ? h("div", { class: "spotlight-picks", "aria-label": "切换推荐电影" }, picks) : null);
}

const shelfScrollControls = new WeakMap();
const shelfResize = new ResizeObserver((entries) => {
  for (const { target } of entries) shelfScrollControls.get(target)?.();
});

function bindHScrollFade(scroller, host, { controls, previous, next } = {}) {
  host.classList.add("hscroll-fade");
  function sync() {
    const overflow = scroller.scrollWidth - scroller.clientWidth;
    const hasOverflow = overflow >= 2;
    const left = hasOverflow && scroller.scrollLeft >= 2;
    const right = hasOverflow && scroller.scrollLeft < overflow - 2;
    host.dataset.overflowLeft = String(left);
    host.dataset.overflowRight = String(right);
    if (controls) controls.hidden = !hasOverflow;
    if (previous) previous.disabled = !left;
    if (next) next.disabled = !right;
  }
  scroller.addEventListener("scroll", sync, { passive: true });
  shelfScrollControls.set(scroller, sync);
  shelfResize.observe(scroller);
  requestAnimationFrame(sync);
  return sync;
}

function onlinePosterCard(item, from, back) {
  const card = h("a", { class: "recommendation-card", href: onlinePath(item, { from, back }), title: item.name },
    onlineArt(item, "lazy", true, true), h("div", { class: "recommendation-name" }, item.name),
    item.status ? h("div", { class: "recommendation-status muted" }, item.status) : null);
  return bindOnlinePrefetch(card, item);
}

function recommendationShelf(label, items, from, category) {
  const posters = h("div", { class: "recommendation-list", "aria-label": label },
    items.map((item) => onlinePosterCard(item, from)));
  const viewport = h("div", { class: "shelf-viewport" }, posters);
  const shift = (direction) => posters.scrollBy({ left: direction * Math.max(160, posters.clientWidth - 160), behavior: "smooth" });
  const previous = h("button", { type: "button", class: "shelf-arrow", "aria-label": `${label}上一组`, disabled: true,
    onclick: () => shift(-1) }, strokeIcon(ICON_CHEVRON_LEFT));
  const next = h("button", { type: "button", class: "shelf-arrow", "aria-label": `${label}下一组`, onclick: () => shift(1) },
    strokeIcon(ICON_CHEVRON_RIGHT));
  const controls = h("div", { class: "shelf-controls" }, previous, next);
  bindHScrollFade(posters, viewport, { controls, previous, next });
  return h("section", { class: "recommendation-shelf" },
    h("header", { class: "shelf-heading" }, h("h2", {}, label),
      category ? h("a", { href: `#/browse/${category}` },
        h("span", {}, `更多${browseCategories[category]}`), strokeIcon(ICON_CHEVRON_RIGHT, "ui-icon chevron-inline")) : null,
      controls),
    viewport);
}

const browseFilterNames = { region: "国家/地区", genre: "类型", year: "年份" };
const browseFilterOptions = new Map();

async function renderBrowse(category, params) {
  const label = browseCategories[category];
  document.title = `${label} · ATP`;
  const base = `#/browse/${category}`;
  const requestedHash = location.hash;
  const orders = browseOrders(category);
  const state = Object.fromEntries(Object.keys(browseFilterNames).map((key) => [key, params.get(key) || ""]));
  const rawOrder = params.get("order") || "3";
  const order = orders.some(([value]) => value === rawOrder) ? rawOrder : "3";
  const page = Math.min(10000, Math.max(1, Math.floor(Number(params.get("page"))) || 1));
  const filtered = Object.values(state).some(Boolean) || order !== "3";
  const library = params.get("library") === "1" || filtered || page > 1;
  const libraryLink = (patch = {}) => {
    const next = { library: "1", ...state, order: order === "3" ? "" : order, ...patch };
    if (next.order === "3") next.order = "";
    const query = new URLSearchParams(Object.entries(next).filter(([, value]) => value));
    return `${base}?${query}`;
  };
  const sections = h("div", { class: "browse-content" });
  const links = h("nav", { class: "browse-shelf-links", "aria-label": `${label}推荐分组`, hidden: true });
  const pendingOptions = browseFilterOptions.get(category);
  const activeFilter = document.activeElement?.closest(`[data-browse-category="${category}"] select`)?.name;
  const controls = Object.keys(browseFilterNames).map((key) => h("select", {
    name: key, disabled: true, onchange: (event) => { location.hash = libraryLink({ [key]: event.target.value, page: "" }); },
  }, h("option", {}, state[key] || "全部")));
  const orderControl = h("select", {
    name: "order",
    onchange: (event) => { location.hash = libraryLink({ order: event.target.value, page: "" }); },
  }, orders.map(([value, text]) => h("option", { value, selected: value === order }, text)));
  const filters = h("section", { class: "browse-filters", "aria-label": "在线片库筛选", hidden: !library },
    controls.map((control) => h("label", { "data-active": Boolean(state[control.name]) },
      h("span", {}, browseFilterNames[control.name]), glassSelect(control))),
    h("label", { "data-active": order !== "3" }, h("span", {}, "排序"), glassSelect(orderControl)),
    h("button", { type: "button", class: "ghost", disabled: !filtered, onclick: () => { location.hash = `${base}?library=1`; } }, "清空筛选"));
  const localKind = { movies: "movie", series: "series", anime: "anime" }[category];
  view.replaceChildren(h("div", { class: `discover-layout browse-page browse-${category}`, "data-browse-category": category },
    h("header", { class: "browse-masthead" }, h("h1", {}, label),
      h("nav", { class: "browse-modes", "aria-label": `${label}浏览方式` },
        h("a", { class: "ghost", href: base, "aria-current": library ? null : "page" }, "推荐"),
        h("a", { class: "ghost", href: libraryLink(page > 1 ? { page } : {}), "aria-current": library ? "page" : null }, "影片库")),
      localKind ? h("a", { class: "ghost", href: `#/search?kind=${localKind}` }, `本地${label}`) : null),
    filters, links, sections));

  function showFilters(options) {
    for (const control of controls) {
      const choices = options[control.name] || [];
      const current = state[control.name];
      replaceRenderedChildren(control, h("option", { value: "" }, choices.length || current ? "全部" : "片源未提供"),
        ...choices.map(([value, text]) => h("option", { value }, text)),
        current && !choices.some(([value]) => value === current) ? h("option", { value: current }, `${current}（不可用）`) : null);
      control.value = current;
      control.disabled = !choices.length && !current;
    }
  }

  if (!library) {
    loadRecommendations(sections, category, (shelves) => {
      const groups = shelves.map((shelf) => recommendationShelf(shelf.title, shelf.items, category));
      links.replaceChildren(...shelves.map((shelf, index) => h("button", { type: "button", class: "ghost",
        onclick: () => groups[index].scrollIntoView({ behavior: "smooth", block: "start" }),
      }, shelf.title)));
      links.hidden = false;
      return groups;
    });
    return;
  }

  if (pendingOptions) {
    showFilters(pendingOptions);
    const focusTarget = activeFilter === "order" ? orderControl : controls.find((control) => control.name === activeFilter);
    focusTarget?.focus({ preventScroll: true });
  }
  sections.replaceChildren(posterSkeletonGrid(18));

  try {
    const query = new URLSearchParams(Object.entries({ ...state, order, page }).filter(([, value]) => value));
    const data = await api(`/api/online/catalog/${category}?${query}`);
    if (!sections.isConnected || location.hash !== requestedHash) return;
    browseFilterOptions.set(category, data.filters);
    showFilters(data.filters);
    const back = libraryLink(page > 1 ? { page } : {});
    replaceRenderedChildren(sections,
      data.items.length ? h("div", { class: "grid browse-grid" }, data.items.map((item) => onlinePosterCard(item, category, back))) :
        h("p", { class: "empty", role: "status" }, "没有符合条件的影片，可调整筛选条件。"),
      data.has_previous || data.has_next ? h("nav", { class: "search-pages", "aria-label": "影片库分页" },
        data.has_previous ? h("a", { class: "ghost", href: libraryLink(page > 2 ? { page: page - 1 } : { page: "" }) }, "上一页") : null,
        h("span", { class: "muted" }, `第 ${page} 页`),
        data.has_next && page < 10000 ? h("a", { class: "ghost", href: libraryLink({ page: page + 1 }) }, "下一页") : null) : null);
  } catch (error) {
    if (!sections.isConnected || location.hash !== requestedHash) return;
    sections.replaceChildren(h("div", { class: "discover-unavailable", role: "status" },
      h("span", {}, error.message || "在线片库暂时无法加载。"),
      h("button", { type: "button", class: "ghost", onclick: route }, "重试")));
  }
}

function rail(title, items, more) {
  const scroller = h("div", { class: "rail" }, items.map((i) => posterCard(i)));
  const wrap = h("div", { class: "rail-wrap" }, scroller);
  bindHScrollFade(scroller, wrap);
  return h("section", { class: "row" },
    h("h2", {}, title, more ? h("a", { href: more }, h("span", {}, "全部"), strokeIcon(ICON_CHEVRON_RIGHT, "ui-icon chevron-inline")) : null),
    wrap);
}

async function renderSearch(params) {
  const q = params.get("q") || "";
  search.input.value = q;
  search.syncClear();
  const state = Object.fromEntries(["q", "kind", "genre", "year", "sort"].map((k) => [k, params.get(k) || ""]));
  const rawBack = params.get("back") || "";
  const backHref = rawBack.startsWith("#/") ? rawBack : "";
  const backLabel = params.get("back_label") || "";
  if (!Object.hasOwn(SEARCH_KINDS, state.kind)) state.kind = "";
  const page = Math.min(1000, Math.max(1, Math.floor(Number(params.get("page"))) || 1));
  const title = q ? `「${q}」的搜索结果` : state.kind ? `全部${SEARCH_KINDS[state.kind]}` : state.genre || "全部影片";
  const content = h("div", { class: "search-layout" });
  view.replaceChildren(content);

  const link = (patch) => {
    const next = new URLSearchParams(Object.entries({
      ...state,
      ...(backHref ? { back: backHref, back_label: backLabel } : {}),
      ...patch,
    }).filter(([, v]) => v));
    if (next.get("page") === "1") next.delete("page");
    return `#/search?${next}`;
  };

  const backControl = backHref
    ? makeBackLink(backHref, backLabel ? `返回 ${backLabel}` : "返回")
    : (navHistory.canBack() ? makeBackLink(null, "返回") : null);
  const head = h("div", { class: "results-head" }, h("h1", {}, title));
  replaceRenderedChildren(content, backControl, head, h("p", { class: "muted", role: "status" }, "正在搜索…"));
  const query = new URLSearchParams(Object.entries({
    ...state, page, size: SEARCH_PAGE_SIZE,
  }).filter(([, v]) => v));
  const includesOnline = Boolean(q.trim() && !state.genre && !state.year);
  const path = `/api/search?${query}`;
  if (!includesOnline) {
    draw(await api(path));
    return;
  }

  let onlineDone = false;
  const local = api(`${path}&preview=true`).then((data) => {
    if (!onlineDone) draw(data, true);
    return data;
  }).catch(() => null);
  try {
    const data = await api(`${path}&include_online=true`);
    onlineDone = true;
    draw(data);
  } catch (error) {
    onlineDone = true;
    const data = await local;
    if (!data) throw error;
    draw({ ...data, online_error: error.message || "在线搜索暂时无法使用。" });
  }

  function draw(data, pending = false) {
    if (!content.isConnected) return;
    if (hover.owner && content.contains(hover.owner)) hideHover();
    const lastPage = Math.max(1, Math.ceil(data.total / SEARCH_PAGE_SIZE));
    if (!pending && page > lastPage) {
      navHistory.replaceHash(link({ page: lastPage }));
      route(false);
      return;
    }

    const sortControl = window.atpMobile ? null : h("label", { class: "results-sort" },
      h("span", {}, "本地排序"),
      glassSelect(h("select", { "aria-label": "本地结果排序", onchange: (e) => (location.hash = link({ sort: e.target.value })) },
        [["relevance", "按相关度"], ["added", "最近添加"], ["year", "按年份"], ["rating", "按评分"], ["name", "按名称"]]
          .map(([v, t]) => h("option", { value: v, selected: (state.sort || "relevance") === v }, t)))));
    head.replaceChildren(h("h1", {}, title),
      h("span", { class: "muted" }, `${pending || data.online_error ? "本地" : "共"} ${data.total} 部`), sortControl);
    const facet = (label, key, options, total) => h("div", { class: "filter" }, h("span", {}, label),
      [["", "全部", total], ...options].map(([value, text, count]) => {
        const selected = state[key] === String(value);
        return h("a", { href: link({ [key]: value }), class: selected ? "on" : "",
          "aria-current": selected ? "true" : null }, text, count != null ? h("small", {}, count) : null);
      }));
    const { kind, genre, year } = data.facets;
    const typeCounts = pending || data.online_error ? null : kind;
    const typeTotal = typeCounts ? Object.values(typeCounts).reduce((sum, count) => sum + count, 0) : null;
    const filters = h("div", { class: "filters" },
      facet("类型", "kind", Object.entries(SEARCH_KINDS)
        .filter(([value]) => value !== "other" || kind.other || state.kind === value)
        .map(([value, text]) => [value, text, typeCounts ? typeCounts[value] || 0 : null]), typeTotal),
      genre.length ? facet("本地题材", "genre", genre.map((g) => [g.value, g.value, g.count])) : null,
      year.length ? facet("本地年份", "year", year.slice(0, 15).map((y) => [y.value, y.value, y.count])) : null);
    const grid = h("div", { class: "grid" }, data.items.map((item) => {
      const card = posterCard(item);
      if (item.jump) card.addEventListener("click", (e) => { e.preventDefault(); openPlayer(item.jump.episode_id); });
      return card;
    }));
    const localSection = data.items.length
      ? h("section", { class: "row local-results" }, h("h2", {}, "本地片库"), grid)
      : null;
    const suggestion = !data.total && data.suggestion ? h("p", { class: "didyoumean" }, "你要找的是 ",
      h("a", { href: link({ q: data.suggestion }) }, data.suggestion), " 吗？") : null;
    replaceRenderedChildren(content, backControl, head, filters,
      pending ? h("p", { class: "muted online-search-pending", role: "status" }, "正在搜索在线片源…") :
        data.online_items?.length || data.online_error ? onlineSearchResults(data, q, link({ page })) : null,
      suggestion,
      localSection,
      !pending && !data.total && !data.online_error ? h("div", { class: "empty" }, "没有符合条件的影片") : null,
      !pending && lastPage > 1 ? searchPagination(page, lastPage, link) : null);
  }
}

function onlineSearchResults(data, q, back) {
  return h("section", { class: "row online-results" }, h("h2", {}, "在线片源"),
    data.online_error ? h("div", { class: "muted", role: "status" }, data.online_error, " ",
      h("button", { type: "button", class: "ghost", onclick: route }, "重试")) :
      h("ul", { class: "online-list" }, data.online_items.map((item) => h("li", {},
        bindOnlinePrefetch(
          h("a", { class: "online-result", href: onlinePath(item, { q, back }) }, onlineArt(item, "lazy"),
            h("div", { class: "online-result-copy" }, h("h3", {}, keywordHighlight(item.name, q),
              MATCH_NAMES[item.matched] ? h("span", { class: "badge" }, MATCH_NAMES[item.matched]) : null),
              h("div", { class: "muted" }, [item.category, ...item.tags.slice(0, 4)].filter(Boolean).join(" · ")),
              item.overview ? h("p", {}, item.overview) : null)),
          item,
        )))));
}

function searchPagination(page, lastPage, link) {
  const pageLink = (number, label) => h("a", { class: "ghost", href: link({ page: number }),
    "aria-current": number === page ? "page" : null }, label);
  const numbers = [];
  for (let number = 1; number <= lastPage; number += 1) {
    if (lastPage <= 7 || number === 1 || number === lastPage || Math.abs(number - page) <= 1) {
      if (numbers.length && number > numbers.at(-1) + 1) numbers.push(null);
      numbers.push(number);
    }
  }
  return h("nav", { class: "search-pages", "aria-label": "搜索结果分页" },
    page > 1 ? pageLink(page - 1, "上一页") : null,
    numbers.map((number) => number ? pageLink(number, number) : h("span", { "aria-hidden": "true" }, "…")),
    page < lastPage ? pageLink(page + 1, "下一页") : null);
}

let activeEnrichController = null;
let stageBackdropEl = null;

function setStageBackdrop(fanartUrl, posterFallbackUrl, onFanartReady) {
  if (!stageBackdropEl) {
    stageBackdropEl = h("div", { class: "cinema-stage-backdrop", "aria-hidden": "true" });
    document.body.prepend(stageBackdropEl);
  }
  const nextSrc = fanartUrl || posterFallbackUrl || "";
  const nextIsFallback = !fanartUrl && Boolean(posterFallbackUrl);
  if (stageBackdropEl.dataset.src === nextSrc && stageBackdropEl.dataset.fallback === String(nextIsFallback)) {
    if (fanartUrl && stageBackdropEl.dataset.fanartLoaded === "true") onFanartReady?.();
    document.body.classList.add("cinema-backdrop-active");
    return;
  }
  stageBackdropEl.dataset.src = nextSrc;
  stageBackdropEl.dataset.fallback = String(nextIsFallback);
  stageBackdropEl.dataset.fanartLoaded = "false";
  document.body.classList.add("cinema-backdrop-active");
  if (!nextSrc) {
    stageBackdropEl.replaceChildren();
    return;
  }

  // 保留旧背景图作为底层，待新图完全解码淡入后再清理底层，避免切换瞬间闪黑
  const previousImages = Array.from(stageBackdropEl.querySelectorAll("img"));
  const cleanupOlder = (currentImg) => {
    setTimeout(() => {
      for (const old of previousImages) {
        if (old !== currentImg && old.isConnected) old.remove();
      }
    }, 460);
  };

  const img = h("img", {
    class: `cinema-backdrop-img${nextIsFallback ? " is-poster-fallback" : ""}`,
    src: nextSrc, alt: "", decoding: "async",
    onload: (e) => {
      const target = e.currentTarget;
      requestAnimationFrame(() => target.classList.add("loaded"));
      if (!nextIsFallback && stageBackdropEl?.dataset.src === nextSrc) {
        stageBackdropEl.dataset.fanartLoaded = "true";
        onFanartReady?.();
      }
      cleanupOlder(target);
    },
    onerror: (e) => {
      const target = e.currentTarget;
      if (!nextIsFallback && posterFallbackUrl) {
        target.classList.add("is-poster-fallback");
        target.src = posterFallbackUrl;
        if (stageBackdropEl) stageBackdropEl.dataset.fallback = "true";
      } else {
        target.remove();
      }
    },
  });
  stageBackdropEl.append(img);
  if (img.complete && img.naturalWidth > 0) {
    img.classList.add("loaded");
    if (!nextIsFallback && stageBackdropEl?.dataset.src === nextSrc) {
      stageBackdropEl.dataset.fanartLoaded = "true";
      onFanartReady?.();
    }
    cleanupOlder(img);
  }
}

function clearStageBackdrop() {
  document.body.classList.remove("cinema-backdrop-active");
  stageBackdropEl?.remove();
  stageBackdropEl = null;
}

function buildOnlineStillSkeletonStrip(count = 5) {
  return h("div", { class: "still-strip-wrap", "aria-hidden": "true" },
    h("div", { class: "still-strip" },
      Array.from({ length: count }, () => h("div", { class: "still-card" },
        h("div", { class: "still-media cinema-shimmer" }),
        h("div", { class: "cinema-sk-still-title cinema-shimmer" }),
        h("div", { class: "cinema-sk-still-meta cinema-shimmer" })))));
}

function buildOnlineCinemaSkeleton(preview, fallbackName, expectSeries = true) {
  const titleText = preview?.name || fallbackName || "";
  const hero = h("section", { class: "online-cinema-hero is-skeleton", role: "status", "aria-label": "正在加载影片详情" },
    h("div", { class: "cinema-hero-grid" },
      h("div", { class: "cinema-copy" },
        titleText
          ? h("h1", {}, titleText)
          : h("div", { class: "cinema-sk-line cinema-shimmer", style: "width:280px;height:40px;margin-bottom:12px" }),
        expectSeries ? h("div", { class: "cinema-sk-subhead cinema-shimmer" }) : null,
        h("div", { class: "cinema-sk-meta" },
          h("span", { class: "cinema-sk-pill cinema-shimmer", style: "width:48px" }),
          h("span", { class: "cinema-sk-pill cinema-shimmer", style: "width:62px" }),
          h("span", { class: "cinema-sk-pill cinema-shimmer", style: "width:92px" }),
          h("span", { class: "cinema-sk-pill cinema-shimmer", style: "width:118px" })),
        h("div", { class: "cinema-sk-synopsis" },
          h("span", { class: "cinema-sk-line cinema-shimmer", style: "width:94%" }),
          h("span", { class: "cinema-sk-line cinema-shimmer", style: "width:86%" }),
          h("span", { class: "cinema-sk-line cinema-shimmer", style: "width:56%" })),
        h("div", { class: "cinema-sk-actions" },
          h("span", { class: "cinema-sk-cta cinema-shimmer" }),
          h("span", { class: "cinema-sk-icon cinema-shimmer" }),
          h("span", { class: "cinema-sk-icon cinema-shimmer" })))));
  const episodes = expectSeries
    ? h("section", { class: "episodes online-episodes is-skeleton", "aria-hidden": "true" },
      h("header", {},
        h("h2", {}, "选集"),
        h("span", { class: "cinema-sk-pill cinema-shimmer", style: "width:128px;height:28px" })),
      buildOnlineStillSkeletonStrip(5))
    : null;
  return [hero, episodes].filter(Boolean);
}

async function renderOnlineTitle(id, params) {
  const name = params.get("name") || "";
  const q = params.get("q") || name;
  const from = params.get("from");
  const returnPath = params.get("back");
  const fromCategory = Object.hasOwn(browseCategories, from);
  const back = from === "home" ? ["返回首页", "#/"]
    : from === "favorites" ? ["返回我的收藏", "#/favorites"]
    : from === "history" ? ["返回观看记录", "#/history"]
    : fromCategory ? [`返回${browseCategories[from]}`, returnPath?.startsWith(`#/browse/${from}?`) ? returnPath : `#/browse/${from}`]
    : ["返回搜索", returnPath?.startsWith("#/search?") ? returnPath : `#/search?${new URLSearchParams({ q })}`];

  const preview = onlinePreviewCache.get(String(id)) || null;
  const initialLine = params.get("line") || "";
  const resumeRequested = params.get("resume") === "true";
  const initialHint = guessEpisodeCountHint(preview, name);
  const cachedTitle = resumeRequested ? null : peekOnlineTitleCache(id, initialLine);
  const cachedEnrich = peekOnlineEnrichCache(id, preview?.name || name, initialHint);

  // 首帧零黑屏：立即以海报柔化光晕铺底，并呈现与最终影院详情页 1:1 对齐的骨架结构
  if (preview?.poster && !cachedEnrich?.backdrop) {
    setStageBackdrop("", preview.poster);
  }
  const content = h("div", {}, ...(cachedTitle && cachedEnrich
    ? []
    : buildOnlineCinemaSkeleton(preview, name, initialHint > 1)));
  view.replaceChildren(h("article", { class: "online-title" },
    makeBackLink(back[1], back[0]), content));
  document.title = `${preview?.name || name} · ATP`;

  activeEnrichController?.abort();
  const enrichController = new AbortController();
  activeEnrichController = enrichController;

  let currentTitle = null;
  let enriched = cachedEnrich || null;
  let enrichPending = !cachedEnrich;
  let hasAnimatedInitial = false;
  const uiState = { selectedIndex: null, viewMode: "auto", manual: Boolean(initialLine) && !resumeRequested };

  // 与剧集详情完全并行发起 TMDB 增强请求，彻底消除串行瀑布等待
  let activeEnrichHint = initialHint;
  let enrichPromise = cachedEnrich
    ? Promise.resolve(cachedEnrich)
    : fetchOnlineEnrichData(id, preview?.name || name, preview?.tags || [], initialHint);

  function redraw(animate = false) {
    if (!content.isConnected || !currentTitle) return;
    renderOnlineEpisodes(content, currentTitle, selectLine, enriched, uiState, {
      enrichPending,
      animateReveal: animate,
    });
  }

  async function predecodeEnrichedHero(data) {
    if (!data?.available) return;
    const tasks = [];
    if (data.backdrop) tasks.push(preloadImage(data.backdrop, 420));
    if (data.logo) tasks.push(preloadImage(data.logo, 420));
    if (tasks.length) await Promise.all(tasks);
  }

  async function selectLine(line = "", { initial = false, resume = false, userSelected = false } = {}) {
    const title = await fetchOnlineTitleData(id, name, line, { fresh: !initial, resume });
    if (!content.isConnected || enrichController.signal.aborted) return;
    if (userSelected) uiState.manual = true;
    if (line || resume) {
      params.delete("resume");
      if (title.line_id) params.set("line", title.line_id);
      else params.delete("line");
      navHistory.replaceHash(`#/online/${id}?${params}`);
    }
    document.title = `${title.name} · ATP`;
    currentTitle = title;

    if (initial) {
      const actualCount = Math.max(1, (title.episodes || []).length);
      const actualIsSeries = actualCount > 1;
      const hintIsSeries = activeEnrichHint > 1;
      if (actualIsSeries !== hintIsSeries) {
        activeEnrichHint = actualCount;
        enriched = peekOnlineEnrichCache(id, title.name || name, actualCount);
        enrichPending = !enriched;
        enrichPromise = enriched
          ? Promise.resolve(enriched)
          : fetchOnlineEnrichData(id, title.name || name, title.tags || [], actualCount);
      }

      if (enrichPending) {
        // 协同等待短暂窗口（最多 950ms），让详情与影院元数据一次性原子呈现在同一屏，杜绝先旧后新割裂感
        const settled = await Promise.race([
          enrichPromise.then((data) => ({ done: true, data })),
          new Promise((resolve) => setTimeout(() => resolve({ done: false, data: null }), 950)),
        ]);
        if (!content.isConnected || enrichController.signal.aborted) return;
        if (settled.done) {
          enriched = settled.data;
          enrichPending = false;
          await predecodeEnrichedHero(enriched);
          if (!content.isConnected || enrichController.signal.aborted) return;
        } else {
          // 若 TMDB 偶发超过 950ms：先展示可交互的主播放区 + 16:9 剧照骨架，待完成后原地平滑补齐，绝不闪现旧网格
          enrichPromise.then(async (data) => {
            if (!content.isConnected || enrichController.signal.aborted) return;
            await predecodeEnrichedHero(data);
            if (!content.isConnected || enrichController.signal.aborted) return;
            enriched = data;
            enrichPending = false;
            redraw(false);
          });
        }
      } else {
        await predecodeEnrichedHero(enriched);
        if (!content.isConnected || enrichController.signal.aborted) return;
      }
      const shouldAnimate = !hasAnimatedInitial && !(cachedTitle && cachedEnrich);
      hasAnimatedInitial = true;
      redraw(shouldAnimate);
      if (resume && title.resume_index != null) {
        uiState.manual = false;
        desktop.send("play-online", {
          ref: title.playback_ref, line: title.line_id, index: title.resume_index, manual: uiState.manual,
        });
      }
      return;
    }

    redraw(false);
  }
  try {
    await selectLine(initialLine, { initial: true, resume: resumeRequested });
  } catch (error) {
    if (content.isConnected) content.replaceChildren(error.message, " ", h("button", { type: "button", class: "ghost", onclick: route }, "重试"));
  }
}

function episodeProgressFraction(state) {
  if (!state || state.watched) return 0;
  if (state.duration > 0 && state.seconds > 0) return Math.min(0.98, Math.max(0.03, state.seconds / state.duration));
  return 0;
}

function renderOnlineEpisodes(content, title, selectLine, enriched, uiState, options = {}) {
  const { enrichPending = false, animateReveal = false } = options;
  const episodes = title.episodes || [];
  const positions = title.positions || [];
  const states = (title.episode_states && title.episode_states.length === episodes.length)
    ? title.episode_states
    : episodes.map((_, i) => ({ seconds: positions[i] || 0, duration: null, watched: false, episode_number: null }));

  const resumeIndex = states.findLastIndex((st) => st.seconds > 0 && !st.watched);
  const fallbackIndex = resumeIndex >= 0 ? resumeIndex : states.findLastIndex((st) => st.seconds > 0);
  if (uiState.selectedIndex == null || uiState.selectedIndex < 0 || uiState.selectedIndex >= episodes.length) {
    uiState.selectedIndex = Math.max(fallbackIndex, 0);
  }
  let activeIndex = uiState.selectedIndex;
  let switchingLine = false;

  const epArtworkFor = (index) => {
    const num = states[index]?.episode_number;
    if (!num || !enriched?.episodes) return null;
    return enriched.episodes[String(num)] || null;
  };
  const hasEpisodeStills = Boolean(
    enriched?.available && episodes.length > 1 &&
    episodes.slice(0, 20).some((_, i) => Boolean(epArtworkFor(i)?.still)),
  );
  const showPendingStills = enrichPending && episodes.length > 1 && uiState.viewMode !== "grid";
  const effectiveMode = showPendingStills
    ? "stills-pending"
    : (hasEpisodeStills && uiState.viewMode !== "grid" ? "stills" : "grid");

  const play = (index) => {
    if (!switchingLine) desktop.send("play-online", { ref: title.playback_ref, line: title.line_id, index, manual: uiState.manual });
  };

  /* ---- 全屏全景影院 Hero（统一左锚定排版，绝不跳动） ---- */
  const hero = h("section", { class: `online-cinema-hero${animateReveal ? " cinema-reveal" : ""}` });
  const fanartUrl = enriched?.backdrop || "";
  const posterFallbackUrl = title.poster || "";
  const showSidePoster = !fanartUrl && !enrichPending && Boolean(posterFallbackUrl);
  setStageBackdrop(fanartUrl, posterFallbackUrl);

  // 始终保留文字标题兜底，仅在 Logo 图片实际解码完成后无缝切换，绝不出现无标题空白
  const titleHeading = h("h1", {}, title.name);
  const titleSlot = h("div", {}, titleHeading);
  if (enriched?.logo) {
    const logoImg = h("img", {
      class: "cinema-logo", src: enriched.logo, alt: title.name, decoding: "async",
      onload: () => {
        if (titleSlot.isConnected) titleSlot.replaceChildren(logoImg);
      },
      onerror: () => {
        if (titleSlot.isConnected && !titleSlot.contains(titleHeading)) titleSlot.replaceChildren(titleHeading);
      },
    });
    if (logoImg.complete && logoImg.naturalWidth > 0) {
      titleSlot.replaceChildren(logoImg);
    }
  }

  const hasAnyOverview = Boolean(
    title.overview || enriched?.overview || episodes.some((_, i) => epArtworkFor(i)?.overview),
  );
  const epSubhead = h("p", { class: "cinema-ep-subhead", hidden: true });
  const metaRow = h("div", { class: "cinema-meta-row" });
  const synopsisEl = h("p", {
    class: episodes.length > 1 ? "cinema-synopsis is-fixed-lines" : "cinema-synopsis",
    hidden: true,
  });

  const playBtn = episodes.length ? h("button", {
    type: "button", class: "play-primary-btn", onclick: () => play(activeIndex),
  }) : null;
  const watchTip = h("span", { class: "cinema-tip", role: "tooltip" }, "标为已看");
  const watchBtn = episodes.length ? h("button", {
    type: "button", class: "ghost cinema-icon-btn watch-toggle-btn",
    "aria-pressed": "false", "aria-label": "标为已看",
  }) : null;

  const canDownload = episodes.length && window.desktopBridge;
  const downloadPicker = canDownload && episodes.length > 1 ? h("select", {
    "aria-label": "要下载的剧集",
  }, episodes.map((item, index) => h("option", {
    value: String(index), selected: index === activeIndex,
  }, item.episode || "正片"))) : null;
  const downloadButton = canDownload ? h("button", { type: "button", class: "ghost", onclick: () => {
    const index = downloadPicker ? Number(downloadPicker.value) : activeIndex;
    desktop.send("download-online", { ref: title.playback_ref, line: title.line_id, index });
  } }, downloadPicker ? "下载所选集" : `下载 ${episodes[activeIndex]?.episode || "正片"}`) : null;
  const sourceIconBtn = h("a", {
    class: "ghost cinema-icon-btn source-link-btn",
    href: title.source_url, rel: "noopener noreferrer",
    "aria-label": "打开来源网页",
  }, makeIcon(ICON_SOURCE_LINK));
  const sourceTextLink = h("a", { class: "ghost", href: title.source_url, rel: "noopener noreferrer" }, "打开来源网页");
  const favTip = h("span", { class: "cinema-tip", role: "tooltip" }, title.favorited ? "已收藏（点击取消）" : "收藏");
  const favBtn = h("button", {
    type: "button", class: "ghost cinema-icon-btn fav-toggle-btn",
    "aria-pressed": String(Boolean(title.favorited)),
    "aria-label": title.favorited ? "已收藏（点击取消）" : "收藏",
  });
  function syncFavoriteBtn() {
    const saved = Boolean(title.favorited);
    const label = saved ? "已收藏（点击取消）" : "收藏";
    favBtn.setAttribute("aria-pressed", String(saved));
    favBtn.setAttribute("aria-label", label);
    favTip.textContent = label;
    favBtn.replaceChildren(makeIcon(saved ? ICON_BOOKMARK_FILLED : ICON_BOOKMARK));
  }
  syncFavoriteBtn();
  favBtn.addEventListener("click", async () => {
    const rating = (Number.isFinite(title.rating) && title.rating > 0) ? title.rating : (enriched?.rating || null);
    const status = title.status || (episodes.length > 1 ? `共 ${episodes.length} 集` : (episodes[0]?.episode || ""));
    favBtn.disabled = true;
    try {
      title.favorited = await toggleFavoriteItem({
        kind: "online",
        work_id: String(title.id),
        name: title.name,
        poster: title.poster || "",
        status,
        rating,
        line_id: title.line_id || "",
      }, Boolean(title.favorited));
      syncFavoriteBtn();
      showToast(title.favorited ? "已加入收藏" : "已取消收藏");
    } catch (error) {
      showToast(error.message || "更新收藏失败", true);
    } finally {
      favBtn.disabled = false;
    }
  });
  const wrapTip = (control, tipEl) => h("span", { class: "cinema-tip-wrap" }, control, tipEl);

  const formattedCast = title.cast ? title.cast.replaceAll(",", "、") : "";
  const creditsRow = h("div", { class: "cinema-credits-inline" },
    title.director && title.director !== "未知" ? h("span", {}, h("strong", {}, "导演"), title.director) : null,
    !enrichPending && !enriched?.cast?.length && formattedCast && formattedCast !== "未知"
      ? h("span", {}, h("strong", {}, "主演"), formattedCast) : null,
    !enrichPending && !enriched?.release_date && title.release && title.release !== "未知"
      ? h("span", {}, h("strong", {}, "首映"), title.release) : null);

  function syncHeroForEpisode(index) {
    activeIndex = index;
    uiState.selectedIndex = index;
    const ep = episodes[index];
    const st = states[index] || { seconds: 0, duration: null, watched: false };
    const art = epArtworkFor(index);

    if (ep && episodes.length > 1) {
      const epName = ep.episode || `第 ${index + 1} 集`;
      epSubhead.textContent = art?.title && art.title !== title.name ? `${epName} · ${art.title}` : epName;
      epSubhead.hidden = false;
    } else {
      epSubhead.hidden = true;
    }

    const displayRating = (Number.isFinite(title.rating) && title.rating > 0) ? title.rating : enriched?.rating;
    const runtime = art?.runtime || enriched?.runtime;
    const relDate = art?.air_date || enriched?.release_date || (title.release !== "未知" ? title.release : "");
    const genres = enriched?.genres?.length ? enriched.genres : [...new Set([title.status, ...(title.tags || [])].filter(Boolean))];
    replaceRenderedChildren(metaRow,
      displayRating ? h("span", { class: "rating" }, starIcon(), displayRating.toFixed(1)) : null,
      runtime ? h("span", {}, `${runtime} 分钟`) : null,
      relDate ? h("span", {}, relDate) : null,
      enriched?.content_rating ? h("span", { class: "cert-badge" }, enriched.content_rating) : null,
      genres.length ? h("span", { class: "meta-tags" }, genres.slice(0, 4).join(" · ")) : null);

    const overview = art?.overview || title.overview || enriched?.overview || "";
    if (overview || (episodes.length > 1 && hasAnyOverview)) {
      synopsisEl.textContent = overview;
      synopsisEl.hidden = false;
    } else {
      synopsisEl.hidden = true;
    }

    if (playBtn && ep) {
      const frac = episodeProgressFraction(st);
      const inProgress = st.seconds > 0 && !st.watched;
      const label = inProgress
        ? `继续 ${clock(st.seconds)}`
        : episodes.length > 1 ? `播放 ${ep.episode || `第 ${index + 1} 集`}` : "立即播放";
      playBtn.classList.toggle("has-progress", inProgress && frac > 0);
      replaceRenderedChildren(playBtn,
        inProgress && frac > 0 ? h("i", { class: "play-progress-fill", style: `width:${Math.round(frac * 100)}%` }) : null,
        svgIcon(ICON_PLAY),
        h("span", {}, label),
        inProgress && frac > 0 ? h("div", { class: "progress" }, h("i", { style: `width:${Math.round(frac * 100)}%` })) : null);
    }

    if (watchBtn && ep) {
      const watched = Boolean(st.watched);
      const label = watched ? "已看（点击取消）" : "标为已看";
      watchBtn.setAttribute("aria-pressed", String(watched));
      watchBtn.setAttribute("aria-label", label);
      watchTip.textContent = label;
      watchBtn.replaceChildren(makeIcon(watched ? ICON_WATCHED_EYE : ICON_WATCH_EYE));
    }
    if (downloadPicker) downloadPicker.value = String(index);
  }

  watchBtn?.addEventListener("click", async () => {
    const ep = episodes[activeIndex];
    const st = states[activeIndex];
    if (!ep || !st) return;
    const nextWatched = !st.watched;
    watchBtn.disabled = true;
    try {
      await api("/api/online/episodes/watched", {
        method: "PUT",
        body: {
          work_id: String(title.id),
          progress_key: ep.progress_key || ep.address,
          previous_keys: ep.previous_addresses || [],
          episode_label: ep.episode || "正片",
          watched: nextWatched,
          duration: st.duration,
        },
      });
      st.watched = nextWatched;
      st.seconds = 0;
      positions[activeIndex] = 0;
      renderOnlineEpisodes(content, title, selectLine, enriched, uiState, options);
      showToast(nextWatched ? "已标记为已看" : "已取消已看标记");
    } catch (error) {
      watchBtn.disabled = false;
      showToast(error.message || "更新观看状态失败", true);
    }
  });

  syncHeroForEpisode(activeIndex);

  hero.append(
    h("div", { class: `cinema-hero-grid${showSidePoster ? " has-side-poster" : ""}` },
      h("div", { class: "cinema-copy" },
        titleSlot, epSubhead, metaRow, synopsisEl,
        creditsRow.childNodes.length ? creditsRow : null,
        playBtn ? h("div", { class: "cinema-actions" },
          playBtn,
          wrapTip(watchBtn, watchTip),
          downloadPicker ? null : downloadButton,
          wrapTip(sourceIconBtn, h("span", { class: "cinema-tip", role: "tooltip" }, "打开来源网页")),
          wrapTip(favBtn, favTip))
          : h("div", { class: "online-unavailable" },
            h("p", { class: "muted", role: "status" }, "当前片源暂无可播放剧集。"),
            h("div", { class: "cinema-actions" }, sourceTextLink, wrapTip(favBtn, favTip)))),
      showSidePoster ? h("div", { class: "cinema-poster-slot" }, onlineArt(title, "eager", true, true)) : null),
  );

  /* ---- 演职员圆形头像墙 ---- */
  const castSection = enriched?.cast?.length ? (() => {
    const strip = h("div", { class: "cast-strip" }, enriched.cast.map((member) => {
      const initial = (member.name || "?").slice(0, 1);
      const avatarBox = h("div", { class: "cast-avatar" });
      if (member.avatar) {
        avatarBox.append(h("img", {
          src: member.avatar, alt: "", loading: "lazy", decoding: "async",
          onerror: () => avatarBox.replaceChildren(initial),
        }));
      } else {
        avatarBox.textContent = initial;
      }
      const castParams = new URLSearchParams({
        q: member.name,
        back: location.hash || "#/",
        back_label: title.name,
      });
      return h("a", {
        class: "cast-card", href: `#/search?${castParams}`,
        title: member.role ? `${member.name} · 饰 ${member.role}` : member.name,
      }, avatarBox,
        h("div", { class: "cast-name" }, member.name),
        member.role ? h("div", { class: "cast-role" }, member.role) : null);
    }));
    const prev = h("button", { type: "button", class: "shelf-arrow", "aria-label": "演职员上一组", disabled: true,
      onclick: () => strip.scrollBy({ left: -Math.max(240, strip.clientWidth - 160), behavior: "smooth" }) },
      strokeIcon(ICON_CHEVRON_LEFT));
    const next = h("button", { type: "button", class: "shelf-arrow", "aria-label": "演职员下一组",
      onclick: () => strip.scrollBy({ left: Math.max(240, strip.clientWidth - 160), behavior: "smooth" }) },
      strokeIcon(ICON_CHEVRON_RIGHT));
    const controls = h("div", { class: "shelf-controls" }, prev, next);
    const wrap = h("div", { class: "cast-strip-wrap" }, strip);
    bindHScrollFade(strip, wrap, { controls, previous: prev, next });
    return h("section", { class: "cast-section" },
      h("header", {}, h("h2", {}, "演职员"), controls),
      wrap);
  })() : null;

  if (!episodes.length) {
    replaceRenderedChildren(content, hero, castSection);
    return;
  }

  /* ---- 选集区（16:9 剧照横滑条 + 紧凑网格双模式） ---- */
  const lineStatus = h("p", { class: "muted online-line-status", role: "status", hidden: true });
  const linePicker = title.lines.length > 1 ? h("select", { class: "online-line-select", "aria-label": "播放线路" },
    title.lines.map((line) => h("option", { value: line.id, selected: line.id === title.line_id },
      `${line.name} · ${line.episode_count} 集`))) : null;
  const lineControl = linePicker ? h("label", { class: "online-line-picker" }, `线路 (${title.lines.length})`, glassSelect(linePicker))
    : title.lines.length ? h("span", { class: "muted" }, `线路 ${title.lines[0].name}`) : null;

  const viewToggle = hasEpisodeStills ? h("div", { class: "ep-view-toggle", role: "group", "aria-label": "选集展示模式" },
    h("button", {
      type: "button", "aria-pressed": String(effectiveMode === "stills"),
      onclick: () => { uiState.viewMode = "stills"; renderOnlineEpisodes(content, title, selectLine, enriched, uiState); },
    }, "剧照"),
    h("button", {
      type: "button", "aria-pressed": String(effectiveMode === "grid"),
      onclick: () => { uiState.viewMode = "grid"; renderOnlineEpisodes(content, title, selectLine, enriched, uiState); },
    }, "网格")) : null;

  let episodesBody;
  let filterInput = null;
  let stripControls = null;
  const message = h("p", { class: "muted", role: "status", hidden: true });

  if (effectiveMode === "stills-pending") {
    episodesBody = buildOnlineStillSkeletonStrip(5);
  } else if (effectiveMode === "stills") {
    const cards = episodes.map((item, index) => {
      const st = states[index];
      const art = epArtworkFor(index);
      const frac = episodeProgressFraction(st);
      const isUnwatched = !st.watched && !(st.seconds > 0);
      const imgUrl = art?.still || enriched?.backdrop || title.poster;
      const caption = art?.title && art.title !== title.name ? `${item.episode || `第 ${index + 1} 集`} · ${art.title}` : (item.episode || `第 ${index + 1} 集`);
      const statusEl = st.watched ? h("span", { class: "is-watched" }, "已看")
        : (st.seconds > 0 ? h("span", { class: "is-progress" }, frac > 0 ? `已看 ${Math.round(frac * 100)}%` : `看到 ${clock(st.seconds)}`)
          : h("span", {}, "未看"));
      const mediaBox = h("div", { class: "still-media cinema-shimmer" });
      if (imgUrl) {
        const stillImg = h("img", {
          src: imgUrl, alt: "", loading: index < 6 ? "eager" : "lazy", decoding: "async",
          onload: (e) => {
            e.currentTarget.classList.add("loaded");
            mediaBox.classList.remove("cinema-shimmer");
          },
          onerror: (e) => {
            e.currentTarget.remove();
            mediaBox.classList.remove("cinema-shimmer");
          },
        });
        if (stillImg.complete && stillImg.naturalWidth > 0) {
          stillImg.classList.add("loaded");
          mediaBox.classList.remove("cinema-shimmer");
        }
        mediaBox.append(stillImg);
      } else {
        mediaBox.classList.remove("cinema-shimmer");
      }
      mediaBox.append(
        isUnwatched ? h("span", { class: "unwatched-corner", "aria-hidden": "true" }) : null,
        h("span", { class: "still-play-badge", "aria-hidden": "true" }, svgIcon(ICON_PLAY)),
        frac > 0 ? h("div", { class: "progress" }, h("i", { style: `width:${Math.round(frac * 100)}%` })) : null,
      );
      const card = h("button", {
        type: "button", class: `still-card${index === activeIndex ? " active" : ""}`,
        onmouseenter: () => {
          cards.forEach((c, i) => c.classList.toggle("active", i === index));
          syncHeroForEpisode(index);
        },
        onfocus: () => {
          cards.forEach((c, i) => c.classList.toggle("active", i === index));
          syncHeroForEpisode(index);
        },
        onclick: () => play(index),
      },
        mediaBox,
        h("div", { class: "still-title" }, caption),
        h("div", { class: "still-meta" },
          art?.runtime ? h("span", {}, `${art.runtime} 分钟`) : null,
          art?.runtime ? h("span", {}, "·") : null,
          statusEl));
      return card;
    });
    const strip = h("div", { class: "still-strip" }, ...cards);
    const shift = (dir) => strip.scrollBy({ left: dir * Math.max(292, strip.clientWidth - 200), behavior: "smooth" });
    const prev = h("button", { type: "button", class: "shelf-arrow", "aria-label": "选集上一组", disabled: true, onclick: () => shift(-1) }, strokeIcon(ICON_CHEVRON_LEFT));
    const next = h("button", { type: "button", class: "shelf-arrow", "aria-label": "选集下一组", onclick: () => shift(1) }, strokeIcon(ICON_CHEVRON_RIGHT));
    stripControls = h("div", { class: "shelf-controls" }, prev, next);
    episodesBody = h("div", { class: "still-strip-wrap" }, strip);
    bindHScrollFade(strip, episodesBody, { controls: stripControls, previous: prev, next });
  } else {
    const grid = h("div", { class: "ep-grid" });
    filterInput = episodes.length > 10 ? h("input", {
      type: "search", class: "episode-filter", placeholder: "筛选剧集", "aria-label": "筛选剧集",
    }) : null;
    const buttons = episodes.map((item, index) => {
      const st = states[index];
      const frac = episodeProgressFraction(st);
      const isUnwatched = !st.watched && !(st.seconds > 0);
      const subText = st.watched ? "已看"
        : (st.seconds > 0 ? (frac > 0 ? `已看 ${Math.round(frac * 100)}%` : clock(st.seconds)) : "");
      return h("button", {
        type: "button",
        class: `ep${index === activeIndex ? " current" : ""}${st.watched ? " done" : ""}`,
        onmouseenter: () => syncHeroForEpisode(index),
        onfocus: () => syncHeroForEpisode(index),
        onclick: () => play(index),
      },
        isUnwatched ? h("span", { class: "unwatched-corner", "aria-hidden": "true" }) : null,
        h("span", { class: "ep-name" }, item.episode || "正片"),
        subText ? h("small", {}, subText) : null,
        frac > 0 ? h("div", { class: "progress" }, h("i", { style: `width:${Math.round(frac * 100)}%` })) : null);
    });
    grid.append(...buttons);
    filterInput?.addEventListener("input", () => {
      const term = filterInput.value.trim().toLowerCase();
      let visible = 0;
      buttons.forEach((button, index) => {
        button.hidden = !(episodes[index].episode || "正片").toLowerCase().includes(term);
        if (!button.hidden) visible += 1;
      });
      message.textContent = "没有符合条件的剧集。";
      message.hidden = visible > 0;
    });
    episodesBody = grid;
  }

  linePicker?.addEventListener("change", async () => {
    switchingLine = true;
    linePicker.disabled = true;
    if (playBtn) playBtn.disabled = true;
    if (watchBtn) watchBtn.disabled = true;
    if (downloadButton) downloadButton.disabled = true;
    if (downloadPicker) downloadPicker.disabled = true;
    episodesBody.inert = true;
    lineStatus.textContent = "正在切换线路…";
    lineStatus.hidden = false;
    try {
      await selectLine(linePicker.value, { userSelected: true });
      $(".online-line-select", content)?.focus({ preventScroll: true });
    } catch (error) {
      switchingLine = false;
      linePicker.disabled = false;
      linePicker.value = title.line_id;
      if (playBtn) playBtn.disabled = false;
      if (watchBtn) watchBtn.disabled = false;
      if (downloadButton) downloadButton.disabled = false;
      if (downloadPicker) downloadPicker.disabled = false;
      episodesBody.inert = false;
      lineStatus.textContent = error.message || "切换线路失败，请重试。";
    }
  });

  const episodesSection = h("section", { class: `episodes online-episodes${animateReveal ? " cinema-reveal" : ""}` },
    h("header", {},
      h("h2", {}, "选集"),
      h("span", { class: "muted" }, `共 ${episodes.length} 集`),
      viewToggle,
      lineControl,
      filterInput,
      downloadPicker ? h("div", { class: "online-download-picker" }, glassSelect(downloadPicker), downloadButton) : null,
      stripControls),
    lineStatus, episodesBody, message);

  replaceRenderedChildren(content, hero, episodesSection, castSection);
}

/* ============ 独立观看记录页（#/history） ============ */

async function renderHistory() {
  document.title = "观看记录 · ATP";
  const layout = h("div", { class: "history-layout" }, posterSkeletonGrid(10));
  view.replaceChildren(layout);
  const data = await api("/api/history");
  if (!layout.isConnected) return;
  const items = data.items || [];

  const clearSlot = h("span", { class: "inline-confirm" });
  let revertTimer = 0;

  function renderClearButton(confirming = false) {
    clearTimeout(revertTimer);
    if (!items.length) {
      clearSlot.replaceChildren();
      return;
    }
    if (!confirming) {
      clearSlot.replaceChildren(h("button", {
        type: "button", class: "ghost", onclick: () => renderClearButton(true),
      }, "清空记录"));
      return;
    }
    clearSlot.replaceChildren(
      h("button", {
        type: "button", class: "danger-btn",
        onclick: async (e) => {
          clearTimeout(revertTimer);
          e.currentTarget.disabled = true;
          try {
            await api("/api/history", { method: "DELETE" });
            showToast("已清空全部观看记录");
            route(false);
          } catch (error) {
            showToast(error.message || "清空失败，请重试", true);
            renderClearButton(false);
          }
        },
      }, "确认清空全部"),
      h("button", { type: "button", class: "ghost", onclick: () => renderClearButton(false) }, "取消"));
    revertTimer = setTimeout(() => { if (clearSlot.isConnected) renderClearButton(false); }, 5000);
  }
  renderClearButton(false);

  const head = h("header", { class: "history-head" },
    h("h1", {}, "观看记录"),
    items.length ? h("span", { class: "history-count-pill" }, `最近 ${items.length} 部`) : null,
    h("div", { class: "history-head-actions" }, clearSlot));

  if (!items.length) {
    layout.replaceChildren(head,
      h("div", { class: "empty-state" },
        svgIcon(ICON_HISTORY),
        h("p", {}, "开始播放后，看过的剧集会以海报卡片出现在这里。"),
        h("a", { class: "primary", href: "#/" }, "去首页逛逛")));
    return;
  }

  async function removeItem(item, btn) {
    btn.disabled = true;
    try {
      if (item.kind === "online") {
        await api(`/api/online/history/${encodeURIComponent(item.work_id)}`, { method: "DELETE" });
      } else {
        await api(`/api/titles/${item.title_id}/progress`, { method: "DELETE" });
      }
      showToast(`已移除「${item.name}」的观看记录`);
      route(false);
    } catch (error) {
      btn.disabled = false;
      showToast(error.message || "移除失败，请重试", true);
    }
  }

  const inProgress = items.filter((item) => item.seconds > 0 && !item.finished);
  const inProgressSection = inProgress.length ? (() => {
    const historyRail = h("div", { class: "history-cw-rail" }, inProgress.map((item) => {
      const isOnline = item.kind === "online";
      const onlineRef = isOnline ? { id: item.work_id, name: item.name, poster: item.poster, status: item.label } : null;
      const href = isOnline
        ? onlinePath(onlineRef, { from: "history", line: item.line_id })
        : `#/title/${item.title_id}`;
      const pct = item.duration > 0 ? Math.min(100, Math.max(3, (item.seconds / item.duration) * 100)) : 0;
      const removeBtn = h("button", {
        type: "button", class: "history-remove-btn", "aria-label": `移除 ${item.name} 的记录`, title: "移除记录",
        onclick: (e) => { e.preventDefault(); e.stopPropagation(); removeItem(item, e.currentTarget); },
      }, svgIcon(ICON_CLOSE, "0 0 16 16"));
      const linkEl = h("a", {
        href,
        onclick: isOnline ? null : (e) => { e.preventDefault(); openPlayer(item.episode_id); },
      },
        h("div", { class: "history-cw-media" },
          item.poster ? h("img", { src: item.poster, alt: "", loading: "lazy", onerror: (e) => { e.currentTarget.hidden = true; } }) : null,
          h("span", { class: "cw-kind" }, isOnline ? "在线" : "本地"),
          h("div", { class: "cw-play-badge", "aria-hidden": "true" }, h("span", {}, svgIcon(ICON_PLAY))),
          item.remaining_minutes ? h("span", { class: "history-rem-pill" }, `剩余 ${item.remaining_minutes} 分钟`) : null,
          pct ? h("div", { class: "progress" }, h("i", { style: `width:${pct}%` })) : null),
        h("div", { class: "history-card-title" }, item.name),
        h("div", { class: "history-card-sub" }, `${item.label ? item.label + " · " : ""}继续 ${clock(item.seconds)}`));
      if (isOnline) bindOnlinePrefetch(linkEl, onlineRef, item.line_id || "");
      return h("div", { class: "history-cw-card" }, linkEl, removeBtn);
    }));
    const wrap = h("div", { class: "rail-wrap" }, historyRail);
    bindHScrollFade(historyRail, wrap);
    return h("section", { class: "row" }, h("h2", {}, "正在观看"), wrap);
  })() : null;

  const allSection = h("section", { class: "row" },
    inProgress.length ? h("h2", {}, "全部历史") : null,
    h("div", { class: "history-grid" }, items.map((item) => {
      const isOnline = item.kind === "online";
      const onlineRef = isOnline ? { id: item.work_id, name: item.name, poster: item.poster, status: item.label } : null;
      const href = isOnline
        ? onlinePath(onlineRef, { from: "history", line: item.line_id })
        : `#/title/${item.title_id}`;
      const pct = item.finished ? 100 : (item.duration > 0 && item.seconds > 0 ? Math.min(98, Math.max(3, (item.seconds / item.duration) * 100)) : 0);
      const removeBtn = h("button", {
        type: "button", class: "history-remove-btn", "aria-label": `移除 ${item.name} 的记录`, title: "移除记录",
        onclick: (e) => { e.preventDefault(); e.stopPropagation(); removeItem(item, e.currentTarget); },
      }, svgIcon(ICON_CLOSE, "0 0 16 16"));
      const timeLabel = formatWatchTime(item.updated_at);
      const linkEl = h("a", { href },
        h("div", { class: "history-poster-frame" },
          item.poster ? h("img", { src: item.poster, alt: "", loading: "lazy", onerror: (e) => { e.currentTarget.hidden = true; } }) : null,
          h("div", { class: "history-poster-scrim", "aria-hidden": "true" }),
          h("span", { class: "cw-kind" }, isOnline ? "在线" : "本地"),
          h("span", { class: "history-ep-pill" }, svgIcon(ICON_PLAY), h("span", {}, item.label || (item.finished ? "已看完" : "正片"))),
          pct ? h("div", { class: "progress" }, h("i", { style: `width:${pct}%` })) : null),
        h("div", { class: "history-card-title" }, item.name),
        h("div", { class: "history-card-sub" }, [item.finished ? "已看完" : null, timeLabel].filter(Boolean).join(" · ") || "最近观看"));
      if (isOnline) bindOnlinePrefetch(linkEl, onlineRef, item.line_id || "");
      return h("div", { class: "history-poster-card" }, linkEl, removeBtn);
    })));

  replaceRenderedChildren(layout, head, inProgressSection, allSection);
}

async function renderFavorites() {
  document.title = "我的收藏 · ATP";
  const layout = h("div", { class: "history-layout" }, posterSkeletonGrid(10));
  view.replaceChildren(layout);
  const data = await api("/api/favorites");
  if (!layout.isConnected) return;
  const items = data.items || [];

  const clearSlot = h("span", { class: "inline-confirm" });
  let revertTimer = 0;
  function renderClearButton(confirming = false) {
    clearTimeout(revertTimer);
    if (!items.length) { clearSlot.replaceChildren(); return; }
    if (!confirming) {
      clearSlot.replaceChildren(h("button", {
        type: "button", class: "ghost", onclick: () => renderClearButton(true),
      }, "清空收藏"));
      return;
    }
    clearSlot.replaceChildren(
      h("button", {
        type: "button", class: "danger-btn", onclick: async (e) => {
          clearTimeout(revertTimer);
          e.currentTarget.disabled = true;
          try {
            await api("/api/favorites", { method: "DELETE" });
            for (const item of items) syncFavoriteCache(item.kind, item.kind === "online" ? item.work_id : item.title_id, false);
            showToast("已清空全部收藏。");
            route(false);
          } catch (error) {
            showToast(error.message || "清空失败，请重试", true);
            renderClearButton(false);
          }
        },
      }, "确认清空全部"),
      h("button", { type: "button", class: "ghost", onclick: () => renderClearButton(false) }, "取消"));
    revertTimer = setTimeout(() => { if (clearSlot.isConnected) renderClearButton(false); }, 5000);
  }
  renderClearButton(false);

  const head = h("header", { class: "history-head" },
    h("h1", {}, "我的收藏"),
    items.length ? h("span", { class: "history-count-pill" }, `共 ${items.length} 部`) : null,
    h("div", { class: "history-head-actions" }, clearSlot));

  if (!items.length) {
    layout.replaceChildren(head,
      h("div", { class: "empty-state" },
        svgIcon(ICON_BOOKMARK_GLYPH),
        h("p", {}, "还没有收藏影片，在详情页点击书签图标即可收藏想看的内容。"),
        h("a", { class: "primary", href: "#/" }, "去首页逛逛")));
    return;
  }

  async function removeFavorite(item, btn) {
    btn.disabled = true;
    try {
      const ref = item.kind === "online" ? item.work_id : item.title_id;
      await api(`/api/favorites/${item.kind}/${encodeURIComponent(String(ref))}`, { method: "DELETE" });
      syncFavoriteCache(item.kind, ref, false);
      showToast(`已取消收藏「${item.name}」`);
      route(false);
    } catch (error) {
      btn.disabled = false;
      showToast(error.message || "取消收藏失败，请重试", true);
    }
  }

  const gridSection = h("section", { class: "row" },
    h("div", { class: "history-grid" }, items.map((item) => {
      const isOnline = item.kind === "online";
      const onlineRef = isOnline
        ? { id: item.work_id, name: item.name, poster: item.poster, status: item.status, rating: item.rating }
        : null;
      const href = isOnline
        ? onlinePath(onlineRef, { from: "favorites", line: item.line_id })
        : `#/title/${item.title_id}`;
      const removeBtn = h("button", {
        type: "button", class: "history-remove-btn", "aria-label": `取消收藏 ${item.name}`, title: "取消收藏",
        onclick: (e) => { e.preventDefault(); e.stopPropagation(); removeFavorite(item, e.currentTarget); },
      }, svgIcon(ICON_CLOSE, "0 0 16 16"));
      const subBits = [item.status, formatWatchTime(item.created_at) ? `收藏于 ${formatWatchTime(item.created_at)}` : ""].filter(Boolean);
      const linkEl = h("a", { href },
        h("div", { class: "history-poster-frame" },
          item.poster ? h("img", { src: item.poster, alt: "", loading: "lazy", onerror: (e) => { e.currentTarget.hidden = true; } }) : null,
          h("div", { class: "history-poster-scrim", "aria-hidden": "true" }),
          h("span", { class: "cw-kind" }, isOnline ? "在线" : "本地"),
          Number.isFinite(item.rating) && item.rating > 0
            ? h("span", { class: "history-ep-pill" }, starIcon(), h("span", {}, item.rating.toFixed(1)))
            : null),
        h("div", { class: "history-card-title" }, item.name),
        subBits.length ? h("div", { class: "history-card-sub" }, subBits.join(" · ")) : null);
      if (isOnline) bindOnlinePrefetch(linkEl, onlineRef, item.line_id || "");
      return h("div", { class: "history-poster-card" }, linkEl, removeBtn);
    })));

  replaceRenderedChildren(layout, head, gridSection);
}

async function renderTitle(id) {
  const pageHash = location.hash;
  const d = await titleDetail(id, true);
  if (location.hash !== pageHash) return;
  document.title = `${d.name} · ATP`;
  const bySeason = new Map();
  for (const ep of d.episodes) {
    const key = ep.season || 0;
    if (!bySeason.has(key)) bySeason.set(key, []);
    bySeason.get(key).push(ep);
  }
  const current = d.episodes.find((e) => e.id === d.resume?.episode_id);
  let season = current?.season || [...bySeason.keys()][0];
  const grid = h("div", { class: "ep-grid" });
  const tabs = h("div", { class: "season-tabs" });
  const filter = h("input", { type: "search", class: "episode-filter", placeholder: "筛选剧集", "aria-label": "筛选剧集", hidden: true });
  const filterMsg = h("p", { class: "muted", role: "status", hidden: true });
  const epCount = h("span", { class: "muted" });

  const drawSeason = () => {
    const list = bySeason.get(season) || [];
    epCount.textContent = `${list.length} 集可选`;
    filter.value = "";
    filter.hidden = list.length <= 10;
    filterMsg.hidden = true;
    tabs.replaceChildren(...(bySeason.size > 1 ? [...bySeason.keys()].map((s) =>
      h("button", { type: "button", class: s === season ? "on" : "", onclick: () => { season = s; drawSeason(); } }, s ? `第 ${s} 季` : "其他")) : []));
    const buttons = list.map((ep) => {
      const pct = ep.duration && !ep.finished ? Math.min(100, (ep.seconds / ep.duration) * 100) : 0;
      return h("button", {
        type: "button",
        class: `ep ${ep.id === current?.id ? "current" : ""} ${ep.finished ? "done" : ""}`.trim(),
        title: `${ep.label || d.name}${ep.source ? " · " + ep.source : ""}`,
        onclick: () => openPlayer(ep.id),
      },
        h("span", { class: "ep-name" }, ep.label || "正片"),
        ep.finished ? h("small", {}, "已看完") : (ep.seconds ? h("small", {}, clock(ep.seconds)) : null),
        pct ? h("div", { class: "progress" }, h("i", { style: `width:${pct}%` })) : null);
    });
    grid.replaceChildren(...buttons);
    filter.oninput = () => {
      const term = filter.value.trim().toLowerCase();
      let visible = 0;
      buttons.forEach((button, index) => {
        button.hidden = !(list[index].label || "正片").toLowerCase().includes(term);
        if (!button.hidden) visible += 1;
      });
      filterMsg.textContent = "没有符合条件的剧集。";
      filterMsg.hidden = visible > 0;
    };
  };
  drawSeason();

  const started = d.episodes.some((e) => e.seconds > 0);
  const clearStatus = h("p", { class: "muted", role: "status", hidden: true });
  const clearSlot = h("span", { class: "inline-confirm" });
  let clearRevertTimer = 0;

  function renderClearAction(confirming = false) {
    clearTimeout(clearRevertTimer);
    if (!started) return;
    if (!confirming) {
      clearSlot.replaceChildren(h("button", {
        type: "button", class: "ghost", onclick: () => renderClearAction(true),
      }, "清除进度"));
      return;
    }
    clearSlot.replaceChildren(
      h("button", {
        type: "button", class: "danger-btn", onclick: async (event) => {
          clearTimeout(clearRevertTimer);
          const button = event.currentTarget;
          button.disabled = true;
          try {
            await api(`/api/titles/${d.id}/progress`, { method: "DELETE" });
            showToast("已清除本片观看进度。");
            if (location.hash === pageHash) route();
          } catch (error) {
            clearStatus.textContent = error.message;
            clearStatus.hidden = false;
            renderClearAction(false);
          }
        },
      }, "确认清除进度"),
      h("button", { type: "button", class: "ghost", onclick: () => renderClearAction(false) }, "取消"));
    clearRevertTimer = setTimeout(() => { if (clearSlot.isConnected) renderClearAction(false); }, 5000);
  }
  renderClearAction(false);

  const backLink = makeBackLink(null, "返回");
  const localFavBtn = h("button", {
    type: "button", class: "ghost local-fav-btn",
    "aria-pressed": String(Boolean(d.favorited)),
  });
  function syncLocalFavBtn() {
    const saved = Boolean(d.favorited);
    localFavBtn.setAttribute("aria-pressed", String(saved));
    localFavBtn.replaceChildren(makeIcon(saved ? ICON_BOOKMARK_FILLED : ICON_BOOKMARK), h("span", {}, saved ? "已收藏" : "收藏"));
  }
  syncLocalFavBtn();
  localFavBtn.addEventListener("click", async () => {
    localFavBtn.disabled = true;
    try {
      d.favorited = await toggleFavoriteItem({
        kind: "local",
        title_id: d.id,
        name: d.name,
        poster: d.poster || "",
        status: [d.year, kindName(d.kind)].filter(Boolean).join(" · "),
        rating: d.rating || null,
      }, Boolean(d.favorited));
      syncLocalFavBtn();
      showToast(d.favorited ? "已加入收藏" : "已取消收藏");
    } catch (error) {
      showToast(error.message || "更新收藏失败", true);
    } finally {
      localFavBtn.disabled = false;
    }
  });

  view.replaceChildren(h("article", { class: "local-title-layout" },
    backLink,
    h("section", { class: "detail" },
      h("div", { class: "hero-bg", style: `background-image:url("${d.backdrop || d.poster}")` }),
      h("div", { class: "detail-body" },
        h("img", { src: d.poster, alt: "" }),
        h("div", {},
          h("h1", {}, d.name),
          d.original_name ? h("div", { class: "orig" }, d.original_name) : null,
          h("div", { class: "facts" }, d.rating ? h("span", { class: "rating" }, `评分 ${d.rating.toFixed(1)}`) : null,
            d.year ? h("span", {}, d.year) : null, h("span", {}, kindName(d.kind)),
            d.kind === "series" ? h("span", {}, `${d.episodes.length} 集`) : null),
          h("div", {}, d.genres.map((g) => h("a", {
            class: "tag",
            href: `#/search?${new URLSearchParams({ genre: g, back: location.hash || "#/", back_label: d.name })}`,
          }, g))),
          h("p", { class: "overview" }, d.overview || "暂无简介。可在影片目录放置 tvshow.nfo / movie.nfo 与 poster.jpg 补充资料。"),
          h("div", { class: "cta" },
            d.resume ? h("button", { type: "button", class: "primary", onclick: () => openPlayer(d.resume.episode_id) },
              `${started ? "继续播放" : "立即播放"}${d.resume.label ? " " + d.resume.label : ""}`) : null,
            localFavBtn,
            started ? clearSlot : null),
          clearStatus))),
    d.kind === "series" ? h("section", { class: "episodes" },
      h("header", {}, h("h2", {}, "选集"), epCount, filter),
      tabs, grid, filterMsg) : null));
}

async function renderSources() {
  const list = h("div");
  const msg = h("div", { class: "form-msg", role: "status" });
  const version = h("span", { class: "muted" }, "ATP");
  const update = h("a", { class: "ghost",
    href: "https://github.com/893268818-cloud/ATP-Open/releases/latest", rel: "noopener noreferrer" }, "查看更新");
  api("/api/health").then((status) => {
    if (status.version) version.textContent = `ATP ${status.version}`;
  }).catch(() => {});
  let poll = 0;
  let confirmingRemoveId = null;

  function sourceMessage(text, error = false) {
    msg.className = error ? "form-msg error" : "form-msg";
    msg.textContent = text;
  }

  async function changeSource(button, path, method, success) {
    button.disabled = true;
    try {
      await api(path, { method });
      titleCache.clear();
      confirmingRemoveId = null;
      sourceMessage(success);
      await refresh();
    } catch (error) {
      sourceMessage(error.message, true);
      button.disabled = false;
    }
  }

  async function refresh() {
    const sources = await api("/api/sources");
    list.replaceChildren(...(sources.length ? sources.map((s) => {
      const removing = confirmingRemoveId === s.id;
      const actions = removing
        ? [
          h("button", {
            type: "button", class: "danger-btn",
            onclick: (event) => changeSource(event.currentTarget, `/api/sources/${s.id}`, "DELETE", `已移除「${s.name}」（原文件保留）。`),
          }, "确认移除"),
          h("button", {
            type: "button", class: "ghost",
            onclick: () => { confirmingRemoveId = null; refresh(); },
          }, "取消"),
        ]
        : [
          h("button", {
            type: "button", class: "ghost",
            onclick: (event) => changeSource(event.currentTarget, `/api/sources/${s.id}/scan`, "POST", "已开始重新扫描。"),
          }, "重新扫描"),
          h("button", {
            type: "button", class: "ghost",
            onclick: () => {
              confirmingRemoveId = s.id;
              sourceMessage(`移除「${s.name}」只会从片库移除索引，不会删除任何视频文件。`);
              refresh();
            },
          }, "移除"),
        ];
      return h("div", { class: "source" },
        h("div", {}, h("strong", {}, s.name), h("span", { class: "badge" }, s.kind === "folder" ? "文件夹" : "M3U")),
        h("div", { class: "actions" }, ...actions),
        h("div", {},
          h("span", { class: `status ${s.status}` }, { ready: `已索引 ${s.item_count} 个条目`, scanning: "扫描中…", pending: "等待扫描", error: s.message || "扫描失败" }[s.status]),
          h("div", { class: "path" }, s.path)));
    }) : [h("p", { class: "muted" }, "还没有本地片源，点击上方按钮添加视频文件夹或 M3U 片库。")]));
    clearTimeout(poll);
    if (sources.some((s) => s.status === "scanning" || s.status === "pending") && location.hash.startsWith("#/sources")) {
      poll = setTimeout(() => refresh().catch((error) => sourceMessage(error.message, true)), 800);
    }
  }

  const form = h("div", { class: "add-source" },
    h("button", { type: "button", class: "primary", onclick: () => desktop.send("add-source", { kind: "folder" }) }, "添加视频文件夹…"),
    h("button", { type: "button", class: "ghost", onclick: () => desktop.send("add-source", { kind: "playlist" }) }, "添加 M3U 片库…"));
  window.desktopSourceMessage = (text, error) => {
    sourceMessage(text, error);
    refresh().catch((failure) => sourceMessage(failure.message, true));
  };

  const sep = IS_MAC ? "/" : "\\";
  view.replaceChildren(h("section", { class: "sources" },
    h("h1", {}, "片源管理"),
    h("p", { class: "muted" }, "片源只在本机建立索引，程序不会修改或删除任何视频文件。"),
    form, msg, list, h("div", { class: "add-source" }, version, update),
    h("div", { class: "help" },
      h("h2", {}, "目录命名参考（兼容 Jellyfin / Kodi）"),
      h("p", {}, "剧集：", h("code", {}, `谷雨${sep}Season 1${sep}谷雨 S01E03.mkv`), " 或 ", h("code", {}, `谷雨${sep}第3集.mp4`)),
      h("p", {}, "电影：", h("code", {}, `某电影 (2020)${sep}某电影.mkv`), "，目录里的 ", h("code", {}, "poster.jpg"), "、", h("code", {}, "fanart.jpg"), "、", h("code", {}, "tvshow.nfo / movie.nfo"), " 会自动读取为海报和简介。"),
      h("p", {}, "M3U 列表：支持 ", h("code", {}, "tvg-logo"), "（海报）、", h("code", {}, "group-title"), "（题材，用 / 分隔）、", h("code", {}, "x-year"), "、", h("code", {}, "x-overview"), " 属性。"))));
  await refresh();
}

/* ============ 桌面端桥接 ============ */

const desktop = {
  async send(action, params = {}) {
    if (window.atpMobile) return window.atpMobile.send(action, params);
    if (!window.desktopBridge) {
      showToast("该操作需要在 ATP 桌面程序内使用。", true);
      return;
    }
    const bridge = await window.desktopBridge;
    bridge.send(action, params);
  },
};

function enableDownloads() {
  const downloads = $("#downloads");
  downloads.hidden = false;
  downloads.addEventListener("click", () => desktop.send("downloads"));
}
if (window.desktopBridge) enableDownloads();
else document.addEventListener("atp-desktop-ready", enableDownloads, { once: true });

/** 交给内置 mpv 播放器（支持 MKV / HEVC 等全部格式）。 */
function openPlayer(episodeId) {
  hideHover();
  search.close();
  desktop.send("play", { episode: episodeId });
}

/** 宿主在播放结束、添加片源后调用，刷新当前页面数据。 */
window.desktopRefresh = (selection) => {
  if (selection) {
    const [path, query] = location.hash.split("?");
    if (path === "#/online/" + selection.title_id) {
      const params = new URLSearchParams(query);
      params.set("line", selection.line_id);
      navHistory.replaceHash(path + "?" + params);
    }
  }
  titleCache.clear();
  onlineTitleCache.clear();
  route(false);
};

/* ============ 导航历史与路由 ============ */

const navHistory = {
  cursor: 0,
  max: 0,
  trail: [],
  sync() {
    if (!location.hash) {
      history.replaceState({ ...(history.state || {}), navIdx: 0 }, "", "#/");
    }
    const currentHash = location.hash || "#/";
    const existing = history.state && typeof history.state.navIdx === "number" ? history.state.navIdx : null;
    if (existing != null) {
      this.cursor = existing;
      if (this.cursor > this.max) this.max = this.cursor;
    } else {
      if (this.trail.length === 0) {
        this.cursor = 0;
        this.max = 0;
      } else {
        this.cursor += 1;
        this.max = this.cursor;
      }
      history.replaceState({ ...(history.state || {}), navIdx: this.cursor }, "", location.href);
    }
    this.trail[this.cursor] = currentHash;
    this.trail.length = this.max + 1;
    this.render();
  },
  render() {
    const backBtn = $("#nav-back");
    const fwdBtn = $("#nav-forward");
    if (backBtn) backBtn.disabled = this.cursor <= 0;
    if (fwdBtn) fwdBtn.disabled = this.cursor >= this.max;
  },
  canBack() { return this.cursor > 0; },
  canForward() { return this.cursor < this.max; },
  prevHash() { return this.cursor > 0 ? this.trail[this.cursor - 1] : null; },
  replaceHash(nextHash) {
    history.replaceState(history.state, "", nextHash);
    this.trail[this.cursor] = nextHash;
  },
  back() { if (this.canBack()) history.back(); },
  forward() { if (this.canForward()) history.forward(); },
};

function makeBackLink(href, label) {
  const safeHref = href && href.startsWith("#/") ? href : null;
  return h("a", {
    class: "online-back", href: safeHref || "#/", title: label,
    onclick: (e) => {
      if ((!safeHref || navHistory.prevHash() === safeHref) && navHistory.canBack()) {
        e.preventDefault();
        navHistory.back();
      }
    },
  }, strokeIcon(ICON_ARROW_LEFT), h("span", {}, label));
}

let initialRoute = true;

async function route(moveFocus = !initialRoute) {
  initialRoute = false;
  navHistory.sync();
  const pageHash = location.hash;
  const hash = pageHash.slice(1) || "/";
  const [path, query = ""] = hash.split("?");
  const parts = path.split("/").filter(Boolean);
  const params = new URLSearchParams(query);

  hideHover();
  search.close();
  shelfResize.disconnect();
  activeEnrichController?.abort();
  if (parts[0] !== "online") clearStageBackdrop();
  document.title = "ATP";
  const activeCategory = parts[0] === "browse" ? parts[1] : parts[0] === "online" ? params.get("from") : null;
  document.querySelectorAll("[data-nav]").forEach((a) => {
    const nav = a.dataset.nav;
    const on = (nav === "home" && !parts.length) || nav === activeCategory ||
      (nav === "favorites" && parts[0] === "favorites") ||
      (nav === "history" && parts[0] === "history") ||
      (nav === "sources" && parts[0] === "sources") ||
      (parts[0] === "search" && !params.get("q") &&
        ((nav === "movies" && params.get("kind") === "movie") ||
         (nav === "series" && params.get("kind") === "series") ||
         (nav === "anime" && params.get("kind") === "anime")));
    a.classList.toggle("active", on);
    if (on) a.setAttribute("aria-current", "page");
    else a.removeAttribute("aria-current");
  });
  if (parts[0] !== "search") {
    search.input.value = "";
    search.syncClear();
  }
  scrollTo(0, 0);
  try {
    if (!parts.length) await renderHome();
    else if (parts[0] === "browse" && Object.hasOwn(browseCategories, parts[1])) await renderBrowse(parts[1], params);
    else if (parts[0] === "search") await renderSearch(params);
    else if (parts[0] === "favorites") await renderFavorites();
    else if (parts[0] === "history") await renderHistory();
    else if (parts[0] === "title") await renderTitle(Number(parts[1]));
    else if (parts[0] === "online") await renderOnlineTitle(Number(parts[1]), params);
    else if (parts[0] === "sources") {
      if (window.atpMobile) window.atpMobile.sources(view);
      else await renderSources();
    }
    else location.hash = "#/";
    if (moveFocus && location.hash === pageHash && !document.activeElement?.closest("#search")) {
      view.focus({ preventScroll: true });
    }
  } catch (e) {
    if (location.hash !== pageHash) return;
    view.replaceChildren(h("div", { class: "empty" }, e.message || "加载失败",
      h("p", {}, h("button", { type: "button", class: "ghost", onclick: () => route() }, "重试"))));
  }
}

function initTopbarChrome() {
  const topbar = $(".topbar");
  if (!topbar) return;
  const interactive = "a, button, input, select, textarea, label, .search, .suggest";
  topbar.addEventListener("mousedown", (e) => {
    if (e.button !== 0 || e.detail !== 1) return;
    if (e.target.closest(interactive)) return;
    desktop.send("window-drag");
  });
  topbar.addEventListener("dblclick", (e) => {
    if (e.target.closest(interactive)) return;
    desktop.send("window-zoom");
  });
  const syncScroll = () => document.body.classList.toggle("is-scrolled", window.scrollY > 12);
  addEventListener("scroll", syncScroll, { passive: true });
  syncScroll();

  const backBtn = $("#nav-back");
  const fwdBtn = $("#nav-forward");
  if (backBtn) {
    backBtn.title = IS_MAC ? "后退 (⌘[)" : "后退 (Alt+←)";
    backBtn.addEventListener("click", () => navHistory.back());
  }
  if (fwdBtn) {
    fwdBtn.title = IS_MAC ? "前进 (⌘])" : "前进 (Alt+→)";
    fwdBtn.addEventListener("click", () => navHistory.forward());
  }
  document.addEventListener("keydown", (e) => {
    const typing = /INPUT|TEXTAREA|SELECT/.test(document.activeElement?.tagName);
    if (e.metaKey && !e.ctrlKey && !e.altKey) {
      if (e.key === "[" || e.code === "BracketLeft") {
        e.preventDefault();
        navHistory.back();
      } else if (e.key === "]" || e.code === "BracketRight") {
        e.preventDefault();
        navHistory.forward();
      }
    } else if (!IS_MAC && e.altKey && !e.ctrlKey && !e.metaKey && !typing) {
      if (e.key === "ArrowLeft") { e.preventDefault(); navHistory.back(); }
      else if (e.key === "ArrowRight") { e.preventDefault(); navHistory.forward(); }
    }
  });
  document.addEventListener("mouseup", (e) => {
    if (e.button === 3) { e.preventDefault(); navHistory.back(); }
    else if (e.button === 4) { e.preventDefault(); navHistory.forward(); }
  });

  /* 液态玻璃交互光斑随指针微动（Apple Liquid Glass 镜面追光） */
  const glassSel = ".primary, .ghost, .danger-btn, .play-primary-btn, .watch-toggle-btn, .fav-toggle-btn, .online-back, .spotlight-pick, .shelf-arrow, .ep, .lg-select, .nav a, .icon-link";
  document.addEventListener("pointermove", (e) => {
    const el = e.target?.closest?.(glassSel);
    if (!el) return;
    const rect = el.getBoundingClientRect();
    if (!rect.width || !rect.height) return;
    el.style.setProperty("--gx", `${(((e.clientX - rect.left) / rect.width) * 100).toFixed(1)}%`);
    el.style.setProperty("--gy", `${(((e.clientY - rect.top) / rect.height) * 100).toFixed(1)}%`);
  }, { passive: true });
}

initTopbarChrome();
search.init();
addEventListener("hashchange", () => route(true));
route(false);
