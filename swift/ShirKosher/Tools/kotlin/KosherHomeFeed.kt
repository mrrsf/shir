package com.metrolist.shared.kosher

import com.metrolist.shared.model.AlbumItem
import com.metrolist.shared.model.ArtistItem
import com.metrolist.shared.model.HomeSection
import com.metrolist.shared.model.SearchFilter
import com.metrolist.shared.model.SongItem
import com.metrolist.shared.model.YTItem
import com.metrolist.shared.settings.BlockedContent
import com.metrolist.shared.settings.Settings
import com.metrolist.shared.state.GlobalYouTube
import com.metrolist.shared.utils.Logger
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlin.time.Clock
import kotlin.time.ExperimentalTime

/**
 * Fills the home page with kosher music. YouTube's own home feed is built for a general audience, so once the
 * kosher filter removes everything else it is left almost empty. This feed searches popular kosher artists and
 * themes in parallel and builds speed dial, quick picks, themed mixes, albums, artists and "Popular from" shelves.
 * Everything is checked against the kosher list. The last feed is saved so the home page is full straight away
 * on the next launch, and a fresh one is fetched in the background every few hours.
 */
@OptIn(ExperimentalTime::class)
object KosherHomeFeed {
    private const val TAG = "KosherHomeFeed"
    private const val REFRESH_INTERVAL_MS = 6L * 60L * 60L * 1_000L
    private const val RETRY_MS = 60_000L
    private const val ARTISTS_PER_LOAD = 8
    private const val SONGS_PER_ARTIST = 10
    private const val ALBUM_ARTISTS = 5
    private const val VIDEO_ARTISTS = 3
    private const val PARALLEL = 1
    // Wait before the first fetch and space requests out, so the home feed never competes with playback
    // (a burst of ~40 searches at launch made songs take ~25 s to start).
    private const val START_DELAY_MS = 8_000L
    private const val GAP_MS = 700L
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

    /** Themed mixes: a title and the search used to fill it. Only songs by kosher-listed artists get in. */
    private val themes =
        listOf(
            "Shabbos Table" to "shabbos zemiros",
            "Chassidic Classics" to "chassidic songs",
            "Kumzitz" to "kumzitz",
            "Simcha & Wedding Dance" to "jewish wedding dance",
            "Acapella" to "jewish acapella",
            "Classic Hits" to "classic jewish music",
            "Niggunim" to "niggun",
        )

    @Serializable
    data class Content(
        val speedDial: List<YTItem>,
        val quickPicks: List<SongItem>,
        val sections: List<HomeSection>,
        val latestReleases: List<AlbumItem> = emptyList(),
        val featuredAlbums: List<AlbumItem> = emptyList(),
        val topSongs: List<SongItem> = emptyList(),
        val mixes: List<Mix> = emptyList(),
    )

    /** A themed mix: songs found by a theme search, every one by a kosher-listed artist. */
    @Serializable
    data class Mix(
        val title: String,
        val songs: List<SongItem>,
    )

    const val MIX_ID_PREFIX = "shirmix:"

    /** Mixes shown as tiles on the home page, as playlist-like items. */
    fun mixItems(): List<com.metrolist.shared.model.PlaylistItem> =
        state.value?.mixes.orEmpty().mapIndexed { i, mix ->
            com.metrolist.shared.model.PlaylistItem(
                id = MIX_ID_PREFIX + i,
                title = mix.title,
                thumbnail = mix.songs.firstOrNull()?.thumbnail,
                songCount = "${mix.songs.size} songs",
            )
        }

    fun mixSongs(id: String): List<SongItem> =
        id.removePrefix(MIX_ID_PREFIX).toIntOrNull()?.let { state.value?.mixes?.getOrNull(it)?.songs }.orEmpty()

    private val json = Json { ignoreUnknownKeys = true }
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val state = MutableStateFlow<Content?>(null)
    private var loadedAt = 0L
    private var loading = false
    private var lastAttemptAt = 0L
    private var cacheRead = false

    /** Current kosher content (from the saved copy at first), starting a background refresh when due. */
    fun content(): Content? {
        if (!cacheRead) {
            cacheRead = true
            runCatching {
                Settings.shared.kosherHomeFeedCache.takeIf { it.isNotBlank() }?.let {
                    state.value = json.decodeFromString(Content.serializer(), it)
                    loadedAt = Settings.shared.kosherHomeFeedUpdatedAt
                }
            }
        }
        val now = Clock.System.now().toEpochMilliseconds()
        val due = state.value == null || now - loadedAt > REFRESH_INTERVAL_MS
        if (!loading && due && now - lastAttemptAt > RETRY_MS) {
            loading = true
            lastAttemptAt = now
            val hasContent = state.value != null
            scope.launch {
                if (!hasContent) delay(START_DELAY_MS) else delay(START_DELAY_MS * 3)
                load(now)
            }
        }
        return state.value
    }

    private suspend fun searchAll(
        gate: Semaphore,
        query: String,
        filter: SearchFilter,
    ): List<YTItem> =
        gate.withPermit {
            delay(GAP_MS)
            runCatching { GlobalYouTube.repository.searchFiltered(query, filter).items }.getOrDefault(emptyList())
        }

    private suspend fun load(startedAt: Long) {
        try {
            val gate = Semaphore(PARALLEL)
            val names = featuredArtists.shuffled().take(ARTISTS_PER_LOAD)
            val albumNames = featuredArtists.shuffled().take(ALBUM_ARTISTS)
            coroutineScope {
                val artistJobs =
                    names.map { name ->
                        async {
                            val artist =
                                searchAll(gate, name, SearchFilter.ARTIST)
                                    .filterIsInstance<ArtistItem>()
                                    .firstOrNull {
                                        KosherWhitelist.allows(it) &&
                                            KosherWhitelist.normalize(it.title) == KosherWhitelist.normalize(name)
                                    }
                            val songs =
                                searchAll(gate, name, SearchFilter.SONG)
                                    .filterIsInstance<SongItem>()
                                    .filter(KosherWhitelist::allowsSong)
                                    .distinctBy { it.id }
                                    .take(SONGS_PER_ARTIST)
                            Triple(name, artist, songs)
                        }
                    }
                val themeJobs =
                    themes.map { (title, query) ->
                        async {
                            title to
                                searchAll(gate, query, SearchFilter.SONG)
                                    .filterIsInstance<SongItem>()
                                    .filter(KosherWhitelist::allowsSong)
                                    .distinctBy { it.id }
                        }
                    }
                val albumJobs =
                    albumNames.map { name ->
                        async {
                            searchAll(gate, name, SearchFilter.ALBUM)
                                .filterIsInstance<AlbumItem>()
                                .filter { KosherWhitelist.allows(it) }
                                .take(5)
                        }
                    }
                val videoJobs =
                    featuredArtists.shuffled().take(VIDEO_ARTISTS).map { name ->
                        async {
                            searchAll(gate, name, SearchFilter.VIDEO)
                                .filterIsInstance<SongItem>()
                                .filter(KosherWhitelist::allowsSong)
                                .take(4)
                        }
                    }
                val artistResults = artistJobs.awaitAll()
                val themeResults = themeJobs.awaitAll()
                val albums = albumJobs.awaitAll().flatten().distinctBy { it.id }
                val videos = videoJobs.awaitAll().flatten().distinctBy { it.id }.shuffled()
                // Zemer-style "Latest releases": newest albums/singles first.
                val latestReleases = albums.sortedByDescending { it.year?.toIntOrNull() ?: 0 }.take(16)
                val latestIds = latestReleases.take(8).mapTo(hashSetOf()) { it.id }
                val featuredAlbums = albums.filterNot { it.id in latestIds }.shuffled().take(16)

                val artists = artistResults.mapNotNull { it.second }
                val songsByArtist =
                    artistResults.filter { it.third.isNotEmpty() }.map { (name, artist, songs) -> (artist?.title ?: name) to songs }
                if (artists.isEmpty() && songsByArtist.isEmpty()) return@coroutineScope

                // Speed dial alternates artists with each artist's top song, like YouTube's own mix of tiles.
                val speedDial = ArrayList<YTItem>()
                for (i in 0 until maxOf(artists.size, songsByArtist.size)) {
                    artists.getOrNull(i)?.let(speedDial::add)
                    songsByArtist.getOrNull(i)?.second?.firstOrNull()?.let(speedDial::add)
                }
                val quickPicks = songsByArtist.flatMap { it.second.drop(1).take(3) }.shuffled().take(QUICK_PICKS_TARGET)

                val sections = ArrayList<HomeSection>()
                val themeSections =
                    themeResults
                        .filter { it.second.size >= 5 }
                        .map { (title, songs) -> HomeSection(title = title, items = songs.take(20), subtitle = "Shir mix") }
                val popular =
                    songsByArtist.take(4).map { (artistName, songs) -> HomeSection(title = "Popular from $artistName", items = songs) }
                // Order modelled on Zemer's home. Themed mixes are shown as tiles ("Shir Playlists"), not shelves.
                if (artists.size >= 4) sections += HomeSection(title = "Featured artists", items = artists)
                if (featuredAlbums.size >= 4) sections += HomeSection(title = "Featured albums", items = featuredAlbums)
                if (videos.size >= 4) sections += HomeSection(title = "Featured videos", items = videos.take(16))
                popular.forEach(sections::add)
                val mixes = themeSections.map { Mix(it.title, it.items.filterIsInstance<SongItem>()) }
                val topSongs =
                    songsByArtist.flatMap { it.second.take(2) }.distinctBy { it.id }.shuffled().take(20)

                val content =
                    Content(
                        speedDial.distinctBy { it.id }.take(SPEED_DIAL_TARGET),
                        quickPicks,
                        sections,
                        latestReleases = latestReleases,
                        featuredAlbums = featuredAlbums,
                        topSongs = topSongs,
                        mixes = mixes,
                    )
                state.value = content
                loadedAt = startedAt
                runCatching {
                    Settings.shared.kosherHomeFeedCache = json.encodeToString(Content.serializer(), content)
                    Settings.shared.kosherHomeFeedUpdatedAt = startedAt
                }
                Logger.i(TAG, "loaded ${artists.size} artists, ${sections.size} sections")
                // Re-run the home page's content filter, which merges this feed in.
                BlockedContent.contentFiltersChanged()
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Logger.w(TAG, "load failed type=${e::class.simpleName}")
        } finally {
            loading = false
        }
    }
}
