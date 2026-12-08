package app.atp.player.androidtv;

import org.json.JSONTokener;
import org.jsoup.Connection;
import org.jsoup.Jsoup;
import org.jsoup.nodes.Document;
import org.jsoup.nodes.Element;

import javax.net.ssl.HttpsURLConnection;
import java.io.IOException;
import java.io.InputStream;
import java.net.URI;
import java.net.URLDecoder;
import java.net.URLEncoder;
import java.nio.charset.StandardCharsets;
import java.text.Normalizer;
import java.util.ArrayList;
import java.util.Collections;
import java.util.EnumMap;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/** 安卓电视直接访问已有 ATP 片源，搜索表单与请求共用会话。 */
final class Catalog {
    static final URI BASE = URI.create("https://www.kkys20.com/");
    private static final URI POSTERS = URI.create("https://vres.jzxjlj.com/");
    static final String USER_AGENT = "Mozilla/5.0 (Linux; Android TV) AppleWebKit/537.36 Chrome/131.0.0.0 Safari/537.36";
    private static final Pattern TITLE = Pattern.compile("^/detail/(\\d+)\\.html$");
    private static final Pattern EPISODE = Pattern.compile("^/play/(\\d+)-(\\d+)-\\d+\\.html$");
    private static final Pattern SCORE = Pattern.compile("豆瓣\\s*[:：]\\s*(\\d{1,2}(?:\\.\\d+)?)\\s*分");
    private static final Pattern HIDDEN = Pattern.compile("\\bdisplay\\s*:\\s*none", Pattern.CASE_INSENSITIVE);
    private static final Pattern MEDIA = Pattern.compile("\\bconst\\s+playSource\\s*=\\s*\\{\\s*src\\s*:\\s*(\"(?:[^\"\\\\]|\\\\.)*\")");
    private static final Pattern REGION = Pattern.compile("暂不支持.{0,24}(地区|区域)|仅支持中国大陆");
    private static final Pattern NUMBER = Pattern.compile("^(?:第\\s*|ep(?:isode)?\\s*)?([0-9]{1,4})(?:\\s*[集话話])?$");

    enum Channel {
        MOVIES(1, "电影", "近期热门电影"), SERIES(2, "电视剧", "近期热门剧集"),
        ANIMATION(3, "动漫", "热播动漫"), VARIETY(4, "综艺·纪录", "热播综艺纪录"),
        SHORTS(6, "短剧", "排行榜");

        final int id;
        final String label;
        final String shelf;
        Channel(int id, String label, String shelf) {
            this.id = id;
            this.label = label;
            this.shelf = shelf;
        }
    }

    enum Facet {
        REGION("国家/地区", "地区", 2), GENRE("类型", "类型", 1), YEAR("年份", "年份", 4);
        final String label;
        final String sourceLabel;
        final int field;
        Facet(String label, String sourceLabel, int field) {
            this.label = label;
            this.sourceLabel = sourceLabel;
            this.field = field;
        }
    }

    enum Order {
        POPULAR(3, "热度"), RATING(4, "评分"), LATEST(2, "最新"), COMBINED(1, "综合");
        final int value;
        final String label;
        Order(int value, String label) {
            this.value = value;
            this.label = label;
        }
    }

    record Title(long id, String name, String poster, String subtitle, String rating) {}
    record Page(List<Title> titles, Map<Facet, Map<String, String>> facets, boolean hasNext) {}
    record Episode(URI address, String name) {
        String identity() {
            String label = Normalizer.normalize(name, Normalizer.Form.NFKC)
                    .toLowerCase(Locale.ROOT).trim().replaceAll("[\\s\\p{Z}]+", " ");
            Matcher number = NUMBER.matcher(label);
            if (number.matches() && Integer.parseInt(number.group(1)) > 0) {
                return "#" + Integer.parseInt(number.group(1));
            }
            return label;
        }
    }
    record Line(String name, List<Episode> episodes) {}
    record Candidate(String line, Episode episode) {}
    record Stream(String line, URI uri, boolean hls) {}

    record Detail(String description, String tags, List<Line> lines) {
        /** 只在同一线路里匹配唯一的同集标题，综艺的上下、特辑仍是独立剧集。 */
        List<Candidate> candidates(Episode episode, int manual) {
            List<Candidate> candidates = new ArrayList<>();
            Set<URI> seen = new LinkedHashSet<>();
            for (int index = 0; index < lines.size(); index++) {
                if (manual >= 0 && manual != index) {
                    continue;
                }
                Line line = lines.get(index);
                Episode match = inLine(episode, line);
                if (match != null && seen.add(match.address())) {
                    candidates.add(new Candidate(line.name(), match));
                }
            }
            return candidates;
        }

        private static Episode inLine(Episode target, Line line) {
            Episode result = null;
            int count = 0;
            for (Episode episode : line.episodes()) {
                if (episode.address().equals(target.address())) {
                    return episode;
                }
                if (episode.identity().equals(target.identity())) {
                    result = episode;
                    count++;
                }
            }
            return count == 1 ? result : null;
        }
    }

    private final Connection session = Jsoup.newSession().userAgent(USER_AGENT)
            .timeout(8500).maxBodySize(3_000_001).followRedirects(false);
    private record Shelf(long expires, Map<Channel, List<Title>> titles) {}
    private Shelf home;
    private Shelf shorts;

    /** 浏览页以来源网站的排序执行分页，第一批补上与 Mac 相同的首页热播组。 */
    Page browse(Channel channel, Map<Facet, String> filters, Order order, int page) throws IOException {
        String path = "/show/" + channel.id + "-" + facetValue(filters, Facet.GENRE) + "-"
                + facetValue(filters, Facet.REGION) + "--" + facetValue(filters, Facet.YEAR)
                + "-" + order.value + "-" + page + ".html";
        Document doc = document(BASE.resolve(path), 8500);
        if (doc.selectFirst(".module-box-inner") == null || doc.selectFirst(".filter-row") == null) {
            throw unexpected();
        }
        Map<Long, Title> unique = new LinkedHashMap<>();
        if (page == 1 && filters.isEmpty() && order == Order.POPULAR) {
            for (Title title : hotShelf(channel)) {
                unique.put(title.id(), title);
            }
        }
        for (Title title : cards(doc.select(".module-box-inner a.v-item"), "v-item-title", "v-item-bottom")) {
            unique.putIfAbsent(title.id(), title);
        }
        Map<Facet, Map<String, String>> facets = new EnumMap<>(Facet.class);
        for (Element row : doc.select(".filter-row")) {
            String label = row.select(".filter-row-side").text().replace("：", "").replace(":", "").trim();
            for (Facet facet : Facet.values()) {
                if (facet.sourceLabel.equals(label)) {
                    Map<String, String> options = new LinkedHashMap<>();
                    options.put("", "全部");
                    for (Element link : row.select("a.filter-item")) {
                        String[] parts = pathParts(link.attr("href"), channel);
                        if (parts != null && !parts[facet.field].isEmpty() && !link.text().isEmpty()) {
                            options.putIfAbsent(decode(parts[facet.field]), link.text());
                        }
                    }
                    if (options.size() > 1) {
                        facets.put(facet, options);
                    }
                }
            }
        }
        boolean next = false;
        for (Element link : doc.select("a.page-item-next")) {
            String[] parts = pathParts(link.attr("href"), channel);
            next |= parts != null && parts[6].equals(Integer.toString(page + 1));
        }
        return new Page(new ArrayList<>(unique.values()), facets, next);
    }

    private synchronized List<Title> hotShelf(Channel channel) {
        long now = System.currentTimeMillis();
        boolean shortChannel = channel == Channel.SHORTS;
        Shelf cached = shortChannel ? shorts : home;
        if (cached != null && cached.expires() > now) {
            return cached.titles().getOrDefault(channel, Collections.emptyList());
        }
        Map<Channel, List<Title>> shelves = new EnumMap<>(Channel.class);
        try {
            Document doc = document(shortChannel ? BASE.resolve("channel/6.html") : BASE, 4500);
            for (Element section : doc.select(".section-box")) {
                String headline = section.select(".section-header-title").text();
                for (Channel kind : Channel.values()) {
                    if ((kind == Channel.SHORTS) == shortChannel && kind.shelf.equals(headline)) {
                        List<Title> titles = cards(section.select("a.v-item"), "v-item-title", "v-item-bottom");
                        if (!titles.isEmpty()) {
                            shelves.putIfAbsent(kind, titles);
                        }
                    }
                }
            }
        } catch (IOException ignored) {
            // 热播请求失败时，仍展示已经读取的片库目录。
        }
        if (shelves.isEmpty() && cached != null) {
            shelves = cached.titles();
        }
        Shelf refreshed = new Shelf(now + (shelves.isEmpty() ? 30_000 : 300_000), shelves);
        if (shortChannel) {
            shorts = refreshed;
        } else {
            home = refreshed;
        }
        return shelves.getOrDefault(channel, Collections.emptyList());
    }

    /** 先从来源首页取得搜索令牌，再用同一会话读取结果。 */
    List<Title> search(String query, String fallback) throws IOException {
        Element token = document(BASE, 8500).selectFirst("input[name=t][type=hidden]");
        if (token == null || token.val().isEmpty()) {
            throw unexpected();
        }
        List<Title> found;
        try {
            found = searchWithToken(query, token.val());
        } catch (IOException failure) {
            if (fallback.isEmpty() || fallback.equals(query)) {
                throw failure;
            }
            return searchWithToken(fallback, token.val());
        }
        if (!fallback.isEmpty() && !fallback.equals(query)
                && found.stream().noneMatch(title -> title.name().contains(query) || title.name().contains(fallback))) {
            return searchWithToken(fallback, token.val());
        }
        return found;
    }

    private List<Title> searchWithToken(String query, String token) throws IOException {
        URI url = BASE.resolve("/search?k=" + encode(query) + "&t=" + encode(token));
        return cards(document(url, 8500).select("a.search-result-item"), "title", "tags");
    }

    /** 从已选影视详情读取真实线路及完整集名。 */
    Detail detail(Title title) throws IOException {
        return parseDetail(document(BASE.resolve("/detail/" + title.id() + ".html"), 8500), title.id());
    }

    static Detail parseDetail(Document doc, long titleID) throws IOException {
        List<List<Element>> panels = new ArrayList<>();
        List<String> names = doc.select("a.source-item").eachText();
        for (Element panel : doc.select(".episode-list")) {
            panels.add(panel.select("a.episode-item"));
        }
        if (panels.isEmpty()) {
            Map<String, List<Element>> grouped = new LinkedHashMap<>();
            for (Element link : doc.select("a.episode-item")) {
                URI address = source(link.attr("href"));
                if (address != null) {
                    Matcher parsed = EPISODE.matcher(address.getPath());
                    if (parsed.matches()) {
                        grouped.computeIfAbsent(parsed.group(2), key -> new ArrayList<>()).add(link);
                    }
                }
            }
            panels.addAll(grouped.values());
        }
        List<Line> lines = new ArrayList<>();
        for (int index = 0; index < panels.size(); index++) {
            Map<URI, Episode> episodes = new LinkedHashMap<>();
            for (Element link : panels.get(index)) {
                URI address = source(link.attr("href"));
                if (address != null && !link.text().isEmpty()) {
                    Matcher parsed = EPISODE.matcher(address.getPath());
                    if (parsed.matches() && parsed.group(1).equals(Long.toString(titleID))) {
                        episodes.putIfAbsent(address, new Episode(address, link.text()));
                    }
                }
            }
            if (!episodes.isEmpty()) {
                String name = names.size() == panels.size()
                        ? doc.select("a.source-item").get(index).select(".source-item-label").text() : "";
                lines.add(new Line(name.isEmpty() ? "线路 " + (index + 1) : name, new ArrayList<>(episodes.values())));
            }
        }
        String description = doc.select(".detail-desc").text();
        String tags = doc.select("a.detail-tags-item").eachText().stream()
                .collect(java.util.stream.Collectors.joining("  ·  "));
        if (lines.isEmpty() && description.isEmpty() && tags.isEmpty()) {
            throw unexpected();
        }
        return new Detail(description, tags, lines);
    }

    /** 仅使用页面公布的 HTTPS 地址，小范围读取媒体头验证内容。 */
    Stream probe(Candidate candidate) throws IOException {
        Document doc = document(candidate.episode().address(), 5000);
        if (REGION.matcher(doc.body().text()).find()) {
            throw new IOException("片源提示当前地区无法播放这条线路。");
        }
        Matcher raw = MEDIA.matcher(doc.outerHtml());
        URI uri;
        try {
            if (!raw.find()) {
                throw new IllegalArgumentException();
            }
            uri = secure(BASE, (String) new JSONTokener(raw.group(1)).nextValue());
            if (uri == null) {
                throw new IllegalArgumentException();
            }
        } catch (Exception badAddress) {
            throw new IOException("片源没有提供电视可直接播放的地址。");
        }
        return checkMedia(candidate.line(), uri, true);
    }

    private static Stream checkMedia(String line, URI uri, boolean range) throws IOException {
        HttpsURLConnection request = (HttpsURLConnection) uri.toURL().openConnection();
        request.setConnectTimeout(4200);
        request.setReadTimeout(4200);
        request.setRequestProperty("User-Agent", USER_AGENT);
        request.setRequestProperty("Referer", BASE.toString());
        if (range) {
            request.setRequestProperty("Range", "bytes=0-4095");
        }
        try {
            int status = request.getResponseCode();
            if (range && (status == 403 || status == 416)) {
                request.disconnect();
                return checkMedia(line, uri, false);
            }
            if (status != 200 && status != 206) {
                throw new IOException("媒体暂时无法访问。");
            }
            String contentType = request.getContentType();
            try (InputStream body = request.getInputStream()) {
                byte[] buffer = new byte[512];
                int count = body.read(buffer);
                String head = count < 0 ? "" : new String(buffer, 0, count, StandardCharsets.UTF_8).trim();
                if (count <= 0 || head.startsWith("<")) {
                    throw new IOException("线路未返回视频内容。");
                }
                boolean hls = head.startsWith("#EXTM3U") || looksLikeHls(uri)
                        || (contentType != null && contentType.contains("mpegurl"));
                return new Stream(line, uri, hls);
            }
        } finally {
            request.disconnect();
        }
    }

    private static boolean looksLikeHls(URI uri) {
        return uri.getPath().toLowerCase(Locale.ROOT).endsWith(".m3u8");
    }

    private Document document(URI address, int timeout) throws IOException {
        if (source(address.toString()) == null) {
            throw unexpected();
        }
        for (int hops = 0; hops < 4; hops++) {
            Connection.Response response = session.newRequest().url(address.toURL()).timeout(timeout)
                    .ignoreHttpErrors(true).execute();
            int code = response.statusCode();
            if (code >= 300 && code < 400 && response.hasHeader("Location")) {
                URI target = secure(address, response.header("Location"));
                address = target == null ? null : source(target.toString());
                if (address == null) {
                    throw unexpected();
                }
                continue;
            }
            if (code == 429) {
                throw new IOException("片源请求过多，请稍后再试。");
            }
            if (code != 200) {
                throw new IOException("片源暂时无法访问（HTTP " + code + "）。");
            }
            if (response.bodyAsBytes().length > 3_000_000) {
                throw unexpected();
            }
            return response.parse();
        }
        throw unexpected();
    }

    private static List<Title> cards(Iterable<Element> nodes, String nameClass, String descriptionClass) {
        Map<Long, Title> unique = new LinkedHashMap<>();
        for (Element node : nodes) {
            URI address = source(node.attr("href"));
            String name = visible(node, nameClass);
            if (address == null || name.isEmpty()) {
                continue;
            }
            Matcher title = TITLE.matcher(address.getPath());
            if (!title.matches() || title.group(1).length() > 15) {
                continue;
            }
            String poster = "";
            for (Element image : node.select("img")) {
                URI url = poster(image.attr("data-original"));
                if (url == null) {
                    url = poster(image.attr("src"));
                }
                if (url != null) {
                    poster = url.toString();
                    break;
                }
            }
            Matcher score = SCORE.matcher(node.select(".v-item-top-left").text());
            String rating = "";
            if (score.find()) {
                double value = Double.parseDouble(score.group(1));
                if (value > 0 && value <= 10) {
                    rating = score.group(1);
                }
            }
            long id = Long.parseLong(title.group(1));
            unique.putIfAbsent(id, new Title(id, name, poster, visible(node, descriptionClass), rating));
        }
        return new ArrayList<>(unique.values());
    }

    private static String visible(Element in, String className) {
        for (Element child : in.getElementsByClass(className)) {
            if (!child.hasAttr("hidden") && !HIDDEN.matcher(child.attr("style")).find() && !child.text().isEmpty()) {
                return child.text();
            }
        }
        return "";
    }

    private static URI poster(String value) {
        return value.contains("logo_placeholder") ? null : secure(value.startsWith("/vod1/") ? POSTERS : BASE, value);
    }

    private static URI source(String raw) {
        URI address = secure(BASE, raw);
        return address != null && BASE.getHost().equalsIgnoreCase(address.getHost())
                && (address.getPort() == -1 || address.getPort() == 443) ? address : null;
    }

    private static URI secure(URI base, String raw) {
        if (raw == null || raw.trim().isEmpty()) {
            return null;
        }
        try {
            URI address = base.resolve(raw.trim());
            return "https".equalsIgnoreCase(address.getScheme()) && address.getHost() != null
                    && address.getUserInfo() == null ? address : null;
        } catch (IllegalArgumentException failure) {
            return null;
        }
    }

    private static String[] pathParts(String raw, Channel channel) {
        URI address = source(raw);
        if (address == null) {
            return null;
        }
        String prefix = "/show/" + channel.id + "-";
        String path = address.getRawPath();
        if (!path.startsWith(prefix) || !path.endsWith(".html")) {
            return null;
        }
        String[] values = path.substring(6, path.length() - 5).split("-", -1);
        return values.length == 7 ? values : null;
    }

    private static String facetValue(Map<Facet, String> filters, Facet facet) {
        return encode(filters.getOrDefault(facet, "")).replace("-", "%2D");
    }

    private static String encode(String value) {
        try {
            return URLEncoder.encode(value, "UTF-8").replace("+", "%20");
        } catch (java.io.UnsupportedEncodingException impossible) {
            throw new AssertionError(impossible);
        }
    }

    private static String decode(String value) {
        try {
            return URLDecoder.decode(value, "UTF-8");
        } catch (java.io.UnsupportedEncodingException impossible) {
            throw new AssertionError(impossible);
        }
    }

    private static IOException unexpected() {
        return new IOException("片源返回了无法读取的页面。");
    }
}
