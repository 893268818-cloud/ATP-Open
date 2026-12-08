package app.atp.player.androidtv;

import android.content.Context;
import android.content.SharedPreferences;

import org.json.JSONArray;
import org.json.JSONObject;

import java.net.URI;
import java.util.ArrayList;
import java.util.List;

/** 以影片和完整集名保存本机记录，换线路后仍然是同一集。 */
final class PlaybackHistory {
    record Entry(Catalog.Title title, Catalog.Episode episode, long position) {}

    private final SharedPreferences preferences;

    PlaybackHistory(Context context) {
        preferences = context.getSharedPreferences("atp-tv-history", Context.MODE_PRIVATE);
    }

    List<Entry> read() {
        List<Entry> entries = new ArrayList<>();
        try {
            JSONArray data = new JSONArray(preferences.getString("entries", "[]"));
            for (int i = 0; i < data.length(); i++) {
                JSONObject entry = data.getJSONObject(i);
                entries.add(new Entry(SearchIndex.readTitle(entry.getJSONObject("title")),
                        new Catalog.Episode(URI.create(entry.getString("address")), entry.getString("episode")),
                        entry.getLong("position")));
            }
        } catch (Exception ignored) {
            // 保留能读取的历史条目。
        }
        return entries;
    }

    void save(Catalog.Title title, Catalog.Episode episode, long position) {
        try {
            JSONArray data = new JSONArray();
            data.put(write(new Entry(title, episode, position)));
            for (Entry entry : read()) {
                if (data.length() >= 60) {
                    break;
                }
                if (entry.title().id() != title.id() || !entry.episode().identity().equals(episode.identity())) {
                    data.put(write(entry));
                }
            }
            preferences.edit().putString("entries", data.toString()).apply();
        } catch (Exception ignored) {
            // 保持原有播放历史可用。
        }
    }

    private static JSONObject write(Entry entry) throws Exception {
        return new JSONObject().put("title", SearchIndex.writeTitle(entry.title()))
                .put("address", entry.episode().address().toString()).put("episode", entry.episode().name())
                .put("position", entry.position());
    }
}
