package app.atp.player.androidtv;

import org.jsoup.Jsoup;
import org.junit.Test;

import java.util.Arrays;
import java.util.List;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertTrue;

public class CatalogTest {
    @Test
    public void varietyVersionsStayDistinctAcrossLines() throws Exception {
        Catalog.Detail detail = Catalog.parseDetail(Jsoup.parse("""
                <a class="source-item"><span class="source-item-label">线路甲</span></a>
                <a class="source-item"><span class="source-item-label">线路乙</span></a>
                <div class="episode-list">
                  <a class="episode-item" href="/play/8-1-1.html">第20261125期 加更</a>
                  <a class="episode-item" href="/play/8-1-2.html">第20261125期 日落老友局</a>
                  <a class="episode-item" href="/play/9-1-1.html">其他节目</a>
                </div>
                <div class="episode-list">
                  <a class="episode-item" href="/play/8-2-1.html">第20261125期 日落老友局</a>
                  <a class="episode-item" href="/play/8-2-2.html">第20261125期 加更</a>
                </div>
                """), 8);
        assertEquals(2, detail.lines().get(0).episodes().size());
        Catalog.Episode episode = detail.lines().get(0).episodes().get(0);
        assertEquals("第20261125期 加更", episode.name());
        List<Catalog.Candidate> automatic = detail.candidates(episode, -1);
        assertEquals(2, automatic.size());
        assertEquals("/play/8-2-2.html", automatic.get(1).episode().address().getPath());
        assertEquals(Arrays.asList(automatic.get(1)), detail.candidates(episode, 1));
    }

    @Test
    public void alternateLineMustHaveExactlyOneMatchingEpisode() throws Exception {
        Catalog.Detail detail = Catalog.parseDetail(Jsoup.parse("""
                <div class="episode-list">
                  <a class="episode-item" href="/play/8-1-1.html">第０１集</a>
                </div>
                <div class="episode-list">
                  <a class="episode-item" href="/play/8-2-2.html">Episode 1</a>
                </div>
                <div class="episode-list">
                  <a class="episode-item" href="/play/8-3-1.html">第1集</a>
                  <a class="episode-item" href="/play/8-3-2.html">EP01</a>
                </div>
                """), 8);
        Catalog.Episode episode = detail.lines().get(0).episodes().get(0);
        assertEquals(2, detail.candidates(episode, -1).size());
        assertTrue(detail.candidates(episode, 2).isEmpty());
    }
}
