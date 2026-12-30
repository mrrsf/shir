import com.shirmusic.app.*
import kotlin.test.*

/** Nothing anybody adds or removes on one phone may be undone by another. */
class MergeTest {
    private fun t(id: String) = Track(id, id); private fun s(vararg l: String, p: List<Playlist> = emptyList()) = Snapshot(liked = l.map(::t), playlists = p)
    private fun ids(s: Snapshot) = s.liked.map { it.id }
    @Test fun bothAdd() = assertEquals(listOf("mine", "theirs", "a"), ids(Merge.snapshots(s("a"), s("mine", "a"), s("theirs", "a"))))
    @Test fun oneRemovesOneAdds() { assertEquals(listOf("new", "b"), ids(Merge.snapshots(s("a", "b"), s("b"), s("new", "a", "b")))); assertEquals(listOf("new", "b"), ids(Merge.snapshots(s("a", "b"), s("new", "a", "b"), s("b")))) }
    @Test fun nothingHere() = assertEquals(listOf("x", "a"), ids(Merge.snapshots(s("a"), s("a"), s("x", "a"))))
    @Test fun nothingThere() = assertEquals(listOf("b", "a"), ids(Merge.snapshots(s("a", "b"), s("b", "a"), s("a", "b"))))
    @Test fun samePlaylistBothSides() {
        val b = Playlist("P", "Shabbos", listOf(t("1"), t("2"))); val m = b.copy(name = "Friday night", tracks = listOf(t("1"), t("2"), t("3"))); val r = b.copy(tracks = listOf(t("2"), t("4")), mix = true)
        val p = Merge.snapshots(s(p = listOf(b)), s(p = listOf(m)), s(p = listOf(r))).playlists.single(); assertEquals("Friday night", p.name); assertEquals(true, p.mix); assertEquals(setOf("2", "3", "4"), p.tracks.map { it.id }.toSet())
    }
    @Test fun deletedPlaylistStaysDeleted() { val b = Playlist("P", "x"); assertTrue(Merge.snapshots(s(p = listOf(b)), s(), s("n", p = listOf(b))).playlists.isEmpty()) }
    /** What the iPhone writes is read, and what's written has everything the iPhone needs. */
    @Test fun iPhoneFormat() {
        val iphone = """{"liked":[{"id":"abcdefghijk","title":"שיר","artists":[{"name":"Ishay Ribo","id":"UC1"}],"thumb":"","duration":200,"videoType":"song"}],"playlists":[{"id":"A-B","name":"L","tracks":[],"mix":true,"joins":{"a|b":"fade"},"weekly":1.5}],"downloads":[],"recent":[],"followed":[],"searches":[{"kind":"query","id":"q:x","title":"x","subtitle":"","thumb":""}]}"""
        val s = json.decodeFromString<Snapshot>(iphone); assertEquals("Ishay Ribo", s.liked[0].artistLine)
        val out = json.encodeToString(Snapshot.serializer(), s); assertEquals(s, json.decodeFromString<Snapshot>(out))
        listOf("\"thumb\":\"\"", "\"duration\":200", "\"joins\"", "\"weekly\":1.5", "\"subtitle\":\"\"", "\"searches\"", "\"followed\":[]").forEach { assertTrue(it in out, it) }; assertFalse("null" in out)
    }
    @Test fun lyrics() { val l = Lrc.parse("[ar:x]\n[00:12.50]Hello <00:13.00>there\n[00:05]First\n[01:00.00][02:00.00]Twice"); assertEquals(listOf(5.0, 12.5, 60.0, 120.0), l.map { it.t }); assertEquals("Hello there", l[1].text) }
    @Test fun covers() { assertEquals("https://i.ytimg.com/vi/abcdefghijk/hq720.jpg", artUrl("https://i.ytimg.com/vi/abcdefghijk/mqdefault.jpg")); assertEquals("https://lh3.googleusercontent.com/x=w544-h544-l90-rj", artUrl("https://lh3.googleusercontent.com/x=w60-h60-l90-rj")); assertNull(artUrl("")) }
    /** An album from 2020 added on the admin page today isn't a new release. */
    @Test fun oldAlbumIsNotNews() { val today = System.currentTimeMillis().toDouble(); val a = Uploads.Album("MPREup-1", "Whispers of the Heart", addedAt = today)
        assertEquals(today, a.newsAt); assertTrue(a.copy(date = "2020-04-28").newsAt < today - 5 * 365 * 86_400_000.0); assertEquals(today, a.copy(date = "").newsAt) }
}
