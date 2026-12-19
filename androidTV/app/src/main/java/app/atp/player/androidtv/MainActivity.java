package app.atp.player.androidtv;

import android.app.Activity;
import android.app.AlertDialog;
import android.os.Bundle;
import android.text.TextUtils;
import android.view.Gravity;
import android.view.View;
import android.widget.AbsListView;
import android.widget.Button;
import android.widget.FrameLayout;
import android.widget.GridView;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;

import androidx.annotation.OptIn;
import androidx.media3.common.util.UnstableApi;

import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Collections;
import java.util.Deque;
import java.util.EnumMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

import static app.atp.player.androidtv.TvUi.*;

/** ATV 首页、选集、播放和历史的遥控器导航。 */
@OptIn(markerClass = UnstableApi.class)
public final class MainActivity extends Activity {
    interface Request<T> {
        T run() throws Exception;
    }

    interface Reply<T> {
        void show(T result, String error);
    }

    private static final class Screen {
        final View view;
        View focus;
        int selection = -1;
        Screen(View view) {
            this.view = view;
        }
    }

    private final Catalog catalog = new Catalog();
    private final ExecutorService requests = Executors.newFixedThreadPool(4);
    private final ExecutorService artwork = Executors.newFixedThreadPool(4);
    private final ExecutorService probes = Executors.newFixedThreadPool(3);
    private final Deque<Screen> stack = new ArrayDeque<>();
    private final Map<Catalog.Facet, String> filters = new EnumMap<>(Catalog.Facet.class);
    private final Map<Catalog.Facet, Map<String, String>> options = new EnumMap<>(Catalog.Facet.class);
    private final Map<Catalog.Channel, Button> channels = new EnumMap<>(Catalog.Channel.class);
    private final Map<Catalog.Facet, Button> filterButtons = new EnumMap<>(Catalog.Facet.class);
    private TvUi ui;
    private PlaybackHistory history;
    private SearchIndex searchIndex;
    private PosterGrid.Images images;
    private FrameLayout root;
    private FrameLayout body;
    private LinearLayout browsePanel;
    private GridView grid;
    private PosterGrid cardList;
    private TextView catalogTitle;
    private TextView catalogStatus;
    private Button orderButton;
    private Button clearButton;
    private Button retry;
    private Button searchButton;
    private Button historyButton;
    private SearchPane searchPane;
    private Catalog.Channel channel = Catalog.Channel.MOVIES;
    private Catalog.Order order = Catalog.Order.POPULAR;
    private PlayerScreen playback;
    private int mode;
    private int page;
    private int revision;
    private boolean hasNext;
    private boolean loading;
    private boolean indexWarming;

    @Override
    public void onCreate(Bundle state) {
        super.onCreate(state);
        ui = new TvUi(this);
        history = new PlaybackHistory(this);
        searchIndex = new SearchIndex(this);
        images = new PosterGrid.Images(artwork);
        root = new FrameLayout(this);
        root.setBackgroundColor(BASE);
        setContentView(root);
        buildHome();
        openChannel(Catalog.Channel.MOVIES);
    }

    private void buildHome() {
        LinearLayout home = ui.column();
        home.setPadding(ui.dp(42), ui.dp(22), ui.dp(42), ui.dp(10));
        LinearLayout tabs = ui.row();
        ImageView logo = new ImageView(this);
        logo.setImageResource(R.drawable.atp_icon);
        logo.setScaleType(ImageView.ScaleType.FIT_CENTER);
        logo.setContentDescription("ATP");
        LinearLayout.LayoutParams brand = new LinearLayout.LayoutParams(ui.dp(42), ui.dp(40));
        brand.rightMargin = ui.dp(6);
        tabs.addView(logo, brand);
        for (Catalog.Channel item : Catalog.Channel.values()) {
            Button tab = ui.button(item.label, () -> openChannel(item));
            channels.put(item, tab);
            ui.cell(tabs, tab, item == Catalog.Channel.VARIETY ? 1.3f : 1f);
        }
        searchButton = ui.button("搜索", this::openSearch);
        historyButton = ui.button("播放记录", this::openHistory);
        ui.cell(tabs, searchButton, 1f);
        ui.cell(tabs, historyButton, 1.25f);
        home.addView(tabs);
        ui.gap(home, 13);
        body = new FrameLayout(this);
        home.addView(body, new LinearLayout.LayoutParams(MATCH, 0, 1));
        push(home, channels.get(channel));

        browsePanel = ui.column();
        catalogTitle = ui.text("", 24, INK, true);
        catalogTitle.setId(View.generateViewId());
        browsePanel.addView(catalogTitle);
        ui.gap(browsePanel, 7);
        LinearLayout controls = ui.row();
        for (Catalog.Facet facet : Catalog.Facet.values()) {
            Button filter = ui.button(facet.label, () -> chooseFacet(facet));
            filterButtons.put(facet, filter);
            ui.cell(controls, filter, facet == Catalog.Facet.REGION ? 1.4f : 1f);
        }
        orderButton = ui.button("", this::chooseOrder);
        ui.cell(controls, orderButton, 1f);
        clearButton = ui.button("清空筛选", this::clearFilters);
        ui.cell(controls, clearButton, 1f);
        browsePanel.addView(controls);

        LinearLayout status = ui.row();
        status.setGravity(Gravity.CENTER_VERTICAL);
        catalogStatus = ui.text("", 12, MUTED, false);
        catalogStatus.setSingleLine();
        catalogStatus.setEllipsize(TextUtils.TruncateAt.END);
        status.addView(catalogStatus, new LinearLayout.LayoutParams(0, MATCH, 1));
        catalogStatus.setGravity(Gravity.CENTER_VERTICAL);
        retry = ui.button("重试", this::loadNext);
        retry.setTextSize(12);
        retry.setMinHeight(0);
        retry.setMinimumHeight(0);
        retry.setPadding(ui.dp(7), 0, ui.dp(7), 0);
        status.addView(retry, new LinearLayout.LayoutParams(ui.dp(60), MATCH));
        retry.setVisibility(View.INVISIBLE);
        browsePanel.addView(status, new LinearLayout.LayoutParams(MATCH, ui.dp(27)));

        cardList = new PosterGrid(this, ui, images);
        grid = cardList.view(6);
        browsePanel.addView(grid, new LinearLayout.LayoutParams(MATCH, 0, 1));
        grid.setOnItemClickListener((parent, view, index, id) -> openDetail(cardList.getItem(index), null));
        grid.setOnScrollListener(new AbsListView.OnScrollListener() {
            @Override public void onScrollStateChanged(AbsListView view, int state) {}

            @Override
            public void onScroll(AbsListView view, int first, int visible, int count) {
                if (mode == 0 && grid.hasFocus() && count > 0 && first + visible >= count - 6
                        && retry.getVisibility() != View.VISIBLE) {
                    grid.post(MainActivity.this::loadNext);
                }
            }
        });
    }

    private void openChannel(Catalog.Channel selected) {
        if (mode == 0 && selected == channel && page > 0) {
            resetToTop();
            return;
        }
        if (channel != selected) {
            filters.clear();
            options.clear();
            order = Catalog.Order.POPULAR;
        }
        channel = selected;
        mode = 0;
        updateTabs();
        setBody(browsePanel);
        reload();
    }

    private void setBody(View view) {
        if (view.getParent() != body) {
            body.removeAllViews();
            body.addView(view, new FrameLayout.LayoutParams(MATCH, MATCH));
        }
    }

    private void resetToTop() {
        grid.setSelection(0);
        channels.get(channel).requestFocus();
    }

    private void updateTabs() {
        for (Catalog.Channel tab : Catalog.Channel.values()) {
            channels.get(tab).setSelected(mode == 0 && tab == channel);
        }
        searchButton.setSelected(mode == 1);
        historyButton.setSelected(mode == 2);
    }

    private void reload() {
        revision++;
        page = 0;
        loading = false;
        hasNext = true;
        cardList.clear();
        catalogTitle.setText(channel.label);
        refreshControls();
        loadNext();
    }

    private void refreshControls() {
        for (Catalog.Facet facet : Catalog.Facet.values()) {
            String current = filters.getOrDefault(facet, "");
            String label = options.getOrDefault(facet, Collections.emptyMap()).getOrDefault(current, current);
            Button button = filterButtons.get(facet);
            button.setText(facet.label + "  " + (label.isEmpty() ? "全部" : label));
            button.setVisibility(options.containsKey(facet) ? View.VISIBLE : View.INVISIBLE);
        }
        orderButton.setText("排序  " + order.label);
        clearButton.setVisibility(options.isEmpty() ? View.INVISIBLE : View.VISIBLE);
    }

    /** 滚到当前结果尾部时自动追加下一批，旧请求不会改写新筛选。 */
    private void loadNext() {
        if (mode != 0 || !hasNext || loading) {
            return;
        }
        int currentRevision = revision;
        int nextPage = page + 1;
        Catalog.Channel currentChannel = channel;
        Catalog.Order currentOrder = order;
        Map<Catalog.Facet, String> selection = new EnumMap<>(filters);
        loading = true;
        retry.setVisibility(View.INVISIBLE);
        catalogStatus.setText(nextPage == 1 ? "正在加载片库…" : "正在加载更多…");
        load(() -> {
            Catalog.Page result = catalog.browse(currentChannel, selection, currentOrder, nextPage);
            searchIndex.remember(result.titles());
            return result;
        }, (result, error) -> {
            if (currentRevision != revision || mode != 0) {
                return;
            }
            loading = false;
            if (result == null) {
                catalogStatus.setText(error);
                retry.setVisibility(View.VISIBLE);
                return;
            }
            page = nextPage;
            hasNext = result.hasNext();
            if (page == 1) {
                options.clear();
                options.putAll(result.facets());
                refreshControls();
            }
            int added = cardList.append(result.titles());
            if (page == 1) {
                grid.setSelection(0);
            }
            catalogStatus.setText(cardList.getCount() == 0 ? "没有符合条件的内容" : "");
            if (hasNext && added == 0) {
                loadNext();
            }
        });
    }

    private void chooseFacet(Catalog.Facet facet) {
        Map<String, String> values = options.get(facet);
        if (values == null || values.isEmpty()) {
            return;
        }
        List<String> keys = new ArrayList<>(values.keySet());
        String selected = filters.getOrDefault(facet, "");
        choose(facet.label, values.values().toArray(new String[0]), keys.indexOf(selected), index -> {
            String value = keys.get(index);
            if (value.isEmpty()) {
                filters.remove(facet);
            } else {
                filters.put(facet, value);
            }
            reload();
        });
    }

    private void chooseOrder() {
        List<Catalog.Order> choices = new ArrayList<>();
        for (Catalog.Order item : Catalog.Order.values()) {
            if (channel != Catalog.Channel.SHORTS || item != Catalog.Order.RATING) {
                choices.add(item);
            }
        }
        String[] labels = choices.stream().map(item -> item.label).toArray(String[]::new);
        choose("排序", labels, choices.indexOf(order), index -> {
            order = choices.get(index);
            reload();
        });
    }

    private void clearFilters() {
        if (!filters.isEmpty()) {
            filters.clear();
            reload();
        }
    }

    void choose(String title, String[] labels, int checked, java.util.function.IntConsumer selection) {
        AlertDialog dialog = new AlertDialog.Builder(this).setTitle(title)
                .setSingleChoiceItems(labels, checked, (popup, index) -> {
                    popup.dismiss();
                    selection.accept(index);
                })
                .setNegativeButton("取消", null).create();
        dialog.show();
        dialog.getListView().requestFocus();
        if (checked >= 0) {
            dialog.getListView().setSelection(checked);
        }
    }

    private void openSearch() {
        mode = 1;
        updateTabs();
        if (searchPane == null) {
            searchPane = new SearchPane(this, ui, catalog, searchIndex, images);
        }
        setBody(searchPane.view);
        if (!indexWarming) {
            indexWarming = true;
            load(() -> {
                if (!searchIndex.hasIndex()) {
                    for (Catalog.Channel item : Catalog.Channel.values()) {
                        try {
                            searchIndex.remember(catalog.browse(item, Collections.emptyMap(), Catalog.Order.POPULAR, 1).titles());
                        } catch (Exception failure) {
                            android.util.Log.i("ATP.Search", "跳过暂时无法读取的频道 " + item.label);
                        }
                    }
                }
                return Boolean.TRUE;
            }, (result, error) -> searchPane.indexReady());
        }
    }

    private void openHistory() {
        mode = 2;
        updateTabs();
        LinearLayout panel = ui.column();
        ui.label(panel, "播放记录");
        PosterGrid cards = new PosterGrid(this, ui, images);
        List<PlaybackHistory.Entry> entries = history.read();
        if (entries.isEmpty()) {
            panel.addView(ui.text("播放过的剧集会出现在这里", 16, MUTED, false));
        } else {
            cards.showHistory(entries);
            GridView list = cards.view(6);
            list.setOnItemClickListener((parent, view, index, id) -> {
                PlaybackHistory.Entry entry = cards.history(index);
                openDetail(entry.title(), entry);
            });
            panel.addView(list, new LinearLayout.LayoutParams(MATCH, 0, 1));
        }
        setBody(panel);
    }

    /** 返回详情后仍能用原线路和同一集继续观看。 */
    void openDetail(Catalog.Title title, PlaybackHistory.Entry record) {
        ScrollView scroll = new ScrollView(this);
        scroll.setVerticalScrollBarEnabled(false);
        scroll.setFillViewport(true);
        LinearLayout content = ui.column();
        content.setPadding(ui.dp(42), ui.dp(22), ui.dp(42), ui.dp(22));
        scroll.addView(content, new ScrollView.LayoutParams(MATCH, WRAP));
        Button back = ui.button("‹ 返回", this::pop);
        content.addView(back, new LinearLayout.LayoutParams(WRAP, WRAP));
        ui.gap(content, 9);

        LinearLayout hero = ui.row();
        ImageView poster = new ImageView(this);
        poster.setBackground(ui.fill(PANEL, 7));
        poster.setClipToOutline(true);
        poster.setScaleType(ImageView.ScaleType.CENTER_CROP);
        images.load(poster, title.poster());
        hero.addView(poster, new LinearLayout.LayoutParams(ui.dp(100), ui.dp(144)));
        LinearLayout summary = ui.column();
        summary.setPadding(ui.dp(15), 0, 0, 0);
        summary.addView(ui.text(title.name(), 25, INK, true));
        ui.gap(summary, 5);
        String rating = title.rating().isEmpty() ? "" : "  ·  豆瓣 " + title.rating();
        TextView tags = ui.text(title.subtitle() + rating, 14, GOLD, false);
        summary.addView(tags);
        ui.gap(summary, 5);
        TextView synopsis = ui.text("", 14, MUTED, false);
        synopsis.setMaxLines(5);
        synopsis.setEllipsize(TextUtils.TruncateAt.END);
        summary.addView(synopsis);
        hero.addView(summary, new LinearLayout.LayoutParams(0, WRAP, 1));
        content.addView(hero);
        ui.gap(content, 12);
        LinearLayout actions = ui.column();
        content.addView(actions);
        push(scroll, back);
        loadDetail(scroll, actions, title, record, tags, synopsis, rating);
    }

    private void loadDetail(ScrollView screen, LinearLayout actions, Catalog.Title title, PlaybackHistory.Entry record,
                            TextView tags, TextView synopsis, String rating) {
        actions.removeAllViews();
        actions.addView(ui.text("正在加载线路与选集…", 16, MUTED, false));
        load(() -> catalog.detail(title), (detail, error) -> {
            if (!contains(screen)) {
                return;
            }
            actions.removeAllViews();
            if (detail == null) {
                actions.addView(ui.text(error, 16, MUTED, false));
                actions.addView(ui.button("重试", () -> loadDetail(screen, actions, title, record, tags, synopsis, rating)));
                return;
            }
            tags.setText(detail.tags().isEmpty() ? title.subtitle() + rating : detail.tags() + rating);
            synopsis.setText(detail.description());
            if (detail.lines().isEmpty()) {
                actions.addView(ui.text("片源当前没有可选剧集", 16, MUTED, false));
                return;
            }
            DetailControls controls = new DetailControls(actions, title, detail);
            PlaybackHistory.Entry prior = record;
            if (prior == null) {
                for (PlaybackHistory.Entry candidate : history.read()) {
                    if (candidate.title().id() == title.id()) {
                        prior = candidate;
                        break;
                    }
                }
            }
            controls.show(prior);
        });
    }

    private final class DetailControls {
        private static final java.util.regex.Pattern DATED_EPISODE =
                java.util.regex.Pattern.compile("^(第\\s*[0-9]{8}\\s*期)\\s*(?=\\S)");
        private final Catalog.Title title;
        private final Catalog.Detail detail;
        private final LinearLayout actions;
        private final LinearLayout episodes = ui.column();
        private final List<Button> buttons = new ArrayList<>();
        private int line = -1;

        DetailControls(LinearLayout actions, Catalog.Title title, Catalog.Detail detail) {
            this.actions = actions;
            this.title = title;
            this.detail = detail;
        }

        void show(PlaybackHistory.Entry prior) {
            if (prior != null && !detail.candidates(prior.episode(), -1).isEmpty()) {
                actions.addView(ui.button("继续观看  ·  " + prior.episode().name(),
                        () -> startPlayer(title, prior.episode(), detail, -1, prior.position())), new LinearLayout.LayoutParams(WRAP, WRAP));
                ui.gap(actions, 10);
            }
            ui.label(actions, "播放线路");
            LinearLayout row = null;
            for (int i = -1; i < detail.lines().size(); i++) {
                if ((i + 1) % 6 == 0) {
                    row = ui.row();
                    actions.addView(row);
                    ui.gap(actions, 5);
                }
                int selected = i;
                String label = i < 0 ? "自动选线" : detail.lines().get(i).name();
                Button item = ui.button(label, () -> {
                    line = selected;
                    episodes();
                });
                buttons.add(item);
                ui.cell(row, item, 1);
                if (i == detail.lines().size() - 1) {
                    fillRow(row, 6);
                }
            }
            ui.gap(actions, 8);
            ui.label(actions, "选集");
            actions.addView(episodes);
            episodes();
        }

        private void episodes() {
            for (int i = 0; i < buttons.size(); i++) {
                buttons.get(i).setSelected(i == line + 1);
            }
            episodes.removeAllViews();
            List<Catalog.Episode> list = detail.lines().get(Math.max(line, 0)).episodes();
            for (int start = 0; start < list.size(); start += 6) {
                LinearLayout row = ui.row();
                for (Catalog.Episode episode : list.subList(start, Math.min(list.size(), start + 6))) {
                    String label = DATED_EPISODE.matcher(episode.name()).replaceFirst("$1\n");
                    Button item = ui.button(label, () -> startPlayer(title, episode, detail, line, 0));
                    item.setContentDescription(episode.name());
                    item.setSingleLine(false);
                    item.setEllipsize(null);
                    ui.cell(row, item, 1);
                }
                fillRow(row, 6);
                episodes.addView(row);
                ui.gap(episodes, 6);
            }
        }
    }

    private void fillRow(LinearLayout row, int columns) {
        while (row.getChildCount() < columns) {
            ui.cell(row, new View(this), 1);
        }
    }

    private void startPlayer(Catalog.Title title, Catalog.Episode episode, Catalog.Detail detail, int line, long time) {
        playback = new PlayerScreen(this, ui, catalog, history, title, episode, detail.candidates(episode, line),
                line < 0, time, probes, this::pop);
        push(playback.view, null);
        playback.start();
    }

    private boolean contains(View view) {
        for (Screen screen : stack) {
            if (screen.view == view) {
                return true;
            }
        }
        return false;
    }

    private void push(View view, View focus) {
        if (!stack.isEmpty()) {
            Screen previous = stack.peek();
            previous.focus = previous.view.findFocus();
            if (previous.focus instanceof GridView list) {
                previous.selection = list.getSelectedItemPosition();
            }
        }
        Screen screen = new Screen(view);
        screen.focus = focus;
        stack.push(screen);
        show(screen);
    }

    private void show(Screen screen) {
        root.removeAllViews();
        root.addView(screen.view, new FrameLayout.LayoutParams(MATCH, MATCH));
        if (screen.focus != null) {
            screen.focus.requestFocus();
            if (screen.focus instanceof GridView list && screen.selection >= 0) {
                list.setSelection(screen.selection);
            }
        }
    }

    private void pop() {
        if (stack.size() <= 1) {
            return;
        }
        if (playback != null && stack.peek().view == playback.view) {
            playback.close();
            playback = null;
        }
        stack.pop();
        show(stack.peek());
    }

    <T> void load(Request<T> request, Reply<T> reply) {
        requests.execute(() -> {
            try {
                T result = request.run();
                runOnUiThread(() -> {
                    if (!isDestroyed()) {
                        reply.show(result, "");
                    }
                });
            } catch (Exception failure) {
                String reason = failure.getMessage();
                String message = reason != null && reason.matches("^[\\p{IsHan}].*") ? reason : "连接片源失败，请检查网络后重试。";
                runOnUiThread(() -> {
                    if (!isDestroyed()) {
                        reply.show(null, message);
                    }
                });
            }
        });
    }

    @Override
    public void onBackPressed() {
        if (playback != null && playback.hideController()) {
            return;
        }
        if (stack.size() > 1) {
            pop();
            return;
        }
        if (mode == 0 && (grid.getFirstVisiblePosition() > 0 || grid.hasFocus())) {
            resetToTop();
        } else if (mode != 0) {
            Button movie = channels.get(Catalog.Channel.MOVIES);
            openChannel(Catalog.Channel.MOVIES);
            movie.requestFocus();
        } else {
            super.onBackPressed();
        }
    }

    @Override
    protected void onStart() {
        super.onStart();
        if (playback != null) {
            playback.foreground();
        }
    }

    @Override
    protected void onStop() {
        if (playback != null) {
            playback.background();
        }
        super.onStop();
    }

    @Override
    protected void onDestroy() {
        if (playback != null) {
            playback.close();
        }
        requests.shutdownNow();
        artwork.shutdownNow();
        probes.shutdownNow();
        super.onDestroy();
    }
}
