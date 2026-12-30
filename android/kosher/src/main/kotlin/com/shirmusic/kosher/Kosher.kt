package com.shirmusic.kosher

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.*
import java.security.MessageDigest

/** Port of swift/ShirKosher, the filter the iPhone app uses. Keep the two in step: both run the same test cases. */
@Serializable data class KosherSong(
    val id: String, val title: String, val artists: List<String>, val artistIds: List<String> = emptyList(),
    val videoType: String? = null, val thumbnail: String? = null, val album: String? = null, val podcast: Boolean = false,
)
@Serializable data class KosherAlbum(
    val id: String, val title: String, val artists: List<String>, val artistIds: List<String> = emptyList(),
    val year: String? = null, val thumbnail: String? = null, val kind: String? = null,
)
@Serializable data class KosherArtist(val id: String, val title: String, val thumbnail: String? = null)

/** Where the filter keeps its switches and saved lists. */
interface KosherSettings {
    fun get(key: String): String?
    fun set(key: String, value: String?)
}
class MemorySettings : KosherSettings {
    private val m = java.util.concurrent.ConcurrentHashMap<String, String>()
    override fun get(key: String) = m[key]
    override fun set(key: String, value: String?) { if (value == null) m.remove(key) else m[key] = value }
}
/** status code to body */
typealias KosherGet = suspend (String) -> Pair<Int, String>

internal object Bundled {
    private fun read(n: String) = Json.parseToJsonElement(Bundled::class.java.getResourceAsStream("/$n")!!.bufferedReader().readText()).jsonObject
    private fun JsonElement?.strings() = this!!.jsonArray.map { it.jsonPrimitive.content }
    private val seed = read("kosher_seed.json")
    val artists = seed["artists"].strings()
    val female = seed["female"].strings()
    private val identity = read("kosher_ids.json")
    val names: Map<String, List<String>> = identity["names"]!!.jsonObject.mapValues { it.value.strings() }
    val ids = names.values.flatten().toSet()
    val works = identity["works"].strings().toSet()
    private val shared = identity["shared"].strings().toSet()
    private val mistakable = identity["mistakable"].strings().toSet()
    fun isId(s: String) = s.startsWith("UC") && s.length == 24 && ' ' !in s
    fun needsId(n: String) = ' ' !in n || n in shared
    /** Distinctive enough ("zusha") to accept when YouTube writes the name with no link to the artist. */
    fun unmistakable(n: String) = n in names && n !in mistakable && n !in shared
}

/** Rules the admin sets on the Shir admin page. The last good copy is kept if the page can't be reached. */
class KosherRules(private val settings: KosherSettings, private val http: KosherGet) {
    @Serializable data class Rules(
        val trusted: List<String>, val blocked: List<String>, val extraArtists: List<String> = emptyList(),
        val extraFemale: List<String> = emptyList(), val adminPasswordHash: String = "", val blockedSongs: List<String> = emptyList(),
        /** Single songs let in although their credits alone wouldn't be. */
        val allowedSongs: List<String> = emptyList(),
        /** Pages that several singers share: only what's listed shows from them. */
        val pickedOnly: List<String> = emptyList(),
    )
    @Volatile private var cached: Rules? = null
    fun current(): Rules = cached ?: (settings.get(CACHE)?.let(::parseCache) ?: defaults).also { cached = it }

    /** True if the rules changed. */
    suspend fun refresh(): Boolean {
        val r = try {
            val (code, body) = http(URL); if (code !in 200..299) return false
            parseFirestore(body) ?: return false
        } catch (e: CancellationException) { throw e } catch (_: Exception) { return false }
        if (r == current() && settings.get(CACHE) != null) return false
        settings.set(CACHE, json.encodeToString(Rules.serializer(), r)); cached = r
        return true
    }

    companion object {
        const val URL = "https://firestore.googleapis.com/v1/projects/shir-project/databases/(default)/documents/shir/rules"
        private const val CACHE = "kosherRemoteRulesCache"
        private val json = Json { ignoreUnknownKeys = true }
        val defaults = Rules(
            trusted = listOf("Nissim Black", "Ishay Ribo", "Avraham Fried", "Mordechai Ben David", "Yaakov Shwekey", "Benny Friedman",
                "Mordechai Shapiro", "Motty Steinmetz", "Shulem Lemmer", "8th Day", "Eitan Katz", "Baruch Levine"),
            blocked = listOf("Lior Narkis"),
        )
        /** sha256("shir-project:" + password), then sha256 again 20,000 times. Same as the admin page. */
        fun hashPassword(p: String): String {
            val md = MessageDigest.getInstance("SHA-256")
            var b = md.digest(("shir-project:$p").toByteArray()); repeat(20_000) { b = md.digest(b) }
            return b.joinToString("") { "%02x".format(it) }
        }
        /** null when there's no "fields" in it; throws when it reads badly. */
        fun parseFirestore(text: String): Rules? {
            val f = json.parseToJsonElement(text).jsonObject["fields"]?.jsonObject ?: return null
            fun list(k: String): List<String>? = f[k]?.jsonObject?.get("arrayValue")?.jsonObject?.get("values")?.jsonArray
                ?.mapNotNull { it.jsonObject["stringValue"]?.jsonPrimitive?.contentOrNull?.trim() }?.filter { it.isNotEmpty() }
                ?: f[k]?.let { emptyList() }
            return Rules(list("trusted") ?: defaults.trusted, list("blocked") ?: defaults.blocked, list("extraArtists").orEmpty(), list("extraFemale").orEmpty(),
                f["adminPasswordHash"]?.jsonObject?.get("stringValue")?.jsonPrimitive?.contentOrNull.orEmpty(),
                list("blockedSongs").orEmpty(), list("allowedSongs").orEmpty(), list("pickedOnly").orEmpty())
        }
        fun parseCache(t: String): Rules? = try { json.decodeFromString(Rules.serializer(), t) } catch (_: Exception) { null }
    }
}

/** Only listed artists are shown. Female vocalists are hidden unless the Female Music switch is on. */
class KosherWhitelist(private val settings: KosherSettings, private val http: KosherGet, val rules: KosherRules = KosherRules(settings, http)) {
    private class Sets(val allowed: Set<String>, val female: Set<String>, val trusted: Set<String>, val blocked: Set<String>,
                       val extraAllowed: Set<String>, val extraFemale: Set<String>, val okIds: Set<String>, val blockedIds: Set<String>)
    /** Off only in the tests that compare with the first, name-only filter. */
    var checkIdentity = true
    @Volatile private var sets: Sets? = null

    var enabled: Boolean
        get() = settings.get("kosherFilterEnabled") != "false"
        set(v) = settings.set("kosherFilterEnabled", v.toString())
    var femaleMusic: Boolean
        get() = settings.get("kosherFemaleMusic") == "true"
        set(v) = settings.set("kosherFemaleMusic", v.toString())

    private fun sets(): Sets = sets ?: synchronized(this) {
        sets ?: run {
            val shop = settings.get(SHOP)?.let(::readShop); val r = rules.current()
            Sets(normSet((shop?.first.orEmpty()) + Bundled.artists, true), normSet((shop?.second.orEmpty()) + Bundled.female),
                normSet(r.trusted), normSet(r.blocked), normSet(r.extraArtists), normSet(r.extraFemale),
                (r.extraArtists + r.trusted).filter(Bundled::isId).toSet(), r.blocked.filter(Bundled::isId).toSet()).also { sets = it }
        }
    }
    fun rulesChanged() { synchronized(this) { sets = null } }
    internal fun loaded() = sets().let { it.allowed to it.female }

    /**
     * 1. a "never allow" artist blocks it, whatever else is true
     * 2. a female vocalist blocks it while Female Music is off
     * 3. a trusted artist lets it in, even with an unlisted co-artist
     * 4. otherwise every credited artist has to be on the list
     * Names that several singers share only count with an artist ID that was checked by hand.
     * [ids] null = only a name is being asked about; "" = YouTube gave no ID for that credit.
     */
    fun artistsAllowed(credits: List<String>, ids: List<String>? = null): Boolean {
        val s = sets()
        val norm = LinkedHashSet<String>(); val byId = HashSet<String>(); val other = HashSet<String>()
        credits.forEachIndexed { i, raw ->
            val id = ids?.let { it.getOrNull(i) ?: "" }
            for (part in spellings(raw)) {
                val n = normalize(part); if (n.isEmpty()) continue
                norm += n
                if (!checkIdentity) continue
                if (!id.isNullOrEmpty() && id in s.blockedIds) return false
                if (!id.isNullOrEmpty() && (id in Bundled.ids || id in s.okIds)) byId += n
                else if (Bundled.needsId(n)) {
                    if (if (id == null) n !in Bundled.names else !(id.isEmpty() && Bundled.unmistakable(n))) other += n
                }
            }
        }
        if (norm.isEmpty() || norm.any { it in s.blocked }) return false
        fun female(n: String) = n in s.female || n in s.extraFemale
        val femaleOn = femaleMusic
        if (!femaleOn && norm.any(::female)) return false
        if (norm.any { it !in other && it in s.trusted }) return true
        return norm.all { it in byId || (it !in other && (it in s.allowed || it in s.extraAllowed || it in s.trusted)) || (femaleOn && female(it)) }
    }
    fun allowsName(name: String) = !enabled || artistsAllowed(listOf(name))
    fun isBlockedSong(id: String) = id.isNotEmpty() && id in rules.current().blockedSongs
    fun allows(s: KosherSong): Boolean {
        if (!enabled) return true
        if (s.podcast || isBlockedSong(s.id)) return false
        return s.id in Bundled.works || artistsAllowed(s.artists, s.artistIds)
    }
    fun allows(a: KosherAlbum) = !enabled || a.id in Bundled.works || artistsAllowed(a.artists, a.artistIds)
    fun allows(a: KosherArtist) = !enabled || artistsAllowed(listOf(a.title), listOf(a.id))

    // Everything the app shows goes through these, which add the admin's single songs and the "no singing" rule.
    private fun approved(id: String) = id in rules.current().allowedSongs && !isBlockedSong(id)
    private fun mixedUp(artists: List<String>, id: String) = rules.current().pickedOnly.let { p -> p.isNotEmpty() && artists.any { it in p } && !approved(id) && id !in p }
    fun shows(s: KosherSong) = !noVocals(s.title, s.album) && !mixedUp(s.artistIds, s.id) && (approved(s.id) || allows(s))
    fun shows(a: KosherAlbum) = !noVocals(a.title, null) && !mixedUp(a.artistIds, a.id) && allows(a)

    /** Reads the shop's singers again, at most once a day. True if that changed the list. */
    suspend fun refreshShop(now: Long): Boolean {
        if (settings.get(SHOP) != null && now - (settings.get(SHOP_AT)?.toLongOrNull() ?: 0) < 86_400_000) return false
        val titles = collect("$STORE/collections.json?limit=250", "collections", "title", 10)
        val vendors = collect("$STORE/products.json?limit=250", "products", "vendor", 40)
        val women = collect("$STORE/collections/female-vocalists/products.json?limit=250", "products", "vendor", 5)
        val artists = (titles + vendors).map { it.trim() }.filter(::looksLikeArtist).distinct()
        if (artists.size < 150) return false            // a bad answer never shrinks the list
        val female = women.map { it.trim() }.filter(::looksLikeArtist).distinct()
        settings.set(SHOP, buildJsonObject { put("artists", JsonArray(artists.map(::JsonPrimitive))); put("female", JsonArray(female.map(::JsonPrimitive))) }.toString())
        settings.set(SHOP_AT, now.toString()); rulesChanged()
        return true
    }
    private suspend fun collect(base: String, key: String, field: String, pages: Int): List<String> {
        val out = ArrayList<String>()
        for (p in 1..pages) {
            val a = page("$base&page=$p", key); if (a.isNullOrEmpty()) break
            a.forEach { (it as? JsonObject)?.get(field)?.jsonPrimitive?.contentOrNull?.let(out::add) }
            delay(1_500)
        }
        return out
    }
    private suspend fun page(url: String, key: String): JsonArray? {
        repeat(3) { n ->
            val (code, body) = try { http(url) } catch (e: CancellationException) { throw e } catch (_: Exception) { return null }
            if (code == 429) { delay(8_000L * (n + 1)); return@repeat }
            if (code !in 200..299) return null
            return try { Json.parseToJsonElement(body).jsonObject[key]?.jsonArray } catch (_: Exception) { null }
        }
        return null
    }

    companion object {
        private const val STORE = "https://mostlyshop.com"
        private const val SHOP = "kosherWhitelistCache"
        private const val SHOP_AT = "kosherWhitelistUpdatedAt"
        private val spaces = Regex("\\s+")
        private fun readShop(t: String): Pair<List<String>, List<String>>? = try {
            val o = Json.parseToJsonElement(t).jsonObject
            fun l(k: String) = o[k]?.jsonArray?.mapNotNull { it.jsonPrimitive.contentOrNull }.orEmpty()
            if (l("artists").size < 150) null else l("artists") to l("female")
        } catch (_: Exception) { null }

        fun normalize(raw: String): String {
            val b = StringBuilder()
            for (c in raw.lowercase(java.util.Locale.ROOT)) if (c.isLetterOrDigit() || c == ' ') b.append(c)
            val s = b.toString().replace(spaces, " ").trim()
            return if (s.startsWith("the ")) s.substring(4) else s
        }
        fun isCatalogJunk(raw: String): Boolean {
            val t = raw.trim()
            if (t in Lists.keepUpperCase) return false
            if (t.none { it.isLowerCase() } && ' ' !in t && t.any { it.isLetter() }) return true
            return normalize(t) in Lists.junkNames
        }
        internal fun normSet(names: Collection<String>, dropJunk: Boolean = false): Set<String> =
            names.asSequence().filter { !dropJunk || !isCatalogJunk(it) }.map(::normalize).filter { it.isNotEmpty() }.toHashSet()
        fun looksLikeArtist(name: String): Boolean {
            val t = name.trim().lowercase(java.util.Locale.ROOT)
            return t.length >= 2 && t !in Lists.categoryExact && Lists.categoryMarkers.none { it in t } && Lists.labelMarkers.none { it in t }
        }
        /** "איתי דוד - Itay David" is one singer's two spellings; both have to be allowed. Other names with a dash stay whole. */
        fun spellings(name: String): List<String> {
            fun hebrew(s: String) = s.any { it in 'א'..'ת' }
            for (sep in listOf(" - ", " – ", " | ", " / ", "-")) {
                val p = name.split(sep).map { it.trim() }
                if (p.size == 2 && normalize(p[0]).isNotEmpty() && normalize(p[1]).isNotEmpty() && hebrew(p[0]) != hebrew(p[1])) return p
            }
            return listOf(name)
        }
        private val noVocals = Regex("""\b(instrumentals?|karaoke|piano|minus one|playback|backing tracks?|music box|lullab\w*|relax\w*|sleep music|meditation|no vocals|without vocals|key notes)\b|ללא מילים|בלי מילים|כלי נגינה|פסנתר|קריוקי""", RegexOption.IGNORE_CASE)
        /** Piano, karaoke, relaxation and other recordings with no singing. */
        fun noVocals(title: String, album: String?) = noVocals.containsMatchIn(title + " " + (album ?: ""))
    }
}

object KosherSearch {
    /** The allowed names, prepared once, so each typed letter is cheap. */
    class Index(w: KosherWhitelist) {
        private class Row(val name: String, val norm: String, val pref: Int)
        private val rows: List<Row> = if (!w.enabled) emptyList() else {
            val r = w.rules.current(); val liked = (r.trusted + HomeFeed.featured).map(KosherWhitelist::normalize).toSet()
            (r.trusted + r.extraArtists + Bundled.artists).distinctBy(KosherWhitelist::normalize).filter(w::allowsName)
                .map { val n = KosherWhitelist.normalize(it); Row(it, n, if (n in liked) 0 else 1) }
        }
        fun suggest(query: String, limit: Int = 6): List<String> {
            val q = KosherWhitelist.normalize(query); if (q.isEmpty()) return emptyList()
            return rows.mapNotNull { r ->
                val rank = when { r.norm.startsWith(q) -> 0; " $q" in r.norm -> 1; q.length >= 3 && q in r.norm -> 2; else -> return@mapNotNull null }
                r to rank
            }.sortedWith(compareBy({ it.second }, { it.first.pref }, { it.first.name.length })).take(limit).map { it.first.name }
        }
    }
}
