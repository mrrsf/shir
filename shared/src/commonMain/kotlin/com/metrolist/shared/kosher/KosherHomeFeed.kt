package com.metrolist.shared.kosher

import com.metrolist.shared.model.ArtistItem
import com.metrolist.shared.model.HomeSection
import com.metrolist.shared.model.SearchFilter
import com.metrolist.shared.model.SongItem
import com.metrolist.shared.model.YTItem
import com.metrolist.shared.settings.BlockedContent
import com.metrolist.shared.state.GlobalYouTube
import com.metrolist.shared.utils.Logger
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch
import kotlin.time.Clock
import kotlin.time.ExperimentalTime

/**
 * Fills the home page with kosher music. YouTube's own home feed is built for a general audience, so once the
 * kosher filter removes everything else it is left almost empty. This feed searches a rotating set of popular
 * kosher artists and tops up speed dial, quick picks and a few "Popular from ..." shelves with what it finds.
 */
@OptIn(ExperimentalTime::class)
object KosherHomeFeed {
    private const val TAG = "KosherHomeFeed"
    private const val REFRESH_INTERVAL_MS = 6L * 60L * 60L * 1_000L
    private const val ARTISTS_PER_LOAD = 9
    private const val SONGS_PER_ARTIST = 8
    const val SPEED_DIAL_TARGET = 18
    const val QUICK_PICKS_TARGET = 20

    /** Popular, well-known names; each one is still checked against the kosher list before use. */
    val featuredNames: List<String> get() = featuredArtists

    private val featuredArtists =
        listOf(
            "Avraham Fried", "Yaakov Shwekey", "Mordechai Shapiro", "Benny Friedman", "Ishay Ribo", "Shulem Lemmer",
            "Motty Steinmetz", "Lipa Schmeltzer", "Baruch Levine", "Eitan Katz", "Shloime Gertner", "8th Day",
            "Simcha Leiner", "Beri Weber", "Shmueli Ungar", "Joey Newcomb", "Zusha", "Gad Elbaz", "Nissim Black",
            "Mordechai Ben David", "Dovid Gabay", "Uri Davidi", "Yoni Z", "Ari Hill", "Levy Falkowitz",
            "Akiva Turgeman", "Hanan Ben Ari", "Itzik Dadya", "Abie Rotenberg", "Yossi Green",
        )

    data class Content(
        val speedDial: List<YTItem>,
        val quickPicks: List<SongItem>,
        val sections: List<HomeSection>,
    )

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val state = MutableStateFlow<Content?>(null)
    private var loadedAt = 0L
    private var loading = false
    private var lastAttemptAt = 0L

    /** Current kosher content, starting a background load the first time (and every few hours). */
    fun content(): Content? {
        val now = Clock.System.now().toEpochMilliseconds()
        val due = state.value == null || now - loadedAt > REFRESH_INTERVAL_MS
        if (!loading && due && now - lastAttemptAt > 120_000L) {
            loading = true
            lastAttemptAt = now
            scope.launch { load(now) }
        }
        return state.value
    }

    private suspend fun load(startedAt: Long) {
        try {
            val repository = GlobalYouTube.repository
            val names = featuredArtists.shuffled().take(ARTISTS_PER_LOAD)
            val artists = ArrayList<ArtistItem>()
            val songsByArtist = ArrayList<Pair<String, List<SongItem>>>()
            for (name in names) {
                val artist =
                    runCatching { repository.searchFiltered(name, SearchFilter.ARTIST).items }
                        .getOrDefault(emptyList())
                        .filterIsInstance<ArtistItem>()
                        .firstOrNull { KosherWhitelist.allows(it) && KosherWhitelist.normalize(it.title) == KosherWhitelist.normalize(name) }
                artist?.let(artists::add)
                val songs =
                    runCatching { repository.searchFiltered(name, SearchFilter.SONG).items }
                        .getOrDefault(emptyList())
                        .filterIsInstance<SongItem>()
                        .filter(KosherWhitelist::allowsSong)
                        .distinctBy { it.id }
                        .take(SONGS_PER_ARTIST)
                if (songs.isNotEmpty()) songsByArtist += (artist?.title ?: name) to songs
                delay(300)
            }
            if (artists.isEmpty() && songsByArtist.isEmpty()) return
            // Speed dial alternates artists with each artist's top song, like YouTube's own mix of tiles.
            val speedDial = ArrayList<YTItem>()
            val maxRows = maxOf(artists.size, songsByArtist.size)
            for (i in 0 until maxRows) {
                artists.getOrNull(i)?.let(speedDial::add)
                songsByArtist.getOrNull(i)?.second?.firstOrNull()?.let(speedDial::add)
            }
            val quickPicks =
                songsByArtist.flatMap { it.second.drop(1).take(3) }.shuffled().take(QUICK_PICKS_TARGET)
            val sections =
                songsByArtist.take(4).map { (artistName, songs) ->
                    HomeSection(title = "Popular from $artistName", items = songs)
                }
            state.value = Content(speedDial.distinctBy { it.id }.take(SPEED_DIAL_TARGET), quickPicks, sections)
            loadedAt = startedAt
            Logger.i(TAG, "loaded ${artists.size} artists, ${songsByArtist.sumOf { it.second.size }} songs")
            // Re-run the home page's content filter, which merges this feed in.
            BlockedContent.contentFiltersChanged()
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Logger.w(TAG, "load failed type=${e::class.simpleName}")
        } finally {
            loading = false
        }
    }
}
