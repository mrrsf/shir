// Runs the verbatim Kotlin kosher logic (Oracle.kt) over Tests/.../cases.json and writes expected.json.
package com.metrolist.shared.kosher

import kotlinx.serialization.json.*
import java.io.File

private fun strs(e: JsonElement?) = e?.jsonArray?.map { it.jsonPrimitive.content }.orEmpty()
private fun arr(l: List<String>) = JsonArray(l.map(::JsonPrimitive))
private fun rulesJson(r: Rules?): JsonElement =
    if (r == null) JsonNull else buildJsonObject {
        put("trusted", arr(r.trusted)); put("blocked", arr(r.blocked)); put("extraArtists", arr(r.extraArtists))
        put("extraFemale", arr(r.extraFemale)); put("adminPasswordHash", r.adminPasswordHash)
    }
private fun rulesFrom(e: JsonElement, o: Oracle): Rules =
    if (e is JsonPrimitive && e.content == "defaults") o.defaults
    else e.jsonObject.let { Rules(strs(it["trusted"]), strs(it["blocked"]), strs(it["extraArtists"]), strs(it["extraFemale"]), it["adminPasswordHash"]?.jsonPrimitive?.content ?: "") }

fun main(args: Array<String>) {
    val cases = Json.parseToJsonElement(File(args[0]).readText()).jsonObject
    val o = Oracle()
    o.load(o.defaults)
    val out = buildJsonObject {
        put("normalize", arr(strs(cases["normalize"]).map(o::normalize)))
        put("junk", JsonArray(strs(cases["junk"]).map { JsonPrimitive(o.junk(it)) }))
        put("seedJunk", arr(KosherSeed.artists.filter(o::junk)))
        put("allowedSet", arr(o.allowed.sorted()))
        put("femaleSet", arr(o.female.sorted()))
        put("looksLikeArtist", JsonArray(strs(cases["looksLikeArtist"]).map { JsonPrimitive(o.artist(it)) }))
        put("namesAllowed", JsonArray(cases["namesAllowed"]!!.jsonArray.map { c ->
            val co = c.jsonObject
            val oo = Oracle(femaleMusicEnabled = co["female"]!!.jsonPrimitive.boolean)
            oo.load(rulesFrom(co["rules"]!!, oo))
            JsonPrimitive(oo.namesAllowedPublic(strs(co["names"])))
        }))
        put("firestore", JsonArray(strs(cases["firestore"]).map { t ->
            try { rulesJson(o.firestore(t)) } catch (e: Exception) { JsonPrimitive("THROWS") }
        }))
        put("cacheIn", JsonArray(strs(cases["cacheIn"]).map { rulesJson(o.cacheIn(it)) }))
        put("cacheOut", arr(cases["cacheOut"]!!.jsonArray.map { o.cacheOut(rulesFrom(it, o)) }))
        put("hash", arr(strs(cases["hash"]).map { pw ->
            var b = java.security.MessageDigest.getInstance("SHA-256").digest(("shir-project:" + pw).encodeToByteArray())
            repeat(20_000) { b = java.security.MessageDigest.getInstance("SHA-256").digest(b) }
            b.joinToString("") { (it.toInt() and 0xff).toString(16).padStart(2, '0') }
        }))
        put("suggestions", JsonArray(cases["suggestions"]!!.jsonArray.map { c ->
            val co = c.jsonObject
            val oo = Oracle(femaleMusicEnabled = co["female"]!!.jsonPrimitive.boolean)
            oo.load(oo.defaults)
            arr(oo.artistSuggestions(co["query"]!!.jsonPrimitive.content, co["limit"]!!.jsonPrimitive.int))
        }))
        put("cleanTitle", arr(strs(cases["cleanTitle"]).map(o::cleanTitle)))
        put("splitAuthor", JsonArray(strs(cases["splitAuthor"]).map { arr(o.splitAuthor(it)) }))
    }
    File(args[1]).writeText(out.toString())
}
