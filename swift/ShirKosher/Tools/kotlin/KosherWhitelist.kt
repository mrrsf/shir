package com.metrolist.shared.kosher

import com.metrolist.shared.model.AlbumItem
import com.metrolist.shared.model.ArtistItem
import com.metrolist.shared.model.BrowseItem
import com.metrolist.shared.model.isPodcast
import com.metrolist.shared.model.EpisodeItem
import com.metrolist.shared.model.PlaylistItem
import com.metrolist.shared.model.PodcastItem
import com.metrolist.shared.model.SongItem
import com.metrolist.shared.model.YTItem
import com.metrolist.shared.settings.BlockedContent
import com.metrolist.shared.settings.Settings
import com.metrolist.shared.state.GlobalYouTube
import com.metrolist.shared.utils.Logger
import io.ktor.client.request.get
import io.ktor.client.statement.bodyAsText
import io.ktor.http.isSuccess
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlin.time.Clock
import kotlin.time.ExperimentalTime

/**
 * Kosher artist allow-list. Only artists on the list are shown. Female vocalists are hidden unless the
 * Female Music switch is on. Seeded from [KosherSeed]; refreshed from the Mostly Music public catalog
 * at most once a day (paced, so the store doesn't rate-limit us).
 */
@OptIn(ExperimentalTime::class)
object KosherWhitelist {
    private const val TAG = "KosherWhitelist"
    private const val STORE = "https://mostlyshop.com"
    private const val REFRESH_INTERVAL_MS = 24L * 60L * 60L * 1_000L
    private const val MIN_ARTISTS = 150
    private val json = Json { ignoreUnknownKeys = true }
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)

    private var allowed: Set<String> = emptySet()
    private var female: Set<String> = emptySet()
    private var loaded = false
    private var refreshStarted = false

    val enabled: Boolean get() = Settings.shared.kosherFilterEnabled
    val femaleMusicEnabled: Boolean get() = Settings.shared.kosherFemaleMusic

    fun normalize(raw: String): String {
        val sb = StringBuilder()
        for (c in raw.lowercase()) if (c.isLetterOrDigit() || c == ' ') sb.append(c)
        var s = sb.toString().replace(Regex("\\s+"), " ").trim()
        if (s.startsWith("the ")) s = s.substring(4)
        return s
    }

    // Mostly Music's catalog also lists label/SKU codes ("NATIONAL", "GOLD", "APPLE", "CITY"...) and generic words
    // ("Artists", "Case", "Tours") as "artists". Those would let in secular acts with the same name (e.g.
    // "The National"), so they are never treated as kosher artists.
    private val junkNames =
        setOf(
            "artists", "case", "route", "tours", "heidi", "mona", "acapella", "harmonica", "nostalgia", "deejays",
            "shabbos", "nondrm", "expires and nondrm", "na", "sefer", "skullcandy", "circle", "loop", "y2k", "az",
            "jam", "zing", "olturix", "tellur", "fulminare", "zealot", "chassidic", "breslov", "carlebach",
            "for kids in yiddish", "new kids titles", "chol hamoed special", "concord music", "kosher vids",
        )
    private val keepUpperCase = setOf("MBD", "HASC")

    private fun isCatalogJunk(raw: String): Boolean {
        val t = raw.trim()
        if (t in keepUpperCase) return false
        // All-caps single words are label/SKU codes, not artist names.
        if (t.none { it.isLowerCase() } && t.none { it == ' ' } && t.any { it.isLetter() }) return true
        return normalize(t) in junkNames
    }

    private fun normSet(
        names: Collection<String>,
        dropJunk: Boolean = false,
    ): Set<String> {
        val out = HashSet<String>()
        for (n in names) {
            if (dropJunk && isCatalogJunk(n)) continue
            val v = normalize(n)
            if (v.isNotEmpty()) out.add(v)
        }
        return out
    }

    private fun ensureLoaded() {
        if (loaded) return
        loaded = true
        val cached = Settings.shared.kosherWhitelistCache
        if (cached.isNotBlank() && applyCache(cached)) return
        allowed = normSet(KosherSeed.artists, dropJunk = true)
        female = normSet(KosherSeed.female)
    }

    private fun applyCache(text: String): Boolean =
        try {
            val obj = json.parseToJsonElement(text).jsonObject
            val a = obj["artists"]?.jsonArray?.mapNotNull { it.jsonPrimitive.contentOrNull }.orEmpty()
            val f = obj["female"]?.jsonArray?.mapNotNull { it.jsonPrimitive.contentOrNull }.orEmpty()
            if (a.size < MIN_ARTISTS) {
                false
            } else {
                allowed = normSet(a + KosherSeed.artists, dropJunk = true)
                female = normSet(f + KosherSeed.female)
                true
            }
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            false
        }

    // Admin-controlled lists (KosherRemoteRules), normalized. Rebuilt whenever the rules change.
    private var trusted: Set<String> = emptySet()
    private var blocked: Set<String> = emptySet()
    private var extraAllowed: Set<String> = emptySet()
    private var extraFemale: Set<String> = emptySet()
    private var rulesLoaded = false

    private fun ensureRules() {
        if (rulesLoaded) return
        rulesLoaded = true
        val rules = KosherRemoteRules.current()
        trusted = normSet(rules.trusted)
        blocked = normSet(rules.blocked)
        extraAllowed = normSet(rules.extraArtists)
        extraFemale = normSet(rules.extraFemale)
    }

    /** Called by KosherRemoteRules after it downloads new rules. */
    fun rulesChanged() {
        rulesLoaded = false
    }

    private fun prepare() {
        ensureLoaded()
        ensureRules()
        KosherRemoteRules.refreshIfDue()
        KosherHomeFeed.content() // start (or load the saved) kosher home feed as early as possible
        if (!refreshStarted) {
            refreshStarted = true
            scope.launch { refresh(force = false) }
        }
    }

    private fun isFemale(n: String): Boolean = n in female || n in extraFemale

    private fun isListed(n: String): Boolean = n in allowed || n in extraAllowed || n in trusted

    /**
     * Song/album rule:
     *  1. any "never allow" artist -> blocked (beats everything)
     *  2. any female vocalist while Female Music is off -> blocked
     *  3. any trusted artist -> allowed, even if a co-artist isn't on the list
     *  4. otherwise EVERY credited artist must be on the kosher list (female ones count when Female Music is on)
     */
    private fun namesAllowed(names: List<String>): Boolean {
        val norm = names.map(::normalize).filter { it.isNotEmpty() }.distinct()
        if (norm.isEmpty()) return false
        if (norm.any { it in blocked }) return false
        if (!femaleMusicEnabled && norm.any(::isFemale)) return false
        if (norm.any { it in trusted }) return true
        return norm.all { isListed(it) || (femaleMusicEnabled && isFemale(it)) }
    }

    /** True if an artist with this name may be shown (used for search suggestions). */
    fun allowsArtistName(name: String): Boolean {
        if (!enabled) return true
        prepare()
        return namesAllowed(listOf(name))
    }

    fun isPodcastSong(song: SongItem): Boolean =
        song.podcastId != null || song.musicVideoType == "MUSIC_VIDEO_TYPE_PODCAST_EPISODE"

    fun allowsSong(song: SongItem): Boolean {
        if (!enabled || song.isLocal || song.isUploaded) return true
        if (isPodcastSong(song)) return false
        prepare()
        // Judge by the credited artists; the canonical list is only a fallback (it can spell names differently,
        // which would wrongly fail the every-artist rule).
        val credited = song.artists.map { it.name }.ifEmpty { song.canonicalArtists.orEmpty().map { it.name } }
        return namesAllowed(credited)
    }

    /** True if this item should be shown under the current kosher settings. */
    fun allows(item: YTItem): Boolean {
        if (!enabled) return true
        return when (item) {
            is SongItem -> allowsSong(item)
            is ArtistItem -> { prepare(); namesAllowed(listOf(item.title)) }
            is AlbumItem -> { prepare(); namesAllowed(item.artists.map { it.name }) }
            is PodcastItem, is EpisodeItem -> false
            is PlaylistItem -> allowsPlaylist(item)
            is BrowseItem -> !item.isPodcast
            else -> true // moods/genres browse items: whatever they open is filtered on its own
        }
    }

    /**
     * The user's own playlists always show (their songs are still filtered one by one). Other playlists,
     * including YouTube's own editorial mixes, only show when their creator is on the kosher list.
     */
    fun allowsPlaylist(item: PlaylistItem): Boolean {
        if (!enabled || item.isLocal || item.isEditable || item.libraryAddedAt != null) return true
        if (item.id == "LM" || item.id == "SE") return true // Liked Music / Episodes for Later
        prepare()
        val author = item.author?.takeIf { it.isNotBlank() } ?: return false
        return namesAllowed(author.split(",", "&", " x ", " and ").map { it.trim() })
    }

    suspend fun refresh(force: Boolean = false) {
        val now = Clock.System.now().toEpochMilliseconds()
        if (!force && Settings.shared.kosherWhitelistCache.isNotBlank() &&
            now - Settings.shared.kosherWhitelistUpdatedAt < REFRESH_INTERVAL_MS
        ) return
        try {
            val titles = collect("$STORE/collections.json?limit=250", "collections", "title", maxPages = 10)
            val vendors = collect("$STORE/products.json?limit=250", "products", "vendor", maxPages = 40)
            val femaleVendors =
                collect("$STORE/collections/female-vocalists/products.json?limit=250", "products", "vendor", maxPages = 5)
            val artists = (titles + vendors).map { it.trim() }.filter(::looksLikeArtist).distinct()
            if (artists.size < MIN_ARTISTS) return // a bad fetch must never shrink the list
            val femaleNames = femaleVendors.map { it.trim() }.filter(::looksLikeArtist).distinct()
            val cache =
                JsonObject(
                    mapOf(
                        "artists" to JsonArray(artists.map { JsonPrimitive(it) }),
                        "female" to JsonArray(femaleNames.map { JsonPrimitive(it) }),
                    ),
                ).toString()
            Settings.shared.kosherWhitelistCache = cache
            Settings.shared.kosherWhitelistUpdatedAt = now
            applyCache(cache)
            BlockedContent.contentFiltersChanged()
            Logger.i(TAG, "refreshed: ${artists.size} artists, ${femaleNames.size} female")
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Logger.w(TAG, "refresh failed type=${e::class.simpleName}")
        }
    }

    /** Pages a Shopify list endpoint politely; stops (keeping what it has) when the store says no. */
    private suspend fun collect(base: String, listKey: String, field: String, maxPages: Int): List<String> {
        val out = ArrayList<String>()
        for (page in 1..maxPages) {
            val arr = fetchArray("$base&page=$page", listKey) ?: break
            if (arr.isEmpty()) break
            for (el in arr) {
                (el as? JsonObject)?.get(field)?.jsonPrimitive?.contentOrNull?.let { out.add(it) }
            }
            delay(1_500)
        }
        return out
    }

    private suspend fun fetchArray(url: String, key: String): JsonArray? {
        repeat(3) { attempt ->
            val response = GlobalYouTube.client.get(url)
            if (response.status.value == 429) {
                delay(8_000L * (attempt + 1))
                return@repeat
            }
            if (!response.status.isSuccess()) return null
            return json.parseToJsonElement(response.bodyAsText()).jsonObject[key]?.jsonArray ?: JsonArray(emptyList())
        }
        return null
    }

    private val labelMarkers = listOf(
        "production", "studio", " films", "graphic", "entertainment", " media", "samvix", "toveedo", "iceberg",
        "greentec", "goldstar", "naki radio", " zing", "shazak", "cchf", "bonei olam", "chofetz chaim",
        "project inspire", "torah umesorah", "aderet", "sameach", "regal", "chazak", "neuhaus", "singular",
        "dream catch", "double m", "factor", "morah music", "zichron", "mostlymusic", "mostly music", "garbose",
        "kol neshama", "limelight", "mrm music", "menucha", "hachai", "judaica press", "artscroll", "israel bookshop",
    )
    private val categoryMarkers = listOf(
        "book", "novel", "thriller", "dvd", " cd ", "mp3", "usb", "video", "player", "speaker", "charger", "cable",
        "headphone", "earphone", "microphone", "memory", "flash drive", "flashlight", "playjector", "electronic",
        "blowout", "featured", "assorted", " section", " new ", "newly", "popular ", " top ", "pre-order",
        "coming soon", "wholesale", "daily deal", "cyber", "black friday", "gift card", "cross-sell", "one product",
        "test ", "available", "owned by", " singles", "single song", "single cover", "sheet music", "songbook",
        "playbook", "playback", " services", " tours", "digital album", "download", "chanuk", "pesach", "passover",
        "succos", "sukkos", "sukkah", "shavuos", "purim", "lag baomer", "lag ba", "tisha", "rosh hashana",
        "yom kippur", "three weeks", "tu b", "shabbos ", "wedding", "holiday", "seasonal", "midwinter", "mid winter",
        "fall sale", "toys", "fitness", "workout", "comedy", "humor", "documentar", "concert", "musical", "parenting",
        "halacha", "history", "holocaust", "inspiration", "middos", "biography", "cookbook", "haggad", "megil",
        "pirkei", "parsha", "torah related", "torah/tanach", "torah live", " program", "rental", "wonders",
        "products", "owned", "album download", "niflaos", "shape kosher", "short stories", "tween", "teen novel",
        "stage of life", "living torah", "museum", "endnote", "emunah", "eternity", "growth", "grovais", "growise",
        "portable",
    )
    private val categoryExact = setOf(
        "music", "audio", "videos", "all", "free", "english", "yiddish", "israeli", "israel", "kosher", "children",
        "childrens videos", "children books", "comics", "instrumental", "instrumental music", "dance/fitness",
        "female music", "female vocalists", "solo artists", "services", "new", "fitness", "humor sale",
        "high holidays", "holidays", "weddings +", "womens only", "womens performances", "women's cinema",
        "mp3 collections", "mp3 players", "usb collections", "video downloads", "video rentals", "digital album",
        "one product", "test collection", "audio books", "nigun music", "naki radio", "groups", "choirs", "cantorial",
        "sephardic/ladino", "klezmer/jazz", "yiddish music", "yiddish concerts", "hebrew videos", "kids titles",
        "boys only", "on sale", "new albums", "audio book",
    )

    private fun looksLikeArtist(name: String): Boolean {
        val t = name.trim().lowercase()
        if (t.length < 2 || t in categoryExact) return false
        if (categoryMarkers.any { it in t }) return false
        if (labelMarkers.any { it in t }) return false
        return true
    }
}
