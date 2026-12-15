package com.metrolist.shared.kosher

import com.metrolist.shared.model.SearchFilter
import com.metrolist.shared.model.SearchSummary
import com.metrolist.shared.model.SearchSummaryPage
import com.metrolist.shared.model.SongItem
import com.metrolist.shared.state.GlobalYouTube
import kotlinx.coroutines.CancellationException

/**
 * Makes kosher search useful instead of mostly empty:
 *  - while typing (even one letter) it suggests matching artists from the kosher list
 *  - when a search finds secular songs (which get hidden), it looks for kosher covers / a cappella versions of them
 *  - when nothing kosher is left at all, it shows popular kosher music instead of a blank page
 */
object KosherSearch {
    private val noiseInTitle =
        Regex("""\s*[\(\[][^\)\]]*(official|video|audio|lyric|live|remaster|version|clip|hd|4k)[^\)\]]*[\)\]]""", RegexOption.IGNORE_CASE)

    /** Kosher artist names matching what the user has typed so far, best matches first. */
    fun artistSuggestions(query: String, limit: Int = 6): List<String> {
        if (!KosherWhitelist.enabled) return emptyList()
        val q = KosherWhitelist.normalize(query)
        if (q.isEmpty()) return emptyList()
        val rules = KosherRemoteRules.current()
        val preferred = (rules.trusted + KosherHomeFeed.featuredNames).map(KosherWhitelist::normalize).toSet()
        return (rules.trusted + rules.extraArtists + KosherSeed.artists)
            .asSequence()
            .distinctBy(KosherWhitelist::normalize)
            .filter { KosherWhitelist.allowsArtistName(it) }
            .mapNotNull { name ->
                val n = KosherWhitelist.normalize(name)
                val rank =
                    when {
                        n.startsWith(q) -> 0
                        n.split(' ').any { it.startsWith(q) } -> 1
                        q.length >= 3 && q in n -> 2
                        else -> return@mapNotNull null
                    }
                Triple(name, rank, if (n in preferred) 0 else 1)
            }.sortedWith(compareBy({ it.second }, { it.third }, { it.first.length }))
            .take(limit)
            .map { it.first }
            .toList()
    }

    /**
     * Extra sections to show above the normal (filtered) results: kosher versions of hidden songs, or popular
     * kosher music when nothing is left. Returns the filtered page unchanged when there's nothing to add.
     */
    suspend fun enrich(
        query: String,
        unfiltered: SearchSummaryPage,
        filtered: SearchSummaryPage,
    ): SearchSummaryPage {
        if (!KosherWhitelist.enabled) return filtered
        val shownIds = filtered.summaries.flatMap { s -> s.items.map { it.id } }.toSet()
        val hiddenSongs =
            unfiltered.summaries
                .flatMap { it.items }
                .filterIsInstance<SongItem>()
                .filter { it.id !in shownIds && !KosherWhitelist.isPodcastSong(it) }
        val extra = ArrayList<SearchSummary>()
        if (hiddenSongs.isNotEmpty()) {
            val titles =
                hiddenSongs
                    .map { noiseInTitle.replace(it.title, "").substringBefore(" - ").trim() }
                    .filter { it.length >= 2 }
                    .distinctBy { it.lowercase() }
                    .take(2)
            val versions = ArrayList<SongItem>()
            for (title in titles) {
                for (variant in listOf("$title cover", "$title acapella")) {
                    val songs =
                        try {
                            GlobalYouTube.repository.searchFiltered(variant, SearchFilter.SONG).items
                        } catch (e: CancellationException) {
                            throw e
                        } catch (_: Exception) {
                            emptyList()
                        }
                    versions += songs.filterIsInstance<SongItem>().filter(KosherWhitelist::allowsSong)
                }
            }
            val unique = versions.distinctBy { it.id }.filter { it.id !in shownIds }.take(10)
            if (unique.isNotEmpty()) extra += SearchSummary(title = "Kosher versions", items = unique)
        }
        if (filtered.summaries.isEmpty() && extra.isEmpty()) {
            KosherHomeFeed.content()?.quickPicks?.takeIf { it.isNotEmpty() }?.let {
                extra += SearchSummary(title = "Nothing kosher found for \"$query\". Try these", items = it.take(10))
            }
        }
        if (extra.isEmpty()) return filtered
        // Keep YouTube's top result first if there is one, then our sections, then the rest.
        val top = filtered.summaries.takeWhile { it.isTopResult }
        val rest = filtered.summaries.drop(top.size)
        return filtered.copy(summaries = top + extra + rest)
    }
}
