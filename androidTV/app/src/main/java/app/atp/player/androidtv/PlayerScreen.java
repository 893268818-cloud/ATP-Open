package app.atp.player.androidtv;

import android.content.Context;
import android.graphics.Color;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.util.Log;
import android.view.Gravity;
import android.view.View;
import android.view.WindowManager;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.TextView;

import androidx.media3.common.AudioAttributes;
import androidx.media3.common.C;
import androidx.media3.common.MediaItem;
import androidx.media3.common.MimeTypes;
import androidx.media3.common.PlaybackException;
import androidx.media3.common.Player;
import androidx.media3.common.util.UnstableApi;
import androidx.media3.datasource.DefaultHttpDataSource;
import androidx.media3.exoplayer.ExoPlayer;
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory;
import androidx.media3.ui.PlayerView;
import androidx.media3.ui.TrackSelectionDialogBuilder;

import java.net.URI;
import java.util.ArrayList;
import java.util.Collections;
import java.util.HashSet;
import java.util.List;
import java.util.Set;
import java.util.concurrent.ExecutorCompletionService;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.TimeUnit;

import static app.atp.player.androidtv.TvUi.*;

/** 使用一个 Media3 播放器，逐批探测同集线路，失败时按播放进度切换。 */
@UnstableApi
final class PlayerScreen {
    private record Attempt(Catalog.Candidate candidate, Catalog.Stream stream, String error) {}
    private record Selection(List<Catalog.Candidate> rest, Catalog.Stream stream, String error) {}

    private final MainActivity activity;
    private final Catalog catalog;
    private final PlaybackHistory history;
    private final Catalog.Title title;
    private final Catalog.Episode episode;
    private final boolean automatic;
    private final ExecutorService requestPool;
    private final ExecutorService selection = Executors.newSingleThreadExecutor();
    private final Handler handler = new Handler(Looper.getMainLooper());
    private final Set<URI> tried = new HashSet<>();
    private final TvUi ui;
    final FrameLayout view;
    private final PlayerView surface;
    private final TextView message;
    private final TextView playing;
    private final LinearLayout controls;
    private final ExoPlayer player;
    private final Runnable goBack;
    private final Runnable watch = this::watchPlayback;
    private List<Catalog.Candidate> remaining;
    private long position;
    private long lastSaved;
    private long bufferSince = -1;
    private boolean started;
    private boolean rendered;
    private boolean active;
    private boolean closed;
    private boolean selecting;
    private boolean foreground = true;
    private boolean resumeOnForeground;

    PlayerScreen(MainActivity activity, TvUi ui, Catalog catalog, PlaybackHistory history,
                 Catalog.Title title, Catalog.Episode episode, List<Catalog.Candidate> candidates,
                 boolean automatic, long position, ExecutorService requestPool, Runnable goBack) {
        this.activity = activity;
        this.ui = ui;
        this.catalog = catalog;
        this.history = history;
        this.title = title;
        this.episode = episode;
        this.automatic = automatic;
        this.position = position;
        this.remaining = candidates;
        this.requestPool = requestPool;
        this.goBack = goBack;
        view = new FrameLayout(activity);
        view.setBackgroundColor(Color.BLACK);
        view.setKeepScreenOn(true);
        surface = new PlayerView(activity);
        surface.setId(View.generateViewId());
        surface.setShowBuffering(PlayerView.SHOW_BUFFERING_NEVER);
        surface.setControllerShowTimeoutMs(5500);
        surface.setShowSubtitleButton(true);
        surface.setFocusable(true);
        view.addView(surface, new FrameLayout.LayoutParams(MATCH, MATCH));

        DefaultHttpDataSource.Factory http = new DefaultHttpDataSource.Factory().setUserAgent(Catalog.USER_AGENT)
                .setConnectTimeoutMs(7000).setReadTimeoutMs(7000)
                .setDefaultRequestProperties(Collections.singletonMap("Referer", Catalog.BASE.toString()));
        player = new ExoPlayer.Builder(activity)
                .setMediaSourceFactory(new DefaultMediaSourceFactory(activity).setDataSourceFactory(http)).build();
        player.setAudioAttributes(AudioAttributes.DEFAULT, true);
        surface.setPlayer(player);

        controls = ui.column();
        controls.setPadding(ui.dp(38), ui.dp(22), ui.dp(38), 0);
        LinearLayout row = ui.row();
        for (View control : new View[]{
                ui.button("返回选集", goBack),
                ui.button("画质", () -> tracks("画质", C.TRACK_TYPE_VIDEO)),
                ui.button("音轨", () -> tracks("音轨", C.TRACK_TYPE_AUDIO)),
                ui.button("字幕", () -> tracks("字幕", C.TRACK_TYPE_TEXT))
        }) {
            LinearLayout.LayoutParams cell = new LinearLayout.LayoutParams(WRAP, WRAP);
            cell.rightMargin = ui.dp(8);
            row.addView(control, cell);
        }
        playing = ui.text(title.name() + "  ·  " + episode.name(), 16, TvUi.INK, true);
        playing.setBackground(ui.fill(0xc0101216, 7));
        playing.setPadding(ui.dp(10), ui.dp(6), ui.dp(10), ui.dp(6));
        controls.addView(row);
        ui.gap(controls, 8);
        controls.addView(playing, new LinearLayout.LayoutParams(WRAP, WRAP));
        view.addView(controls, new FrameLayout.LayoutParams(MATCH, WRAP, Gravity.TOP));
        surface.setControllerVisibilityListener((PlayerView.ControllerVisibilityListener) visibility ->
                controls.setVisibility(!active || visibility == View.VISIBLE ? View.VISIBLE : View.GONE));

        message = ui.text("", 17, TvUi.INK, false);
        message.setGravity(Gravity.CENTER);
        message.setPadding(ui.dp(16), ui.dp(10), ui.dp(16), ui.dp(10));
        message.setBackground(ui.fill(0xeb171b24, 8));
        view.addView(message, new FrameLayout.LayoutParams(WRAP, WRAP, Gravity.CENTER));

        player.addListener(new Player.Listener() {
            @Override
            public void onPlaybackStateChanged(int state) {
                if (!active || closed) {
                    return;
                }
                if (state == Player.STATE_BUFFERING && player.getPlayWhenReady()) {
                    bufferSince = SystemClock.elapsedRealtime();
                    showMessage("正在缓冲");
                } else if (state == Player.STATE_READY || state == Player.STATE_ENDED) {
                    bufferSince = -1;
                    message.setVisibility(View.GONE);
                }
            }

            @Override
            public void onRenderedFirstFrame() {
                rendered = true;
                recordStart();
            }

            @Override
            public void onIsPlayingChanged(boolean isPlaying) {
                recordStart();
            }

            @Override
            public void onPlayerError(PlaybackException error) {
                if (active && !closed) {
                    Log.i("ATP.Playback", "线路播放失败 " + error.getErrorCodeName());
                    fallback("当前线路无法播放。");
                }
            }
        });
    }

    void start() {
        activity.getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        surface.requestFocus();
        choose();
        handler.postDelayed(watch, 1000);
    }

    private void choose() {
        if (closed || selecting) {
            return;
        }
        selecting = true;
        showMessage(automatic ? "正在检测同集播放线路…" : "正在打开 " + episode.name());
        List<Catalog.Candidate> request = new ArrayList<>(remaining);
        selection.execute(() -> {
            Selection result = select(request);
            handler.post(() -> apply(result));
        });
    }

    private Selection select(List<Catalog.Candidate> candidates) {
        String error = "没有可播放的同集线路。";
        while (!candidates.isEmpty() && !Thread.currentThread().isInterrupted()) {
            int batchSize = automatic ? Math.min(3, candidates.size()) : 1;
            ExecutorCompletionService<Attempt> completion = new ExecutorCompletionService<>(requestPool);
            List<Future<Attempt>> pending = new ArrayList<>();
            for (Catalog.Candidate candidate : new ArrayList<>(candidates.subList(0, batchSize))) {
                pending.add(completion.submit(() -> {
                    try {
                        return new Attempt(candidate, catalog.probe(candidate), "");
                    } catch (Exception failure) {
                        return new Attempt(candidate, null, failure.getMessage());
                    }
                }));
            }
            long deadline = SystemClock.elapsedRealtime() + 12_000;
            try {
                for (int i = 0; i < batchSize; i++) {
                    Future<Attempt> first = completion.poll(Math.max(0, deadline - SystemClock.elapsedRealtime()), TimeUnit.MILLISECONDS);
                    if (first == null) {
                        candidates.subList(0, Math.min(batchSize - i, candidates.size())).clear();
                        error = "线路响应超时。";
                        break;
                    }
                    Attempt attempt = first.get();
                    candidates.remove(attempt.candidate());
                    if (attempt.stream() != null) {
                        return new Selection(candidates, attempt.stream(), "");
                    }
                    if (attempt.error() != null) {
                        error = attempt.error();
                    }
                }
            } catch (InterruptedException cancelled) {
                Thread.currentThread().interrupt();
                break;
            } catch (java.util.concurrent.ExecutionException failure) {
                candidates.clear();
            } finally {
                for (Future<Attempt> task : pending) {
                    task.cancel(true);
                }
            }
        }
        return new Selection(candidates, null, error);
    }

    private void apply(Selection result) {
        if (closed) {
            return;
        }
        selecting = false;
        remaining = result.rest();
        Catalog.Stream stream = result.stream();
        if (stream == null) {
            showMessage(result.error() + "\n可返回选集更换播放线路。");
            controls.setVisibility(View.VISIBLE);
            controls.getChildAt(0).requestFocus();
            return;
        }
        if (!tried.add(stream.uri())) {
            choose();
            return;
        }
        MediaItem.Builder item = new MediaItem.Builder().setUri(stream.uri().toString());
        if (stream.hls()) {
            item.setMimeType(MimeTypes.APPLICATION_M3U8);
        }
        active = true;
        rendered = false;
        playing.setText(title.name() + "  ·  " + episode.name() + "  ·  " + stream.line());
        showMessage((position > 0 ? "正在续播" : "正在打开") + "  ·  " + stream.line());
        player.setMediaItem(item.build(), position);
        player.prepare();
        player.setPlayWhenReady(foreground);
        bufferSince = SystemClock.elapsedRealtime();
    }

    private void fallback(String reason) {
        if (!active) {
            return;
        }
        updatePosition();
        save();
        active = false;
        player.stop();
        bufferSince = -1;
        if (automatic && !remaining.isEmpty()) {
            choose();
        } else {
            showMessage(reason + "\n可返回选集更换播放线路。");
            controls.setVisibility(View.VISIBLE);
        }
    }

    private void watchPlayback() {
        if (closed) {
            return;
        }
        long now = SystemClock.elapsedRealtime();
        if (active && foreground && player.getPlayWhenReady() && player.getPlaybackState() == Player.STATE_BUFFERING) {
            if (bufferSince < 0) {
                bufferSince = now;
            } else if (now - bufferSince >= 10_000) {
                fallback("当前线路长时间缓冲。");
            }
        } else {
            bufferSince = -1;
        }
        if (active && player.isPlaying() && now - lastSaved >= 10_000) {
            updatePosition();
            save();
        }
        handler.postDelayed(watch, 1000);
    }

    private void showMessage(String text) {
        message.setText(text);
        message.setVisibility(View.VISIBLE);
    }

    private void tracks(String label, int type) {
        if (!active || !player.getCurrentTracks().containsType(type)) {
            android.widget.Toast.makeText(activity, "当前线路没有可选的" + label, android.widget.Toast.LENGTH_SHORT).show();
            return;
        }
        new TrackSelectionDialogBuilder((Context) activity, label, player, type)
                .setShowDisableOption(type == C.TRACK_TYPE_TEXT).build().show();
    }

    private void updatePosition() {
        if (active && player.getPlaybackState() != Player.STATE_IDLE) {
            long duration = player.getDuration();
            position = duration > 0 && player.getCurrentPosition() >= duration - 2000 ? 0 : player.getCurrentPosition();
            position = Math.max(0, position);
        }
    }

    private void save() {
        if (started) {
            history.save(title, episode, position);
            lastSaved = SystemClock.elapsedRealtime();
        }
    }

    private void recordStart() {
        if (active && foreground && !closed && !started && rendered && player.isPlaying()) {
            started = true;
            updatePosition();
            save();
        }
    }

    private void pause() {
        updatePosition();
        save();
        player.pause();
    }

    void background() {
        foreground = false;
        resumeOnForeground = selecting || player.getPlayWhenReady();
        pause();
    }

    void foreground() {
        foreground = true;
        if (active && resumeOnForeground) {
            player.play();
        }
        resumeOnForeground = false;
    }

    /** 先收起控制条，再退出播放，和系统电视播放器的返回顺序一致。 */
    boolean hideController() {
        if (active && surface.isControllerFullyVisible()) {
            surface.hideController();
            return true;
        }
        return false;
    }

    void close() {
        if (closed) {
            return;
        }
        pause();
        closed = true;
        handler.removeCallbacksAndMessages(null);
        selection.shutdownNow();
        surface.setPlayer(null);
        player.release();
        activity.getWindow().clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
    }
}
