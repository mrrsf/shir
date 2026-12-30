package com.metrolist.shared.kosher

import com.metrolist.shared.deviceconnect.DeviceCrypto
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
 * Rules the admin controls from the Shir admin page (Firebase). Every copy of the app downloads them about once an
 * hour and keeps the last good copy, so if the page can't be reached nothing changes. A fresh install that has never
 * reached it uses the built-in defaults below.
 */
@OptIn(ExperimentalTime::class)
object KosherRemoteRules {
    private const val TAG = "KosherRemoteRules"

    /** Firebase project that hosts the admin page. Public by design; only the admin's Google account can edit. */
    const val FIREBASE_PROJECT_ID = "shir-project"
    private const val RULES_URL =
        "https://firestore.googleapis.com/v1/projects/$FIREBASE_PROJECT_ID/databases/(default)/documents/shir/rules"
    private const val REFRESH_INTERVAL_MS = 60L * 60L * 1_000L
    private const val PIN_SALT = "shir-project:"
    private const val PIN_ROUNDS = 20_000

    data class Rules(
        /** A song featuring any of these is allowed even if a co-artist is not on the kosher list. */
        val trusted: List<String>,
        /** Never allowed, whatever else says so. Beats the trusted list and the store list. */
        val blocked: List<String>,
        /** Extra kosher artists that aren't sold by Mostly Music. */
        val extraArtists: List<String>,
        /** Extra female vocalists (hidden while Female Music is off). */
        val extraFemale: List<String>,
        /** Hash of the admin password (see [hashPassword]); empty = no password set yet. */
        val adminPasswordHash: String,
    )

    val defaults =
        Rules(
            trusted =
                listOf(
                    "Nissim Black", "Ishay Ribo", "Avraham Fried", "Mordechai Ben David", "Yaakov Shwekey",
                    "Benny Friedman", "Mordechai Shapiro", "Motty Steinmetz", "Shulem Lemmer", "8th Day",
                    "Eitan Katz", "Baruch Levine",
                ),
            blocked = listOf("Lior Narkis"),
            extraArtists = emptyList(),
            extraFemale = emptyList(),
            adminPasswordHash = "",
        )

    private val json = Json { ignoreUnknownKeys = true }
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private var refreshing = false
    private var lastAttemptAt = 0L
    private var cached: Rules? = null

    /** The rules in force now: last downloaded copy, or the built-in defaults. */
    fun current(): Rules {
        cached?.let { return it }
        val fromCache = Settings.shared.kosherRemoteRulesCache.takeIf { it.isNotBlank() }?.let(::parseCache)
        return (fromCache ?: defaults).also { cached = it }
    }

    /** Starts a background download if the last one is more than an hour old. Never blocks. */
    fun refreshIfDue() {
        val now = Clock.System.now().toEpochMilliseconds()
        if (refreshing || now - Settings.shared.kosherRemoteRulesUpdatedAt < REFRESH_INTERVAL_MS) return
        if (now - lastAttemptAt < 5 * 60_000L) return
        refreshing = true
        lastAttemptAt = now
        scope.launch {
            try {
                val response = GlobalYouTube.client.get(RULES_URL)
                if (!response.status.isSuccess()) return@launch // page not set up / unreachable: keep what we have
                val rules = parseFirestore(response.bodyAsText()) ?: return@launch
                Settings.shared.kosherRemoteRulesCache = toCache(rules)
                Settings.shared.kosherRemoteRulesUpdatedAt = now
                cached = rules
                KosherWhitelist.rulesChanged()
                BlockedContent.contentFiltersChanged()
                Logger.i(TAG, "rules updated: ${rules.trusted.size} trusted, ${rules.blocked.size} blocked")
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                Logger.w(TAG, "rules refresh failed type=${e::class.simpleName}")
            } finally {
                refreshing = false
            }
        }
    }

    // ---- Admin password ----------------------------------------------------------------------------------------

    private var unlocked = false

    /** True once the admin password was entered on this device (until the app restarts). */
    val isAdminUnlocked: Boolean get() = unlocked

    /** Checks [password] against the hash set on the admin page. Returns true and unlocks if it matches. */
    fun tryUnlock(password: String): Boolean {
        val expected = current().adminPasswordHash.trim().lowercase()
        if (expected.isEmpty() || password.isEmpty()) return false
        unlocked = hashPassword(password) == expected
        return unlocked
    }

    fun lock() {
        unlocked = false
    }

    /** sha256("shir-project:" + password), then sha256 repeated 20,000 times, as lowercase hex. Same as the admin page. */
    fun hashPassword(password: String): String {
        var bytes = DeviceCrypto.sha256((PIN_SALT + password).encodeToByteArray())
        repeat(PIN_ROUNDS) { bytes = DeviceCrypto.sha256(bytes) }
        return bytes.joinToString("") { (it.toInt() and 0xff).toString(16).padStart(2, '0') }
    }

    // ---- Parsing -----------------------------------------------------------------------------------------------

    private fun parseFirestore(text: String): Rules? {
        val fields = json.parseToJsonElement(text).jsonObject["fields"]?.jsonObject ?: return null
        fun list(key: String): List<String>? =
            fields[key]?.jsonObject?.get("arrayValue")?.jsonObject?.get("values")?.jsonArray
                ?.mapNotNull { it.jsonObject["stringValue"]?.jsonPrimitive?.contentOrNull?.trim() }
                ?.filter { it.isNotEmpty() }
                ?: fields[key]?.let { emptyList() } // field present but empty array
        fun string(key: String): String? = fields[key]?.jsonObject?.get("stringValue")?.jsonPrimitive?.contentOrNull
        return Rules(
            trusted = list("trusted") ?: defaults.trusted,
            blocked = list("blocked") ?: defaults.blocked,
            extraArtists = list("extraArtists") ?: emptyList(),
            extraFemale = list("extraFemale") ?: emptyList(),
            adminPasswordHash = string("adminPasswordHash").orEmpty(),
        )
    }

    private fun toCache(rules: Rules): String =
        JsonObject(
            mapOf(
                "trusted" to JsonArray(rules.trusted.map(::JsonPrimitive)),
                "blocked" to JsonArray(rules.blocked.map(::JsonPrimitive)),
                "extraArtists" to JsonArray(rules.extraArtists.map(::JsonPrimitive)),
                "extraFemale" to JsonArray(rules.extraFemale.map(::JsonPrimitive)),
                "adminPasswordHash" to JsonPrimitive(rules.adminPasswordHash),
            ),
        ).toString()

    private fun parseCache(text: String): Rules? =
        try {
            val o = json.parseToJsonElement(text).jsonObject
            fun list(key: String) = o[key]?.jsonArray?.mapNotNull { it.jsonPrimitive.contentOrNull }.orEmpty()
            Rules(
                trusted = list("trusted"),
                blocked = list("blocked"),
                extraArtists = list("extraArtists"),
                extraFemale = list("extraFemale"),
                adminPasswordHash = o["adminPasswordHash"]?.jsonPrimitive?.contentOrNull.orEmpty(),
            )
        } catch (_: Exception) {
            null
        }
}
