import { test } from "node:test";
import assert from "node:assert/strict";
import { parseHTML } from "linkedom";
import { createCatalog, episodeLines } from "../src/catalog.js";

const parse = (html) => parseHTML(`<html><body>${html}</body></html>`).document;
const anchor = (source, episode) => `<a class="episode-item" href="/play/10-${source}-${episode}.html">第${episode}集</a>`;
const card = '<a class="v-item" href="/detail/10.html"><div class="v-item-title">影片</div><div class="v-item-top-left">豆瓣：8.4分</div></a>';

test("keeps providers separate and removes lines exceeding the known episode count", () => {
  const doc = parse(`
    <a class="source-item"><span class="source-item-label">A</span></a>
    <a class="source-item"><span class="source-item-label">B</span></a>
    <div class="episode-list">${anchor(1, 1)}${anchor(1, 2)}</div>
    <div class="episode-list">${anchor(2, 1)}${anchor(2, 81)}</div>
  `);
  const lines = episodeLines(doc, { id: "10", status: "全2集" });
  assert.deepEqual(lines.map((line) => line.name), ["A"]);
  assert.deepEqual(lines[0].episodes.map((item) => item.progress_key), ["online:10:episode:1", "online:10:episode:2"]);
});

test("parses recommendations, filters, search and detail from the same mobile adapter", async () => {
  const fixture = new Map([
    ["/", `<input name="t" type="hidden" value="token"><div class="section-header-title">近期热门电影</div>${card}`],
    ["/search?k=%E5%BD%B1%E7%89%87&t=token", '<a class="search-result-item" href="/detail/10.html"><div class="title">影片</div></a>'],
    ["/detail/10.html", `<div class="detail-info-row">备注：全2集</div><div class="episode-list">${anchor(1, 1)}</div>`],
    ["/play/10-1-1.html", '<script>const playSource = {src: "https://cdn.example.com/01.m3u8"}</script>'],
  ]);
  const values = new Map();
  const storage = { getItem: (key) => values.get(key), setItem: (key, value) => values.set(key, value) };
  const source = createCatalog(async (address) => {
    const url = new URL(address);
    const path = url.pathname + url.search;
    const data = url.pathname.startsWith("/show/1-") ? `
      <div class="module-box-inner">${card}</div>
      <div class="filter-row"><div class="filter-row-side">类型</div>
        <div><a class="filter-item" href="/show/1-%E5%89%A7%E6%83%85----3-1.html">剧情</a></div></div>
      <a class="page-item-next" href="/show/1-----3-2.html"></a>
    ` : fixture.get(path);
    return { data, status: data == null ? 404 : 200, url: address };
  }, storage, parse);
  assert.equal((await source.recommendations("home"))[0].items[0].rating, 8.4);
  assert.equal((await source.recommendations("home", true)).length, 1);
  const listing = await source.catalog("movies", new URLSearchParams());
  assert.equal(listing.items[0].category, "电影");
  assert.deepEqual(listing.filters.genre, [["剧情", "剧情"]]);
  assert.ok(listing.has_next);
  assert.equal((await source.search("影片"))[0].name, "影片");
  const title = await source.details("10", "影片");
  assert.equal(title.status, "全2集");
  assert.equal(await source.resolve(title.lines[0].episodes[0]), "https://cdn.example.com/01.m3u8");
});
