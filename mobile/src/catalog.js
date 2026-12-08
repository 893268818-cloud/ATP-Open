const origin = "https://www.kkys20.com";
const channels = { movies: [1, "电影"], series: [2, "电视剧"], anime: [3, "动漫"],
  variety: [4, "综艺·纪录"], shorts: [6, "短剧"] };
const homeSections = { 近期热门电影: "movies", 近期热门剧集: "series", 热播动漫: "anime", 热播综艺纪录: "variety" };
const filterKeys = { 类型: "genre", 地区: "region", 年份: "year" };
const detailPath = /^\/detail\/(\d+)\.html$/;
const episodePath = /^\/play\/(\d+)-(\d+)-(\d+)\.html$/;
const listingPath = /^\/show\/(\d+)-([^-]*)-([^-]*)-[^-]*-([^-]*)-[^-]*-(\d*)\.html$/;
const text = (node) => node?.textContent.trim().replace(/\s+/g, " ") || "";
const get = (node, selector) => text(node.querySelector(selector));
const uniq = (entries) => [...new Map(entries.map((entry) => [entry.id, entry])).values()];
const number = (value) => Math.max(1, Math.min(10000, Number.parseInt(value, 10) || 1));
const encodeFilter = (value) => encodeURIComponent(value || "").replace(/-/g, "%2D");
const field = (node, name) => get(node, `.${name}:not([hidden]):not([style*="display:none"]):not([style*="display: none"])`);

function poster(node) {
  const image = node?.querySelector("img");
  const raw = image?.getAttribute("data-original") || image?.getAttribute("src");
  if (!raw || raw.includes("logo_placeholder")) return "";
  try {
    const address = new URL(raw, raw.startsWith("/vod1/") ? "https://vres.jzxjlj.com" : origin);
    return address.protocol === "https:" && !address.username && !address.password ? address.href : "";
  } catch {
    return "";
  }
}

function card(node, category) {
  const id = detailPath.exec(node.getAttribute("href"))?.[1];
  const name = field(node, "v-item-title") || field(node, "title");
  if (!id || !name) return null;
  const score = Number(/豆瓣\s*[:：]\s*(\d+(?:\.\d+)?)\s*分/.exec(field(node, "v-item-top-left"))?.[1]);
  return { id, name, category: channels[category]?.[1] || field(node, "search-result-item-header"),
    poster: poster(node), tags: field(node, "tags").split(/[/,，]/u).map((tag) => tag.trim()).filter(Boolean),
    status: field(node, "v-item-bottom"), overview: field(node, "desc"), cast: field(node, "actors"),
    rating: score >= 1 && score <= 10 ? score : null };
}

function parseFilters(doc, channel) {
  const filters = { genre: new Map(), region: new Map(), year: new Map() };
  for (const option of doc.querySelectorAll("a.filter-item")) {
    const row = option.closest(".filter-row") || option.parentElement.parentElement;
    const label = get(row, ".filter-row-side").replace(/[:：\s]/g, "");
    const key = filterKeys[label];
    const match = listingPath.exec(option.getAttribute("href"));
    if (!key || !match || Number(match[1]) !== channel) continue;
    const value = match[{ genre: 2, region: 3, year: 4 }[key]];
    if (value && text(option)) filters[key].set(decodeURIComponent(value), text(option));
  }
  return Object.fromEntries(Object.entries(filters).map(([key, values]) => [key, [...values]]));
}

export function episodeLines(doc, title) {
  const grouped = new Map();
  const panels = [...doc.querySelectorAll(".episode-list")];
  if (!panels.length) {
    for (const node of doc.querySelectorAll("a.episode-item")) {
      const match = episodePath.exec(node.getAttribute("href"));
      if (!match) continue;
      if (!grouped.has(match[2])) grouped.set(match[2], []);
      grouped.get(match[2]).push(node);
    }
  }
  const labels = [...doc.querySelectorAll(".source-item-label")].map(text);
  const declared = /(?:全|共)\s*(\d+)\s*[集话話期]|(\d+)\s*[集话話期]\s*全/.exec(title.status);
  const total = Number(declared?.[1] || declared?.[2]) || 0;
  const sets = panels.length ? panels.map((panel) => [...panel.querySelectorAll("a.episode-item")]) : [...grouped.values()];
  const lines = [];
  for (const [order, links] of sets.entries()) {
    const numbered = new Map();
    const extras = new Map();
    for (const link of links) {
      const href = link.getAttribute("href");
      const match = episodePath.exec(href);
      const episode = text(link);
      if (!episode || match?.[1] !== title.id) continue;
      const no = /第\s*(\d+)\s*[集话話]/.exec(episode)?.[1];
      const item = { episode, address: origin + href, progress_key: no ? `online:${title.id}:episode:${Number(no)}` : "" };
      if (no) {
        if (!numbered.has(Number(no))) numbered.set(Number(no), item);
      } else {
        extras.set(href, item);
      }
    }
    if (total && [...numbered.keys()].some((no) => no > total)) continue;
    if (total) numbered.delete(0);
    const episodes = [...numbered.entries()].sort(([a], [b]) => a - b).map(([, item]) => item);
    if (!total || !episodes.length) episodes.push(...extras.values());
    if (!episodes.length) continue;
    const [, , provider, item] = episodePath.exec(new URL(episodes[0].address).pathname);
    let id = `${provider}-${item}`;
    if (lines.some((line) => line.id === id)) id += `-${order}`;
    const name = (labels.length === sets.length && labels[order]) || `线路 ${order + 1}`;
    lines.push({ id, name, episodes, numbered: numbered.size });
  }
  if (total || !panels.length) lines.sort((a, b) => b.numbered - a.numbered || b.episodes.length - a.episodes.length);
  return lines;
}

export function createCatalog(request, storage, parse = (html) => new DOMParser().parseFromString(html, "text/html")) {
  const cache = new Map();
  const known = new Map();
  let searchToken;

  async function page(path) {
    const url = new URL(path, origin);
    if (url.origin !== origin) throw new Error("在线片源地址无效。");
    const res = await request(url.href);
    if ((res.url && new URL(res.url).origin !== origin) || res.status !== 200 || typeof res.data !== "string") {
      throw new Error(res.status === 429 ? "在线片源请求过多，请稍后再试。" : "在线片源暂时无法访问。");
    }
    if (res.data.length > 3_000_000) throw new Error("在线片源页面超出读取范围。");
    return res.data;
  }

  function cached(key, load, ttl = 120_000) {
    const entry = cache.get(key);
    if (entry?.expires > Date.now()) return entry.pending;
    const pending = Promise.resolve().then(load).catch((error) => {
      if (cache.get(key)?.pending === pending) cache.delete(key);
      throw error;
    });
    cache.set(key, { expires: Date.now() + ttl, pending });
    if (cache.size > 60) cache.delete(cache.keys().next().value);
    return pending;
  }

  function remember(items) {
    for (const item of items) {
      known.set(item.id, { ...known.get(item.id), ...item });
      if (known.size > 500) known.delete(known.keys().next().value);
    }
    return items;
  }

  function recommendations(category, offline) {
    const key = `atp.recommendations.${category}`;
    const previous = JSON.parse(storage.getItem(key) || "[]");
    if (offline) return previous;
    return cached(key, async () => {
      const doc = parse(await page(category === "home" ? "/" : `/channel/${channels[category][0]}.html`));
      const sections = new Map();
      let label = "";
      for (const node of doc.querySelectorAll(".section-header-title, a.v-item")) {
        if (node.matches(".section-header-title")) {
          label = text(node);
          continue;
        }
        const kind = category === "home" ? homeSections[label] : category;
        const entry = kind && card(node, kind);
        if (!entry || !label || (kind === "shorts" && !entry.status)) continue;
        if (!sections.has(label)) sections.set(label, { title: label, category: kind, items: [] });
        sections.get(label).items.push(entry);
      }
      const shelves = [...sections.values()].map((shelf) => ({ ...shelf, items: remember(uniq(shelf.items)) }));
      if (!shelves.length) throw new Error("在线片源暂未提供推荐。");
      try { storage.setItem(key, JSON.stringify(shelves)); } catch { /* 缓存不可用时仍显示片单 */ }
      return shelves;
    }, 300_000).catch((error) => {
      if (previous.length) return previous;
      throw error;
    });
  }

  function catalog(category, params) {
    const channel = channels[category][0];
    const [genre, region, year] = ["genre", "region", "year"].map((key) => encodeFilter(params.get(key)));
    const current = number(params.get("page"));
    const path = `/show/${channel}-${genre}-${region}--${year}-3-${current}.html`;
    return cached(path, async () => {
      const doc = parse(await page(path));
      if (!doc.querySelector(".module-box-inner, a.v-item")) throw new Error("在线片库暂时无法加载。");
      const exists = (selector, expected) => {
        const match = listingPath.exec(doc.querySelector(selector)?.getAttribute("href"));
        return match && Number(match[1]) === channel && Number(match[5] || 1) === expected;
      };
      return { items: remember(uniq([...doc.querySelectorAll("a.v-item")].map((node) => card(node, category)).filter(Boolean))),
        filters: parseFilters(doc, channel), has_previous: Boolean(exists(".page-item-prev", current - 1)),
        has_next: Boolean(exists(".page-item-next", current + 1)) };
    });
  }

  function search(query) {
    const words = query.trim().split(/[\s,，、;；/／]+/u).filter(Boolean);
    if (!words.length) return Promise.resolve([]);
    return cached(`search:${query}`, async () => {
      async function upstream(term) {
        const doc = parse(await page(`/search?${new URLSearchParams({ k: term, t: searchToken })}`));
        return [...doc.querySelectorAll("a.search-result-item")].map((node) => card(node)).filter(Boolean);
      }
      const matches = (item) => words.every((word) => [item.name, item.cast, item.overview, ...item.tags].join(" ")
        .toLowerCase().includes(word.toLowerCase()));
      try {
        searchToken ||= parse(await page("/")).querySelector('input[type=hidden][name=t]')?.value;
        if (!searchToken) throw new Error("在线片源搜索入口暂时不可用。");
        let entries = await upstream(words.join(" "));
        if (!entries.length && words.length > 1) entries = (await upstream([...words].sort((a, b) => b.length - a.length)[0])).filter(matches);
        return remember(uniq([...entries, ...[...known.values()].filter(matches)]));
      } catch (error) {
        searchToken = undefined;
        const local = [...known.values()].filter(matches);
        if (local.length) return local;
        throw error;
      }
    });
  }

  function details(id, name) {
    return cached(`detail:${id}`, async () => {
      const source_url = `${origin}/detail/${id}.html`;
      const doc = parse(await page(source_url));
      const cover = doc.querySelector(".detail-pic");
      const rows = new Map([...doc.querySelectorAll(".detail-info-row")].map((row) => {
        const [key, ...value] = text(row).replace("：", ":").split(":");
        return [key.trim(), value.join(":").trim()];
      }));
      const title = { id, name: cover?.querySelector("img")?.getAttribute("alt") || name, poster: poster(cover),
        source_url, overview: get(doc, ".detail-desc"), tags: [...doc.querySelectorAll(".detail-tags-item")].map(text),
        director: rows.get("导演") || "", cast: rows.get("演员") || "", release: rows.get("首映") || "", status: rows.get("备注") || "" };
      return { ...title, lines: episodeLines(doc, title) };
    });
  }

  async function resolve(episode) {
    if (!episodePath.test(new URL(episode.address).pathname)) throw new Error("剧集地址无效。");
    const html = await page(episode.address);
    if (/暂不支持.{0,24}(地区|区域)|仅支持中国大陆/.test(get(parse(html), "body"))) {
      throw new Error("片源提示当前地区需要使用其客户端播放。");
    }
    const match = /\bconst\s+playSource\s*=\s*\{\s*src\s*:\s*("(?:[^"\\]|\\.)*")/.exec(html);
    if (!match) throw new Error("片源未提供可直接播放的地址。");
    const media = new URL(JSON.parse(match[1]));
    if (media.protocol !== "https:" || media.username || media.password) throw new Error("片源地址不可直接播放。");
    return media.href;
  }

  return { recommendations, catalog, search, details, resolve };
}
