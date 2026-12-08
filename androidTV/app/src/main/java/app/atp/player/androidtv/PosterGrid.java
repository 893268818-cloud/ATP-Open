package app.atp.player.androidtv;

import android.content.Context;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.graphics.Color;
import android.text.TextUtils;
import android.util.LruCache;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.widget.BaseAdapter;
import android.widget.FrameLayout;
import android.widget.GridView;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.TextView;

import java.io.BufferedInputStream;
import java.net.URL;
import java.net.URLConnection;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ExecutorService;

import static app.atp.player.androidtv.TvUi.*;

/** 海报列表只创建可见的卡片，追加下一页时保留原有影片 ID。 */
final class PosterGrid extends BaseAdapter {
    private final List<Catalog.Title> cards = new ArrayList<>();
    private final Map<Catalog.Title, PlaybackHistory.Entry> history = new LinkedHashMap<>();
    private final Context context;
    private final TvUi ui;
    private final Images images;

    PosterGrid(Context context, TvUi ui, Images images) {
        this.context = context;
        this.ui = ui;
        this.images = images;
    }

    GridView view(int columns) {
        GridView grid = new GridView(context);
        grid.setNumColumns(columns);
        grid.setVerticalSpacing(ui.dp(8));
        grid.setHorizontalSpacing(ui.dp(8));
        grid.setStretchMode(GridView.STRETCH_COLUMN_WIDTH);
        grid.setSelector(ui.posterSelector());
        grid.setDrawSelectorOnTop(true);
        grid.setVerticalScrollBarEnabled(false);
        grid.setClipToPadding(false);
        grid.setAdapter(this);
        return grid;
    }

    void clear() {
        cards.clear();
        history.clear();
        notifyDataSetChanged();
    }

    int append(List<Catalog.Title> next) {
        int before = cards.size();
        java.util.Set<Long> seen = new java.util.HashSet<>();
        for (Catalog.Title card : cards) {
            seen.add(card.id());
        }
        for (Catalog.Title card : next) {
            if (seen.add(card.id())) {
                cards.add(card);
            }
        }
        notifyDataSetChanged();
        return cards.size() - before;
    }

    PlaybackHistory.Entry history(int position) {
        return history.get(cards.get(position));
    }

    void showHistory(List<PlaybackHistory.Entry> entries) {
        cards.clear();
        history.clear();
        long id = 0;
        for (PlaybackHistory.Entry entry : entries) {
            Catalog.Title title = entry.title();
            Catalog.Title card = new Catalog.Title(--id, title.name(), title.poster(),
                    entry.episode().name(), title.rating());
            cards.add(card);
            history.put(card, entry);
        }
        notifyDataSetChanged();
    }

    @Override public int getCount() { return cards.size(); }
    @Override public Catalog.Title getItem(int position) { return cards.get(position); }
    @Override public long getItemId(int position) { return cards.get(position).id(); }
    @Override public boolean hasStableIds() { return true; }

    @Override
    public View getView(int position, View reusable, ViewGroup parent) {
        Card card = reusable instanceof Card ? (Card) reusable : new Card();
        Catalog.Title title = getItem(position);
        card.name.setText(title.name());
        card.subtitle.setText(title.subtitle());
        card.score.setText(title.rating().isEmpty() ? "" : "豆瓣 " + title.rating());
        card.score.setVisibility(title.rating().isEmpty() ? View.GONE : View.VISIBLE);
        card.setContentDescription(title.name() + " " + title.subtitle() + " " + card.score.getText());
        images.load(card.image, title.poster());
        return card;
    }

    private final class Card extends LinearLayout {
        private final ImageView image;
        private final TextView score;
        private final TextView name;
        private final TextView subtitle;

        Card() {
            super(context);
            setOrientation(VERTICAL);
            setPadding(ui.dp(5), ui.dp(5), ui.dp(5), ui.dp(4));
            setLayoutParams(new android.widget.AbsListView.LayoutParams(MATCH, WRAP));
            FrameLayout poster = new FrameLayout(context) {
                @Override
                protected void onMeasure(int widthMeasureSpec, int heightMeasureSpec) {
                    int width = MeasureSpec.getSize(widthMeasureSpec);
                    int height = Math.max(ui.dp(90), Math.round(width * 1.42f));
                    super.onMeasure(widthMeasureSpec, MeasureSpec.makeMeasureSpec(height, MeasureSpec.EXACTLY));
                }
            };
            poster.setBackground(ui.fill(PANEL, 6));
            poster.setClipToOutline(true);
            addView(poster, new LayoutParams(MATCH, WRAP));
            image = new ImageView(context);
            image.setScaleType(ImageView.ScaleType.CENTER_CROP);
            image.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
            poster.addView(image, new FrameLayout.LayoutParams(MATCH, MATCH));
            score = new TextView(context) {
                private final android.graphics.Rect glyphs = new android.graphics.Rect();

                @Override
                protected void onDraw(android.graphics.Canvas canvas) {
                    String value = getText().toString();
                    if (!value.isEmpty()) {
                        getPaint().getTextBounds(value, 0, value.length(), glyphs);
                        getPaint().setColor(getCurrentTextColor());
                        canvas.drawText(value, getWidth() / 2f - glyphs.exactCenterX(),
                                getHeight() / 2f - glyphs.exactCenterY(), getPaint());
                    }
                }
            };
            score.setTextColor(Color.WHITE);
            score.setTextSize(10);
            score.setTypeface(android.graphics.Typeface.DEFAULT, android.graphics.Typeface.BOLD);
            score.setBackground(ui.fill(0xde101216, 4));
            score.setGravity(Gravity.CENTER);
            score.setPadding(ui.dp(5), ui.dp(3), ui.dp(5), ui.dp(3));
            FrameLayout.LayoutParams badge = new FrameLayout.LayoutParams(WRAP, WRAP, Gravity.TOP | Gravity.END);
            badge.setMargins(0, ui.dp(5), ui.dp(5), 0);
            poster.addView(score, badge);
            name = ui.text("", 14, INK, true);
            name.setLines(2);
            name.setEllipsize(TextUtils.TruncateAt.END);
            name.setGravity(Gravity.TOP);
            LinearLayout.LayoutParams title = new LayoutParams(MATCH, WRAP);
            title.topMargin = ui.dp(5);
            addView(name, title);
            subtitle = ui.text("", 11, MUTED, false);
            subtitle.setMaxLines(1);
            subtitle.setEllipsize(TextUtils.TruncateAt.END);
            addView(subtitle, new LayoutParams(MATCH, WRAP));
        }
    }

    /** 只读取 HTTPS 海报，按电视卡片大小解码，复用视图时丢弃旧结果。 */
    static final class Images {
        private final ExecutorService executor;
        private final LruCache<String, Bitmap> cache = new LruCache<>(20 * 1024 * 1024) {
            @Override protected int sizeOf(String url, Bitmap bitmap) { return bitmap.getByteCount(); }
        };

        Images(ExecutorService executor) {
            this.executor = executor;
        }

        void load(ImageView target, String address) {
            target.setTag(address);
            target.setImageBitmap(null);
            if (!address.startsWith("https://")) {
                return;
            }
            Bitmap cached = cache.get(address);
            if (cached != null) {
                target.setImageBitmap(cached);
                return;
            }
            executor.execute(() -> {
                if (!address.equals(target.getTag())) {
                    return;
                }
                try {
                    URLConnection connection = new URL(address).openConnection();
                    connection.setConnectTimeout(5000);
                    connection.setReadTimeout(5000);
                    connection.setRequestProperty("User-Agent", Catalog.USER_AGENT);
                    Bitmap bitmap;
                    try (BufferedInputStream source = new BufferedInputStream(connection.getInputStream())) {
                        source.mark(2_500_000);
                        BitmapFactory.Options opts = new BitmapFactory.Options();
                        opts.inJustDecodeBounds = true;
                        BitmapFactory.decodeStream(source, null, opts);
                        source.reset();
                        opts.inJustDecodeBounds = false;
                        opts.inSampleSize = 1;
                        while (opts.outWidth / opts.inSampleSize > 700 || opts.outHeight / opts.inSampleSize > 1000) {
                            opts.inSampleSize *= 2;
                        }
                        bitmap = BitmapFactory.decodeStream(source, null, opts);
                    }
                    if (bitmap != null) {
                        cache.put(address, bitmap);
                        target.post(() -> {
                            if (address.equals(target.getTag())) {
                                target.setImageBitmap(bitmap);
                            }
                        });
                    }
                } catch (Exception ignored) {
                    // 片源海报加载失败时保留背景和片名。
                }
            });
        }
    }
}
