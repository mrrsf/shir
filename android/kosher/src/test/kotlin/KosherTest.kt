import com.shirmusic.kosher.*
import kotlinx.serialization.json.*
import kotlin.test.*

/** The iPhone filter's own test cases, run against this one. */
class KosherTest {
    private fun load(n: String) = Json.parseToJsonElement(javaClass.getResource("/$n.json")!!.readText()).jsonObject
    private val cases = load("cases"); private val want = load("expected")
    private fun JsonElement.s() = jsonPrimitive.content
    private fun strings(k: String, o: JsonObject = cases) = o[k]!!.jsonArray.map { it.s() }
    private fun bools(k: String) = want[k]!!.jsonArray.map { it.jsonPrimitive.boolean }
    private fun rules(e: JsonElement): KosherRules.Rules { if (e is JsonPrimitive) return KosherRules.defaults
        val o = e.jsonObject; return KosherRules.Rules(strings("trusted", o), strings("blocked", o), strings("extraArtists", o), strings("extraFemale", o), o["adminPasswordHash"]!!.s()) }
    private fun filter(r: KosherRules.Rules, female: Boolean = false, identity: Boolean = false): KosherWhitelist {
        val s = MemorySettings(); s.set("kosherRemoteRulesCache", Json.encodeToString(KosherRules.Rules.serializer(), r))
        return KosherWhitelist(s, { error("offline") }).apply { femaleMusic = female; checkIdentity = identity }
    }
    @Test fun normalize() { strings("normalize").zip(strings("normalize", want)).forEach { (i, w) -> assertEquals(w, KosherWhitelist.normalize(i), i) } }
    @Test fun junk() { strings("junk").zip(bools("junk")).forEach { (i, w) -> assertEquals(w, KosherWhitelist.isCatalogJunk(i), i) } }
    @Test fun lists() { val (a, f) = filter(KosherRules.defaults).loaded(); assertEquals(strings("allowedSet", want), a.sorted()); assertEquals(strings("femaleSet", want), f.sorted()) }
    @Test fun looksLikeArtist() { strings("looksLikeArtist").zip(bools("looksLikeArtist")).forEach { (i, w) -> assertEquals(w, KosherWhitelist.looksLikeArtist(i), i) } }
    @Test fun namesAllowed() {
        val c = cases["namesAllowed"]!!.jsonArray; assertTrue(c.size > 50)
        c.zip(bools("namesAllowed")).forEach { (e, w) -> val o = e.jsonObject; assertEquals(w, filter(rules(o["rules"]!!), o["female"]!!.jsonPrimitive.boolean).artistsAllowed(strings("names", o)), "$o") }
    }
    @Test fun firestore() {
        strings("firestore").zip(want["firestore"]!!.jsonArray).forEach { (t, w) ->
            val got = try { KosherRules.parseFirestore(t) } catch (_: Exception) { assertEquals("THROWS", (w as? JsonPrimitive)?.content, t); return@forEach }
            if (w is JsonNull) assertNull(got, t) else assertEquals(rules(w), got, t)
        }
    }
    @Test fun hash() { strings("hash").zip(strings("hash", want)).forEach { (i, w) -> assertEquals(w, KosherRules.hashPassword(i)) } }
    @Test fun suggestions() {
        cases["suggestions"]!!.jsonArray.zip(want["suggestions"]!!.jsonArray).forEach { (e, w) -> val o = e.jsonObject
            assertEquals(w.jsonArray.map { it.s() }, KosherSearch.Index(filter(KosherRules.defaults, o["female"]!!.jsonPrimitive.boolean)).suggest(o["query"]!!.s(), o["limit"]!!.jsonPrimitive.int), "$o") }
    }
    @Test fun blockedSongs() { val w = filter(KosherRules.defaults.copy(blockedSongs = listOf("bad")))
        assertFalse(w.shows(KosherSong("bad", "x", listOf("Avraham Fried")))); assertTrue(w.shows(KosherSong("ok", "x", listOf("Avraham Fried")))) }
    @Test fun sameNameArtists() {
        val r = KosherRules.defaults.copy(extraArtists = listOf("Akiva", "Chaim", "Zusha", "UCaaaaaaaaaaaaaaaaaaaaaa")); val w = filter(r, identity = true)
        val akiva = "UCjgCYlDrW4KfazEah3uT5cA"; fun a(n: String, id: String) = w.allows(KosherArtist(id, n))
        assertTrue(a("Akiva", akiva)); assertTrue(a("עקיבא", akiva)); assertFalse(a("AKIVA", "UCsomebodyelse")); assertFalse(a("akiva", ""))
        assertFalse(a("Chaim", "UCanyone")); assertFalse(a("Chaim", "")); assertTrue(a("Zusha", "UC5rKMtdamiGoJUq4fsKn-pg")); assertTrue(a("Zusha", ""))
        assertTrue(a("Any Name", "UCaaaaaaaaaaaaaaaaaaaaaa")); assertTrue(a("Avraham Fried", "UCwhatever"))
        assertTrue(w.allows(KosherAlbum("a", "אל תעזבי ידיים", listOf("עקיבא"), listOf(akiva)))); assertFalse(w.allows(KosherSong("s", "t", listOf("akiva"), listOf("UCno"))))
        assertTrue(w.allowsName("Akiva")); assertFalse(w.allowsName("Chaim"))
        assertTrue(w.allows(KosherSong("rAqbkJHu1zQ", "Kaveh El Hashem", listOf("RSF"), listOf("")))); assertFalse(w.allows(KosherSong("zS-ioYmsqRU", "The River", listOf("RSF"), listOf("UCjFMRLpJUbBoRD1K56ZlQvQ"))))
        assertFalse(a("RSF", "")); assertFalse(filter(r.copy(blocked = r.blocked + akiva), identity = true).allows(KosherArtist(akiva, "Akiva")))
    }
    @Test fun joinedSpellings() {
        val d = KosherRules.defaults; val w = filter(d.copy(extraArtists = listOf("איתי דוד", "ישי ריבו", "Akiva"), blocked = d.blocked + "זמר חסום", extraFemale = listOf("זמרת אחת")), identity = true)
        fun s(n: String, id: String = "") = w.allows(KosherSong("s", "t", listOf(n), listOf(id)))
        assertTrue(s("ישי ריבו - Ishay Ribo", "UCVYVQD6Qpuvo-Zg_jmjTrkw")); assertTrue(s("איתי דוד - Itay David")); assertTrue(s("Itay David-איתי דוד")); assertTrue(s("Itay David | איתי דוד"))
        assertFalse(s("איתי דוד - Somebody Else")); assertFalse(s("מישהו אחר - Itay David")); assertFalse(s("זמר חסום - Itay David")); assertFalse(s("זמרת אחת - Itay David"))
        assertTrue(s("עקיבא - Akiva", "UCjgCYlDrW4KfazEah3uT5cA")); assertFalse(s("עקיבא - Akiva", "UCsomebodyelse"))
        assertEquals(listOf("Itay David - Topic"), KosherWhitelist.spellings("Itay David - Topic")); assertEquals(listOf("בן-ארי"), KosherWhitelist.spellings("בן-ארי"))
    }
    @Test fun noSingingAndAdminSongs() {
        val w = filter(KosherRules.defaults.copy(allowedSongs = listOf("one"), pickedOnly = listOf("UCmixed")), identity = true)
        assertFalse(w.shows(KosherSong("p", "Tefilla (Piano)", listOf("Avraham Fried")))); assertTrue(w.shows(KosherSong("one", "x", listOf("Nobody Known"), listOf("UCmixed"))))
        assertFalse(w.shows(KosherSong("two", "x", listOf("Avraham Fried"), listOf("UCmixed"))))
    }
    @Test fun homeFeed() {
        val r = (0..4).map { i -> Triple("A$i", KosherArtist("a$i", "Artist $i"), (0..4).map { KosherSong("s$i-$it", "s$i-$it", listOf("A$i")) }) }
        val c = HomeFeed.assemble(r, listOf("Kumzitz" to (0..5).map { KosherSong("k$it", "k$it", listOf("x")) }, "Niggunim" to listOf(KosherSong("n", "n", listOf("x")))),
            listOf(KosherAlbum("al1", "Old", emptyList(), year = "2001"), KosherAlbum("al2", "New", emptyList(), year = "2024")), emptyList(), false)!!
        assertEquals(listOf("a0", "s0-0"), c.speedDial.take(2).map { it.id }); assertEquals(listOf("Kumzitz"), c.mixes.map { it.title }); assertEquals(listOf("al2", "al1"), c.latest.map { it.id })
        assertEquals(listOf("Featured artists", "Popular from Artist 0"), c.sections.take(2).map { it.title })
    }
    private fun feed(works: (String) -> Boolean) = HomeFeed(filter(KosherRules.defaults), MemorySettings()) { q, k ->
        if (!works(q)) error("offline")
        when (k) { HomeFeed.Kind.ARTIST -> HomeFeed.Results(artists = listOf(KosherArtist("a$q", q))); HomeFeed.Kind.ALBUM -> HomeFeed.Results(albums = listOf(KosherAlbum("al$q", q, listOf("Avraham Fried"))))
            else -> HomeFeed.Results(songs = (1..10).map { KosherSong("$q$it", "$q $it", listOf("Avraham Fried")) }) } }
    /** Nobody may see a Home page with two or three singers on it. */
    @Test fun homeHasAllSingers() { kotlinx.coroutines.runBlocking {
        val part = ArrayList<HomeFeed.Content>(); val f = feed { true }; val c = f.load(1, true) { part += it }!!
        assertEquals(1, part.size); assertTrue(part[0].speedDial.count { it.artist != null } >= 7); assertEquals(part[0].speedDial, c.speedDial); assertEquals(part[0].quickPicks, c.quickPicks); assertTrue(c.mixes.size >= 3); assertEquals(c, f.saved())
        val none = feed { false }; assertNull(none.load(1, true) { fail("half a page") }); assertNull(none.saved())
        val few = HomeFeed.featured.take(2).toSet(); assertNull(feed { it in few }.load(1, true) { fail("two singers") })
    } }
}
