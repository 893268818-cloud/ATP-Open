"use strict";

/* ============ 基础工具 ============ */

const $ = (sel, root = document) => root.querySelector(sel);
const view = $("#view");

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
  if (fresh || !titleCache.has(id)) titleCache.set(id, api(`/api/titles/${id}`));
  try { return await titleCache.get(id); } catch (e) { titleCache.delete(id); throw e; }
}

/* ============ 卡片与悬停预览 ============ */

function ratingBadge(rating, label = "评分") {
  if (!Number.isFinite(rating) || rating <= 0) return null;
  const score = rating.toFixed(1);
  return h("span", { class: "corner rating", role: "img", "aria-label": `${label} ${score} 分`, title: `${label} ${score} 分` }, score);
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

function hideHover() {
  hover.hls?.destroy(); hover.hls = null; hover.owner = null;
  hover.card.hidden = true; hover.card.replaceChildren();
}

async function showHover(el, item) {
  if (!el.isConnected) return;
  hideHover();
  hover.owner = el;
  const video = h("video", { muted: true, playsInline: true, loop: true });
  const card = hover.card;
  const play = h("button", { class: "primary", onclick: () => detail && openPlayer(detail.resume.episode_id) }, "▶ 播放");
  let detail = null;
  card.replaceChildren(
    h("div", { class: "media" }, h("img", { src: item.poster, alt: "" }), video),
    h("div", { class: "body" },
      h("h3", {}, item.name),
      h("div", { class: "muted" }, [item.year, kindName(item.kind), item.genres?.slice(0, 3).join(" / ")].filter(Boolean).join(" · ")),
      h("p", {}, item.overview || "暂无简介"),
      h("div", { class: "actions" }, play,
        h("a", { class: "ghost", href: `#/title/${item.id}` }, "详情"))));
  const rect = el.getBoundingClientRect();
  const left = Math.min(Math.max(8, rect.left + rect.width / 2 - 160), innerWidth - 328);
  const top = Math.min(Math.max(68, rect.top - 30), innerHeight - 380);
  Object.assign(card.style, { left: `${left}px`, top: `${top}px` });
  card.hidden = false;
  try {
    detail = await titleDetail(item.id);
    if (hover.owner !== el || !detail.resume) return;
    if (detail.resume.label) play.textContent = `▶ ${detail.episodes.some((e) => e.seconds) ? "继续" : "播放"} ${detail.resume.label}`;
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

/* ============ 搜索框：边输边搜 + 预览 ============ */

const RECENT_KEY = "hls.recent-searches";
const recent = {
  list: () => JSON.parse(localStorage.getItem(RECENT_KEY) || "[]"),
  add(q) {
    q = q.trim(); if (!q) return;
    localStorage.setItem(RECENT_KEY, JSON.stringify([q, ...recent.list().filter((x) => x !== q)].slice(0, 8)));
  },
  clear: () => localStorage.removeItem(RECENT_KEY),
};

const browseCategories = { movies: "电影", series: "电视剧", anime: "动漫", variety: "综艺·纪录", shorts: "短剧" };

function onlinePath(item, { q, from, back, resume } = {}) {
  const params = new URLSearchParams({ name: item.name });
  if (q) params.set("q", q);
  if (from) params.set("from", from);
  if (back) params.set("back", back);
  if (resume) params.set("resume", "true");
  return `#/online/${item.id}?${params}`;
}

function onlineArt(item, loading = "eager", showRating = true) {
  const badge = showRating ? ratingBadge(item.rating, "豆瓣评分（片源提供）") : null;
  return h("span", { class: "online-art", "aria-hidden": badge ? null : "true" }, item.poster ? h("img", {
    src: item.poster, alt: "", loading, decoding: "async", onerror: (e) => { e.currentTarget.hidden = true; },
  }) : null, badge);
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
  input: $("#q"), box: $("#suggest"), list: $("#suggest-list"), preview: $("#suggest-preview"),
  options: [], active: -1, keyboardChoice: false, controller: null, timer: 0, onlineTimer: 0, lastQuery: null,

  init() {
    const { input } = this;
    const mac = navigator.platform.startsWith("Mac");
    $("#search-shortcut").textContent = mac ? "⌘ K" : "Ctrl K";
    input.setAttribute("aria-keyshortcuts", mac ? "Meta+K /" : "Control+K /");
    const inputChanged = (event) => {
      this.close();
      if (!event.isComposing) this.timer = setTimeout(() => this.fetch(), 120);
    };
    input.addEventListener("input", inputChanged);
    input.addEventListener("compositionend", inputChanged);
    input.addEventListener("focus", () => this.fetch(true));
    input.addEventListener("keydown", (e) => this.key(e));
    document.addEventListener("mousedown", (e) => { if (!$("#search").contains(e.target)) this.close(); });
    document.addEventListener("keydown", (e) => {
      const typing = /INPUT|TEXTAREA|SELECT/.test(document.activeElement?.tagName);
      if ((e.key === "/" && !typing) || (e.key === "k" && (e.ctrlKey || e.metaKey))) {
        e.preventDefault(); input.focus(); input.select();
      }
    });
  },

  async fetch(force = false) {
    const q = this.input.value.trim();
    if (!force && q === this.lastQuery) return;
    this.lastQuery = q;
    clearTimeout(this.onlineTimer);
    this.controller?.abort(); // 只保留最新一次请求，旧响应直接丢弃
    const controller = new AbortController();
    this.controller = controller;
    const { signal } = controller;
    const keywordText = q.replace(/[\s,，、;；/／]+/gu, "");
    const data = { items: [], localPending: true, onlinePending: keywordText.length >= 2 || /\p{Script=Han}/u.test(keywordText) };
    if (q) this.render(q, data);
    if (data.onlinePending) {
      this.onlineTimer = setTimeout(() => this.fetchOnline(q, data, signal), 300);
    }
    try {
      const local = await api(`/api/search/suggest?${new URLSearchParams({ q, limit: 5 })}`, { signal });
      Object.assign(data, local);
    } catch (e) {
      data.localError = e.message;
    }
    data.localPending = false;
    if (!signal.aborted) this.render(q, data);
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
          h("button", { onclick: () => { recent.clear(); this.fetch(true); } }, "清除")));
        recents.forEach((t) => rows.push(this.termOption(t, "🕘")));
      }
      if (data.popular?.length) {
        rows.push(h("div", { class: "suggest-section" }, "热门搜索"));
        data.popular.forEach((t) => rows.push(this.termOption(t, "🔥")));
      }
      if (!rows.length) rows.push(h("div", { class: "suggest-empty" }, "输入部分片名、演员或题材。多个关键词可用空格分开。"));
    } else {
      if (data.items.length) {
        rows.push(h("div", { class: "suggest-section" }, "本地片库"));
        data.items.forEach((item) => rows.push(this.titleOption(item, q)));
      }
      if (data.online?.length) {
        rows.push(h("div", { class: "suggest-section" }, "在线片源"));
        data.online.forEach((item) => rows.push(this.onlineOption(item, q)));
      }
      if (data.localError) rows.push(h("div", { class: "suggest-section" }, "本地候选暂时无法读取"));
      if (data.onlinePending || data.localPending) {
        rows.push(h("div", { class: "suggest-section", role: "status" },
          data.onlinePending ? "正在查询在线候选…" : "正在查找本地候选…"));
      } else if (data.onlineError) {
        rows.push(h("div", { class: "suggest-section" }, data.onlineError));
      } else if (!data.items.length && !data.online?.length && !data.localError) {
        rows.push(h("div", { class: "suggest-empty" }, `没有找到「${q}」。`,
          data.suggestion ? h("span", {}, " 你要找的是 ",
            this.register(h("button", { type: "button", class: "suggest-correction",
              onclick: () => this.setQuery(data.suggestion) }, data.suggestion),
            { key: "correction", correction: data.suggestion }), "？") : null));
      }
      rows.push(this.register(h("button", { class: "suggest-all", onclick: () => this.submit() },
        "查看全部搜索结果 →"), { key: "all-results" }));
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

  termOption(term, icon) {
    return this.register(h("div", { class: "suggest-term", onclick: () => this.setQuery(term, true) },
      h("span", {}, icon), term), { term, key: "term:" + term });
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
      item.jump ? h("span", { class: "chip-jump" }, `▶ ${item.jump.label}`) : null);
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
      h("div", { class: "online-preview-head" }, onlineArt(item, "eager", false),
        h("div", {}, h("h4", {}, item.name),
          h("div", { class: "muted" }, [item.category, ...item.tags.slice(0, 2)].filter(Boolean).join(" · ")))),
      item.overview ? h("p", {}, item.overview) : null,
      item.cast ? h("div", { class: "online-preview-cast muted" }, "主演 ", item.cast.replaceAll(",", "、")) : null));
  },

  /** 右侧预览：海报、简介、类型；异步补充「继续观看」信息。 */
  async showPreview(item) {
    const resume = h("div");
    this.preview.replaceChildren(
      h("img", { src: item.poster, alt: "" }),
      h("h4", {}, item.name),
      h("div", { class: "muted" }, [item.year, kindName(item.kind), item.rating ? `★ ${item.rating.toFixed(1)}` : null].filter(Boolean).join(" · ")),
      h("div", { class: "tags" }, item.genres.map((g) => h("span", { class: "tag" }, g))),
      h("p", {}, item.overview || "暂无简介"),
      resume);
    try {
      const detail = await titleDetail(item.id);
      const watched = detail.episodes.find((e) => e.id === detail.resume?.episode_id && e.seconds > 0);
      if (watched && this.options[this.active]?.item === item) {
        resume.replaceChildren(h("p", { style: "color:var(--accent)" }, `上次看到 ${watched.label || ""} ${clock(watched.seconds)}`));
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
    recent.add(q);
    this.close();
    this.input.blur();
    if (onlineTitle) location.hash = onlinePath(item, { q });
    else if (item.jump) openPlayer(item.jump.episode_id);
    else location.hash = `#/title/${item.id}`;
  },

  setQuery(q, submit = false) {
    this.input.value = q;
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
  const watching = h("div", { class: "home-watching" });
  const featured = h("div", { class: "discover-home" });
  const library = h("div", { class: "home-library" });
  view.replaceChildren(h("div", { class: "discover-layout" }, watching, featured, library));
  await Promise.all([loadRecommendations(featured, "home", homeRecommendations), renderHomeLibrary(library, watching)]);
}

async function renderHomeLibrary(container, watching) {
  const data = await api("/api/home").catch(() => null);
  if (!container.isConnected) return;
  const blocks = [];
  const recentPlayback = [...(data?.continue || []), ...(data?.online_continue || [])]
    .sort((a, b) => b.updated_at - a.updated_at).slice(0, 12);
  if (recentPlayback.length) watching.replaceChildren(
    h("section", { class: "row" }, h("h2", {}, "继续观看"),
      h("div", { class: "rail cw" }, recentPlayback.map(continueCard))));
  if (data?.recent.length) blocks.push(rail("本地片库 · 最近添加", data.recent, "#/search?sort=added"));
  for (const g of data?.genres || []) blocks.push(rail(g.genre, g.items, `#/search?genre=${encodeURIComponent(g.genre)}`));
  const terms = recent.list();
  if (terms.length) blocks.push(h("section", { class: "row" }, h("h2", {}, "最近搜索"),
    h("div", { class: "online-list" }, terms.map((term) => h("button", {
      class: "ghost", onclick: () => search.setQuery(term, true),
    }, term)))));
  container.replaceChildren(...blocks);
}

function continueCard(item) {
  const online = item.episode_id == null;
  return h("a", {
    class: "card", href: online ? onlinePath({ id: item.title_id, name: item.name }, { from: "home", resume: true })
      : `#/title/${item.title_id}`,
    onclick: online ? null : (event) => { event.preventDefault(); openPlayer(item.episode_id); },
  },
  h("div", { class: "poster" },
    item.poster ? h("img", { src: item.poster, alt: "", loading: "lazy" }) : null,
    item.duration && !item.finished ? h("div", { class: "progress" },
      h("i", { style: `width:${Math.min(100, item.seconds / item.duration * 100)}%` })) : null),
  h("div", { class: "label" }, item.name),
  h("div", { class: "sub" }, [item.label, item.finished ? "已看完" : `看到 ${clock(item.seconds)}`].filter(Boolean).join(" · ")));
}

async function loadRecommendations(container, category, render) {
  const path = `/api/online/recommendations/${category}`;
  let finished = false;
  container.replaceChildren(h("div", { class: "discover-loading skeleton", role: "status" }, "正在加载推荐…"));
  const retry = () => loadRecommendations(container, category, render);
  const notice = (message, canRetry) => h("p", { class: "muted", role: "status" }, message,
    canRetry ? h("button", { class: "ghost", onclick: retry }, "重试") : null);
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
      h("button", { class: "ghost", onclick: retry }, "重试"),
      h("button", { class: "ghost", onclick: () => search.input.focus() }, "搜索片名")));
  } finally {
    finished = true;
  }
}

function homeRecommendations(shelves) {
  const filmShelf = shelves.find((shelf) => shelf.category === "movies");
  const spotlight = filmShelf?.items.slice(0, 3) || [];
  const features = spotlight.length ? [movieSpotlight(spotlight)] : [h("h1", { class: "discover-title" }, "推荐")];
  return [...features, ...shelves.flatMap((shelf) => {
    const items = shelf === filmShelf ? shelf.items.slice(spotlight.length) : shelf.items;
    return items.length ? [recommendationShelf(shelf.title, items, "home", shelf.category)] : [];
  })];
}

function movieSpotlight(items) {
  let selected = -1;
  let request;
  const stage = h("div", { class: "spotlight-stage" });
  const picks = items.map((item, index) => h("button", {
    class: "spotlight-pick", "aria-pressed": "false", onclick: () => select(index),
  }, onlineArt(item, "eager", false), h("span", {}, item.name)));

  function select(index) {
    if (selected === index) return;
    selected = index;
    request?.abort();
    request = new AbortController();
    const { signal } = request;
    const item = items[index];
    const synopsis = h("p", { class: "spotlight-synopsis", hidden: !item.overview }, item.overview);
    picks.forEach((pick, i) => pick.setAttribute("aria-pressed", String(i === index)));
    stage.replaceChildren(
      h("div", { class: "spotlight-copy" }, h("p", { class: "spotlight-label" }, "电影推荐"),
        h("h1", {}, item.name), item.status ? h("span", { class: "spotlight-status" }, item.status) : null,
        synopsis,
        h("div", { class: "spotlight-actions" },
          h("a", { class: "primary", href: onlinePath(item, { from: "home" }) }, "查看详情"),
          h("a", { class: "ghost", href: "#/browse/movies" }, "更多电影"))),
      h("a", { class: "spotlight-cover", href: onlinePath(item, { from: "home" }), "aria-label": `查看${item.name}详情` }, onlineArt(item)));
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
  return h("section", { class: "movie-spotlight" }, stage,
    picks.length > 1 ? h("div", { class: "spotlight-picks", "aria-label": "切换推荐电影" }, picks) : null);
}

const shelfScrollControls = new WeakMap();
const shelfResize = new ResizeObserver((entries) => {
  for (const { target } of entries) shelfScrollControls.get(target)?.();
});

function onlinePosterCard(item, from, back) {
  return h("a", { class: "recommendation-card", href: onlinePath(item, { from, back }), title: item.name },
    onlineArt(item, "lazy"), h("div", { class: "recommendation-name" }, item.name),
    item.status ? h("div", { class: "recommendation-status muted" }, item.status) : null);
}

function recommendationShelf(label, items, from, category) {
  const posters = h("div", { class: "recommendation-list", "aria-label": label },
    items.map((item) => onlinePosterCard(item, from)));
  const shift = (direction) => posters.scrollBy({ left: direction * Math.max(160, posters.clientWidth - 160), behavior: "smooth" });
  const previous = h("button", { class: "shelf-arrow", "aria-label": `${label}上一组`, disabled: true,
    onclick: () => shift(-1) }, "‹");
  const next = h("button", { class: "shelf-arrow", "aria-label": `${label}下一组`, onclick: () => shift(1) }, "›");
  const controls = h("div", { class: "shelf-controls" }, previous, next);
  function syncControls() {
    const overflow = posters.scrollWidth - posters.clientWidth;
    controls.hidden = overflow < 2;
    previous.disabled = posters.scrollLeft < 2;
    next.disabled = posters.scrollLeft >= overflow - 2;
  }
  posters.addEventListener("scroll", syncControls, { passive: true });
  shelfScrollControls.set(posters, syncControls);
  shelfResize.observe(posters);
  return h("section", { class: "recommendation-shelf" },
    h("header", { class: "shelf-heading" }, h("h2", {}, label),
      category ? h("a", { href: `#/browse/${category}` }, `更多${browseCategories[category]} ›`) : null, controls), posters);
}

const browseFilterNames = { region: "国家/地区", genre: "类型", year: "年份" };
const browseFilterOptions = new Map();

async function renderBrowse(category, params) {
  const label = browseCategories[category];
  document.title = `${label} · ATP`;
  const base = `#/browse/${category}`;
  const requestedHash = location.hash;
  const state = Object.fromEntries(Object.keys(browseFilterNames).map((key) => [key, params.get(key) || ""]));
  const page = Math.min(10000, Math.max(1, Math.floor(Number(params.get("page"))) || 1));
  const filtered = Object.values(state).some(Boolean);
  const library = params.get("library") === "1" || filtered || page > 1;
  const libraryLink = (patch = {}) => {
    const query = new URLSearchParams(Object.entries({ library: "1", ...state, ...patch }).filter(([, value]) => value));
    return `${base}?${query}`;
  };
  const sections = h("div", { class: "browse-content" });
  const links = h("nav", { class: "browse-shelf-links", "aria-label": `${label}推荐分组`, hidden: true });
  const pendingOptions = browseFilterOptions.get(category);
  const activeFilter = document.activeElement?.closest(`[data-browse-category="${category}"] select`)?.name;
  const controls = Object.keys(browseFilterNames).map((key) => h("select", {
    name: key, disabled: true, onchange: (event) => { location.hash = libraryLink({ [key]: event.target.value }); },
  }, h("option", {}, state[key] || "全部")));
  const filters = h("section", { class: "browse-filters", "aria-label": "在线片库筛选" },
    Object.values(browseFilterNames).map((name, index) => h("label", {}, h("span", {}, name), controls[index])),
    h("button", { class: "ghost", disabled: !filtered, onclick: () => { location.hash = `${base}?library=1`; } }, "清空筛选"));
  const localKind = { movies: "movie", series: "series" }[category];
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
      control.replaceChildren(h("option", { value: "" }, choices.length || current ? "全部" : "片源未提供"),
        ...choices.map(([value, text]) => h("option", { value }, text)),
        current && !choices.some(([value]) => value === current) ? h("option", { value: current }, `${current}（不可用）`) : null);
      control.value = current;
      control.disabled = !choices.length && !current;
    }
  }
  if (pendingOptions) {
    showFilters(pendingOptions);
    controls.find((control) => control.name === activeFilter)?.focus({ preventScroll: true });
  }

  if (library) {
    sections.replaceChildren(h("div", { class: "discover-loading skeleton", role: "status" }, "正在加载影片库…"));
  } else {
    loadRecommendations(sections, category, (shelves) => {
      const groups = shelves.map((shelf) => recommendationShelf(shelf.title, shelf.items, category));
      links.replaceChildren(...shelves.map((shelf, index) => h("button", { class: "ghost",
        onclick: () => groups[index].scrollIntoView({ behavior: "smooth", block: "start" }),
      }, shelf.title)));
      links.hidden = false;
      return groups;
    });
  }

  try {
    const query = new URLSearchParams(Object.entries({ ...state, page }).filter(([, value]) => value));
    const data = await api(`/api/online/catalog/${category}?${query}`);
    if (!sections.isConnected || location.hash !== requestedHash) return;
    browseFilterOptions.set(category, data.filters);
    showFilters(data.filters);
    if (!library) return;
    const back = libraryLink(page > 1 ? { page } : {});
    sections.replaceChildren(
      data.items.length ? h("div", { class: "grid browse-grid" }, data.items.map((item) => onlinePosterCard(item, category, back))) :
        h("p", { class: "empty", role: "status" }, "没有符合条件的影片，可调整筛选条件。"),
      data.has_previous || data.has_next ? h("nav", { class: "search-pages", "aria-label": "影片库分页" },
        data.has_previous ? h("a", { class: "ghost", href: libraryLink(page > 2 ? { page: page - 1 } : {}) }, "上一页") : null,
        h("span", { class: "muted" }, `第 ${page} 页`),
        data.has_next && page < 10000 ? h("a", { class: "ghost", href: libraryLink({ page: page + 1 }) }, "下一页") : null) : null);
  } catch (error) {
    if (!sections.isConnected || location.hash !== requestedHash) return;
    const message = h("div", { class: library ? "discover-unavailable" : "browse-filter-error muted", role: "status" },
      h("span", {}, error.message || "在线片库暂时无法加载。"), h("button", { class: "ghost", onclick: route }, "重试"));
    if (library) sections.replaceChildren(message);
    else filters.after(message);
  }
}

function rail(title, items, more) {
  return h("section", { class: "row" },
    h("h2", {}, title, more ? h("a", { href: more }, "全部 ›") : null),
    h("div", { class: "rail" }, items.map((i) => posterCard(i))));
}

async function renderSearch(params) {
  const q = params.get("q") || "";
  search.input.value = q;
  const state = Object.fromEntries(["q", "kind", "genre", "year", "sort"].map((k) => [k, params.get(k) || ""]));
  if (!Object.hasOwn(SEARCH_KINDS, state.kind)) state.kind = "";
  const page = Math.min(1000, Math.max(1, Math.floor(Number(params.get("page"))) || 1));
  const title = q ? `「${q}」的搜索结果` : state.kind ? `全部${SEARCH_KINDS[state.kind]}` : state.genre || "全部影片";
  const content = h("div");
  view.replaceChildren(content);

  const link = (patch) => {
    const next = new URLSearchParams(Object.entries({ ...state, ...patch }).filter(([, v]) => v));
    if (next.get("page") === "1") next.delete("page");
    return `#/search?${next}`;
  };

  const head = h("div", { class: "results-head" }, h("h1", {}, title));
  content.append(head, h("p", { class: "muted", role: "status" }, "正在搜索…"));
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
      location.replace(link({ page: lastPage }));
      return;
    }

    head.replaceChildren(h("h1", {}, title), h("span", { class: "muted" }, `${pending || data.online_error ? "本地" : "共"} ${data.total} 部`),
      window.atpMobile ? null : h("select", { "aria-label": "本地结果排序", onchange: (e) => (location.hash = link({ sort: e.target.value })) },
        [["relevance", "按相关度"], ["added", "最近添加"], ["year", "按年份"], ["rating", "按评分"], ["name", "按名称"]]
          .map(([v, t]) => h("option", { value: v, selected: (state.sort || "relevance") === v }, t))));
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
    const suggestion = !data.total && data.suggestion ? h("p", { class: "didyoumean" }, "你要找的是 ",
      h("a", { href: link({ q: data.suggestion }) }, data.suggestion), " 吗？") : null;
    content.replaceChildren(head, filters,
      pending ? h("p", { class: "muted online-search-pending", role: "status" }, "正在搜索在线片源…") :
        data.online_items?.length || data.online_error ? onlineSearchResults(data, q, link({ page })) : null,
      suggestion,
      data.items.length ? grid : null,
      !pending && !data.total && !data.online_error ? h("div", { class: "empty" }, "没有符合条件的影片") : null,
      !pending && lastPage > 1 ? searchPagination(page, lastPage, link) : null);
  }
}

function onlineSearchResults(data, q, back) {
  return h("section", { class: "row online-results" }, h("h2", {}, "在线片源"),
    data.online_error ? h("div", { class: "muted", role: "status" }, data.online_error, " ",
      h("button", { class: "ghost", onclick: route }, "重试")) :
      h("ul", { class: "online-list" }, data.online_items.map((item) => h("li", {},
        h("a", { class: "online-result", href: onlinePath(item, { q, back }) }, onlineArt(item, "lazy"),
          h("div", { class: "online-result-copy" }, h("h3", {}, keywordHighlight(item.name, q),
            MATCH_NAMES[item.matched] ? h("span", { class: "badge" }, MATCH_NAMES[item.matched]) : null),
            h("div", { class: "muted" }, [item.category, ...item.tags.slice(0, 4)].filter(Boolean).join(" · ")),
            item.overview ? h("p", {}, item.overview) : null))))));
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

async function renderOnlineTitle(id, params) {
  const name = params.get("name") || "";
  const q = params.get("q") || name;
  const from = params.get("from");
  const returnPath = params.get("back");
  const fromCategory = Object.hasOwn(browseCategories, from);
  const back = from === "home" ? ["返回首页", "#/"] : fromCategory ?
    [`返回${browseCategories[from]}`, returnPath?.startsWith(`#/browse/${from}?`) ? returnPath : `#/browse/${from}`] :
    ["返回搜索", returnPath?.startsWith("#/search?") ? returnPath : `#/search?${new URLSearchParams({ q })}`];
  const content = h("div", {}, h("div", { class: "online-detail-loading", role: "status" }, "正在加载剧集详情…"));
  view.replaceChildren(h("article", { class: "online-title" },
    h("a", { class: "online-back", href: back[1] }, `← ${back[0]}`), content));
  document.title = `${name} · ATP`;
  let manual = Boolean(params.get("line"));
  async function selectLine(line = "", resume = false, userSelected = false) {
    const query = new URLSearchParams({ name, playback: "true" });
    if (line) query.set("line", line);
    if (resume) query.set("resume", "true");
    const title = await api(`/api/online/titles/${id}?${query}`);
    if (!content.isConnected) return;
    if (userSelected) manual = true;
    if (line || resume) {
      params.delete("resume");
      if (title.line_id) params.set("line", title.line_id);
      else params.delete("line");
      history.replaceState(null, "", `#/online/${id}?${params}`);
    }
    document.title = `${title.name} · ATP`;
    renderOnlineEpisodes(content, title, selectLine, manual);
    if (resume && title.resume_index != null) {
      desktop.send("play-online", { ref: title.playback_ref, line: title.line_id, index: title.resume_index });
    }
  }
  try {
    await selectLine(params.get("line") || "", params.get("resume") === "true");
  } catch (error) {
    if (content.isConnected) content.replaceChildren(error.message, " ", h("button", { class: "ghost", onclick: route }, "重试"));
  }
}

function renderOnlineEpisodes(content, title, selectLine, manual = false) {
  const { episodes, positions } = title;
  const resumeIndex = positions.findLastIndex((seconds) => seconds > 0);
  const startIndex = Math.max(resumeIndex, 0);
  let switchingLine = false;
  const play = (index) => {
    if (!switchingLine) desktop.send("play-online", { ref: title.playback_ref, line: title.line_id, index, manual });
  };
  const playButton = episodes.length ? h("button", { class: "primary", onclick: () => play(startIndex) },
    `▶ ${resumeIndex >= 0 ? "继续播放" : "播放"}${episodes[startIndex].episode ? ` ${episodes[startIndex].episode}` : ""}`) : null;
  const canDownload = episodes.length && window.desktopBridge;
  const downloadPicker = canDownload && episodes.length > 1 ? h("select", {
    "aria-label": "要下载的剧集",
  }, episodes.map((item, index) => h("option", {
    value: String(index), selected: index === startIndex,
  }, item.episode || "正片"))) : null;
  const downloadButton = canDownload ? h("button", { class: "ghost", onclick: () => {
    const index = downloadPicker ? Number(downloadPicker.value) : startIndex;
    desktop.send("download-online", { ref: title.playback_ref, line: title.line_id, index });
  } }, downloadPicker ? "下载所选集" : `下载 ${episodes[startIndex].episode || "正片"}`) : null;
  const sourceLink = h("a", { class: "ghost", href: title.source_url, rel: "noopener noreferrer" }, "打开来源网页");
  const credits = [["导演", title.director], ["主演", title.cast], ["首映", title.release]];
  const hero = h("section", { class: "online-detail-card" }, onlineArt(title),
    h("div", { class: "online-detail-copy" },
      h("h1", {}, title.name),
      h("div", { class: "online-detail-tags" }, [title.status, ...title.tags].filter(Boolean)
        .map((tag) => h("span", { class: "tag" }, tag))),
      title.overview ? h("div", { class: "online-synopsis" }, h("h2", {}, "剧情简介"), h("p", {}, title.overview)) : null,
      h("dl", { class: "online-credits" }, credits.filter(([, value]) => value && value !== "未知").flatMap(([label, value]) =>
        [h("dt", {}, label), h("dd", {}, value)])),
      playButton ? h("div", { class: "online-detail-actions" }, playButton, downloadPicker ? null : downloadButton, sourceLink) :
        h("div", { class: "online-unavailable" }, h("p", { class: "muted", role: "status" }, "当前片源暂无可播放剧集。"),
          sourceLink)));
  if (!episodes.length) {
    content.replaceChildren(hero);
    return;
  }
  const grid = h("div", { class: "ep-grid" });
  const filter = h("input", { type: "search", class: "episode-filter", placeholder: "筛选剧集", "aria-label": "筛选剧集" });
  const lineStatus = h("p", { class: "muted online-line-status", role: "status", hidden: true });
  const linePicker = title.lines.length > 1 ? h("select", { class: "online-line-select", "aria-label": "播放线路" },
    title.lines.map((line) => h("option", { value: line.id, selected: line.id === title.line_id },
      `${line.name} · ${line.episode_count} 集`))) : null;
  const lineControl = linePicker ? h("label", { class: "online-line-picker" }, "线路", linePicker) :
    title.lines.length ? h("span", { class: "muted" }, `线路 ${title.lines[0].name}`) : null;
  linePicker?.addEventListener("change", async () => {
    switchingLine = true;
    linePicker.disabled = true;
    playButton.disabled = true;
    if (downloadButton) downloadButton.disabled = true;
    if (downloadPicker) downloadPicker.disabled = true;
    grid.inert = true;
    lineStatus.textContent = "正在切换线路…";
    lineStatus.hidden = false;
    try {
      await selectLine(linePicker.value, false, true);
      $(".online-line-select", content)?.focus({ preventScroll: true });
    } catch (error) {
      switchingLine = false;
      linePicker.disabled = false;
      linePicker.value = title.line_id;
      playButton.disabled = false;
      if (downloadButton) downloadButton.disabled = false;
      if (downloadPicker) downloadPicker.disabled = false;
      grid.inert = false;
      lineStatus.textContent = error.message || "切换线路失败，请重试。";
    }
  });
  const message = h("p", { class: "muted", role: "status", hidden: true });
  const buttons = episodes.map((item, index) => h("button", {
    class: `ep${index === resumeIndex ? " current" : ""}`, onclick: () => play(index),
  }, item.episode || "正片", positions[index] > 0 ? h("small", {}, clock(positions[index])) : null));
  grid.append(...buttons);
  filter.addEventListener("input", () => {
    const term = filter.value.trim().toLowerCase();
    let visible = 0;
    buttons.forEach((button, index) => {
      button.hidden = !(episodes[index].episode || "正片").toLowerCase().includes(term);
      if (!button.hidden) visible += 1;
    });
    message.textContent = "没有符合条件的剧集。";
    message.hidden = visible > 0;
  });
  content.replaceChildren(hero, h("section", { class: "episodes online-episodes" },
    h("header", {}, h("h2", {}, "选集"), h("span", { class: "muted" }, `${episodes.length} 集可选`),
      lineControl, episodes.length > 10 ? filter : null,
      downloadPicker ? h("div", { class: "online-download-picker" }, downloadPicker, downloadButton) : null),
    lineStatus, grid, message));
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

  const drawSeason = () => {
    tabs.replaceChildren(...(bySeason.size > 1 ? [...bySeason.keys()].map((s) =>
      h("button", { class: s === season ? "on" : "", onclick: () => { season = s; drawSeason(); } }, s ? `第 ${s} 季` : "其他")) : []));
    grid.replaceChildren(...bySeason.get(season).map((ep) => {
      const pct = ep.duration ? Math.min(100, (ep.seconds / ep.duration) * 100) : 0;
      return h("button", {
        class: `ep ${ep.id === current?.id ? "current" : ""} ${ep.finished ? "done" : ""}`,
        title: `${ep.label || d.name}${ep.source ? " · " + ep.source : ""}`,
        onclick: () => openPlayer(ep.id),
      }, ep.label || "正片", ep.seconds && !ep.finished ? h("small", {}, clock(ep.seconds)) : null,
      pct ? h("div", { class: "progress" }, h("i", { style: `width:${pct}%` })) : null);
    }));
  };
  drawSeason();

  const started = d.episodes.some((e) => e.seconds > 0);
  const clearStatus = h("p", { class: "muted", role: "status", hidden: true });
  view.replaceChildren(
    h("section", { class: "detail" },
      h("div", { class: "hero-bg", style: `background-image:url("${d.backdrop || d.poster}")` }),
      h("div", { class: "detail-body" },
        h("img", { src: d.poster, alt: "" }),
        h("div", {},
          h("h1", {}, d.name),
          d.original_name ? h("div", { class: "orig" }, d.original_name) : null,
          h("div", { class: "facts" }, d.rating ? h("span", { class: "rating" }, `★ ${d.rating.toFixed(1)}`) : null,
            d.year ? h("span", {}, d.year) : null, h("span", {}, kindName(d.kind)),
            d.kind === "series" ? h("span", {}, `${d.episodes.length} 集`) : null),
          h("div", {}, d.genres.map((g) => h("a", { class: "tag", href: `#/search?genre=${encodeURIComponent(g)}` }, g))),
          h("p", { class: "overview" }, d.overview || "暂无简介。可在影片目录放置 tvshow.nfo / movie.nfo 与 poster.jpg 补充资料。"),
          h("div", { class: "cta" },
            d.resume ? h("button", { class: "primary", onclick: () => openPlayer(d.resume.episode_id) },
              `▶ ${started ? "继续播放" : "播放"}${d.resume.label ? " " + d.resume.label : ""}`) : null,
            started ? h("button", { class: "ghost", onclick: async (event) => {
              const button = event.currentTarget;
              button.disabled = true;
              try {
                await api(`/api/titles/${d.id}/progress`, { method: "DELETE" });
                if (location.hash === pageHash) route();
              } catch (error) {
                clearStatus.textContent = error.message;
                clearStatus.hidden = false;
                button.disabled = false;
              }
            } }, "清除进度") : null),
          clearStatus))),
    d.kind === "series" ? h("section", { class: "episodes" }, h("div", { class: "row" }, h("h2", {}, "选集"), tabs, grid)) : null);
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

  function sourceMessage(text, error = false) {
    msg.className = error ? "form-msg error" : "form-msg";
    msg.textContent = text;
  }

  async function changeSource(button, path, method, success) {
    button.disabled = true;
    try {
      await api(path, { method });
      titleCache.clear();
      sourceMessage(success);
      await refresh();
    } catch (error) {
      sourceMessage(error.message, true);
      button.disabled = false;
    }
  }

  async function refresh() {
    const sources = await api("/api/sources");
    list.replaceChildren(...(sources.length ? sources.map((s) => h("div", { class: "source" },
      h("div", {}, h("strong", {}, s.name), h("span", { class: "badge" }, s.kind === "folder" ? "文件夹" : "M3U")),
      h("div", { class: "actions" },
        h("button", { class: "ghost", onclick: (event) =>
          changeSource(event.currentTarget, `/api/sources/${s.id}/scan`, "POST", "已开始重新扫描。") }, "重新扫描"),
        h("button", { class: "ghost", onclick: (event) => {
          if (!confirm(`移除「${s.name}」？只会从片库移除索引，不会删除任何文件。`)) return;
          changeSource(event.currentTarget, `/api/sources/${s.id}`, "DELETE", "已从片库移除。");
        } }, "移除")),
      h("div", {},
        h("span", { class: `status ${s.status}` }, { ready: `已索引 ${s.item_count} 个条目`, scanning: "扫描中…", pending: "等待扫描", error: s.message || "扫描失败" }[s.status]),
        h("div", { class: "path" }, s.path)))) : [h("p", { class: "muted" }, "还没有片源。")]));
    clearTimeout(poll);
    if (sources.some((s) => s.status === "scanning" || s.status === "pending") && location.hash.startsWith("#/sources")) {
      poll = setTimeout(() => refresh().catch((error) => sourceMessage(error.message, true)), 800);
    }
  }

  const form = h("div", { class: "add-source" },
    h("button", { class: "primary", onclick: () => desktop.send("add-source", { kind: "folder" }) }, "＋ 添加视频文件夹…"),
    h("button", { class: "ghost", onclick: () => desktop.send("add-source", { kind: "playlist" }) }, "＋ 添加 M3U 片库…"));
  window.desktopSourceMessage = (text, error) => {
    sourceMessage(text, error);
    refresh().catch((failure) => sourceMessage(failure.message, true));
  };

  view.replaceChildren(h("section", { class: "sources" },
    h("h1", {}, "片源管理"),
    h("p", { class: "muted" }, "片源只在本机索引，后端不会修改或删除任何视频文件。"),
    form, msg, list, h("div", { class: "add-source" }, version, update),
    h("div", { class: "help" },
      h("strong", {}, "目录约定（与 Jellyfin / Kodi 一致）"),
      h("p", {}, "剧集：", h("code", {}, "谷雨\\Season 1\\谷雨 S01E03.mkv"), " 或 ", h("code", {}, "谷雨\\第3集.mp4")),
      h("p", {}, "电影：", h("code", {}, "某电影 (2020)\\某电影.mkv"), "，目录里的 ", h("code", {}, "poster.jpg"), "、", h("code", {}, "fanart.jpg"), "、", h("code", {}, "tvshow.nfo / movie.nfo"), " 会被读取为海报和简介。"),
      h("p", {}, "M3U：支持 ", h("code", {}, "tvg-logo"), "（海报）、", h("code", {}, "group-title"), "（题材，用 / 分隔）、", h("code", {}, "x-year"), "、", h("code", {}, "x-overview"), " 属性。"))));
  await refresh();
}

/* ============ 桌面端桥接 ============ */

const desktop = {
  async send(action, params = {}) {
    if (window.atpMobile) return window.atpMobile.send(action, params);
    if (!window.desktopBridge) {
      alert("请打开 ATP 桌面程序。");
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
      history.replaceState(null, "", path + "?" + params);
    }
  }
  titleCache.clear();
  route();
};

/* ============ 路由 ============ */

async function route() {
  const pageHash = location.hash;
  const hash = pageHash.slice(1) || "/";
  const [path, query = ""] = hash.split("?");
  const parts = path.split("/").filter(Boolean);
  const params = new URLSearchParams(query);

  hideHover();
  search.close();
  shelfResize.disconnect();
  document.title = "ATP";
  const activeCategory = parts[0] === "browse" ? parts[1] : parts[0] === "online" ? params.get("from") : null;
  document.querySelectorAll("[data-nav]").forEach((a) => {
    const nav = a.dataset.nav;
    const on = (nav === "home" && !parts.length) || nav === activeCategory ||
      (nav === "sources" && parts[0] === "sources") ||
      (parts[0] === "search" && !params.get("q") &&
        ((nav === "movies" && params.get("kind") === "movie") || (nav === "series" && params.get("kind") === "series")));
    a.classList.toggle("active", on);
    if (on) a.setAttribute("aria-current", "page");
    else a.removeAttribute("aria-current");
  });
  if (parts[0] !== "search") search.input.value = "";
  scrollTo(0, 0);
  try {
    if (!parts.length) await renderHome();
    else if (parts[0] === "browse" && Object.hasOwn(browseCategories, parts[1])) await renderBrowse(parts[1], params);
    else if (parts[0] === "search") await renderSearch(params);
    else if (parts[0] === "title") await renderTitle(Number(parts[1]));
    else if (parts[0] === "online") await renderOnlineTitle(Number(parts[1]), params);
    else if (parts[0] === "sources") {
      if (window.atpMobile) window.atpMobile.sources(view);
      else await renderSources();
    }
    else location.hash = "#/";
  } catch (e) {
    if (location.hash !== pageHash) return;
    view.replaceChildren(h("div", { class: "empty" }, e.message || "加载失败",
      h("p", {}, h("button", { class: "ghost", onclick: route }, "重试"))));
  }
}

search.init();
addEventListener("hashchange", route);
route();
