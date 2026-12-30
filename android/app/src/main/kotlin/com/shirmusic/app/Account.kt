package com.shirmusic.app

import android.os.Build
import androidx.compose.runtime.*
import androidx.lifecycle.*
import com.shirmusic.app.Fs.field
import kotlinx.coroutines.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.json.*
import okhttp3.FormBody
import okhttp3.Request
import java.io.IOException

class Trouble(message: String) : Exception(message)

/** Shir accounts: the same ones as on the iPhone (Firebase sign-in, the library in users/{uid}). */
object Account {
    private const val KEY = "shir-web-key"      // public web key; the database rules decide access
    var uid by mutableStateOf<String?>(null); private set
    var email by mutableStateOf<String?>(null); private set
    var name by mutableStateOf<String?>(null); private set
    var verified by mutableStateOf(false); private set
    var syncError by mutableStateOf<String?>(null); private set
    val initial get() = (name?.trim()?.firstOrNull() ?: email?.firstOrNull() ?: 'S').uppercase()
    val signedIn get() = uid != null
    /** Signed in and let in: only then is anything read from or saved to the account. */
    val open get() = uid != null && !Gate.pending
    /** As on the iPhone: Shir needs an account, a verified email and a full name. */
    val allowed get() = BuildConfig.LAB || (open && verified && fullName(name))
    fun fullName(n: String?) = (n ?: "").trim().split(Regex("\\s+")).count { it.isNotEmpty() } >= 2
    private var idToken: String? = null; private var expires = 0L
    private val tokens = Mutex(); private val syncs = Mutex(); private var pushing: Job? = null

    fun start() {
        uid = Prefs.get("acctUid"); email = Prefs.get("acctEmail"); name = Prefs.get("acctName"); verified = Prefs.on("acctVerified")
        if (uid != null) main.launch { if (Gate.pending) { if (Gate.pass()) entered() } else { Gate.ask(); Cloud.start() } }
        ProcessLifecycleOwner.get().lifecycle.addObserver(object : DefaultLifecycleObserver {
            private var job: Job? = null
            override fun onStart(owner: LifecycleOwner) { Engine.freshNetwork(); Engine.checkAlive(); if (open) Connect.start(); Updater.check(); K.freshen()
                job = main.launch { while (true) { if (open) { sync(); Uploads.refresh() }; Activity.refreshSwitch(); delay(60_000) } } }
            override fun onStop(owner: LifecycleOwner) { job?.cancel(); Hub.save(); if (!Hub.playing) Connect.rest() }
        })
    }

    private suspend fun call(method: String, vararg f: Pair<String, JsonElement>): JsonObject {
        val (_, j) = try { Net.obj("https://identitytoolkit.googleapis.com/v1/accounts:$method?key=$KEY", "POST", JsonObject(mapOf(*f))) } catch (e: IOException) { throw Trouble("No connection. Try again.") }
        j["error"].o?.let { throw Trouble(friendly(it["message"].str ?: "Something went wrong")) }
        return j
    }
    private fun friendly(c: String) = when (c.substringBefore(" ")) {
        "ADMIN_ONLY_OPERATION", "OPERATION_NOT_ALLOWED" -> "Shir is by invitation only. Ask the person who gave it to you to let you in."
        "EMAIL_EXISTS" -> "There's already an account with this email. Sign in instead."
        "EMAIL_NOT_FOUND", "INVALID_LOGIN_CREDENTIALS", "INVALID_PASSWORD" -> "Email or password is wrong."
        "WEAK_PASSWORD" -> "Use a password of at least 6 characters."
        "INVALID_EMAIL" -> "That email address doesn't look right."
        "TOO_MANY_ATTEMPTS_TRY_LATER" -> "Too many tries. Wait a few minutes and try again."
        "USER_DISABLED" -> "This account has been turned off."
        else -> c.replace('_', ' ').lowercase().replaceFirstChar { it.uppercase() }
    }
    private val yes = JsonPrimitive(true)
    suspend fun signIn(mail: String, pass: String) { keep(call("signInWithPassword", "email" to JsonPrimitive(mail), "password" to JsonPrimitive(pass), "returnSecureToken" to yes)); lookup(); if (Gate.pass()) entered() }
    suspend fun signUp(mail: String, pass: String, full: String) {
        keep(call("signUp", "email" to JsonPrimitive(mail), "password" to JsonPrimitive(pass), "returnSecureToken" to yes))
        try { call("sendOobCode", "requestType" to JsonPrimitive("VERIFY_EMAIL"), "idToken" to JsonPrimitive(token())) } catch (_: Trouble) {}
        name = full; Prefs.set("acctName", full)
        try { call("update", "idToken" to JsonPrimitive(token()), "displayName" to JsonPrimitive(full)) } catch (_: Trouble) {}
        if (Gate.pass()) entered()
    }
    suspend fun reset(mail: String) { call("sendOobCode", "requestType" to JsonPrimitive("PASSWORD_RESET"), "email" to JsonPrimitive(mail)) }
    private fun keep(j: JsonObject) {
        val id = j["localId"].str; val r = j["refreshToken"].str; val t = j["idToken"].str
        if (id == null || r == null || t == null) throw Trouble("Sign-in failed. Try again.")
        Gate.signingIn()
        idToken = t; expires = now() + ((j["expiresIn"].str?.toLongOrNull() ?: 3600) - 120) * 1000; Secret.set("refresh", r)
        uid = id; email = j["email"].str; Prefs.set("acctUid", id); Prefs.set("acctEmail", email)
        Library.open(id)
    }
    suspend fun token(): String = tokens.withLock {
        idToken?.let { if (now() < expires) return it }
        val r = Secret.get("refresh") ?: throw Trouble("Please sign in again.")
        val (code, j) = withContext(Dispatchers.IO) {
            Net.run(Request.Builder().url("https://securetoken.googleapis.com/v1/token?key=$KEY").post(FormBody.Builder().add("grant_type", "refresh_token").add("refresh_token", r).build()).build())
                .use { it.code to (Json.parseToJsonElement(it.body!!.string()) as JsonObject) } }
        val t = j["id_token"].str
        if (t == null) { if (code == 400) { Log.add("sign-in no longer valid"); signOut() }; throw Trouble("Please sign in again.") }
        idToken = t; expires = now() + ((j["expires_in"].str?.toLongOrNull() ?: 3600) - 120) * 1000; j["refresh_token"].str?.let { Secret.set("refresh", it) }
        t
    }
    private suspend fun lookup() { try { call("lookup", "idToken" to JsonPrimitive(token()))["users"]?.jsonArray?.firstOrNull().o?.let { u ->
        u["displayName"].str?.takeIf { it.isNotEmpty() }?.let { name = it; Prefs.set("acctName", it) }
        verified = u["emailVerified"]?.jsonPrimitive?.booleanOrNull ?: false; Prefs.on("acctVerified", false, verified) } } catch (e: CancellationException) { throw e } catch (_: Exception) {} }

    suspend fun setName(n: String) { call("update", "idToken" to JsonPrimitive(token()), "displayName" to JsonPrimitive(n)); name = n; Prefs.set("acctName", n) }
    suspend fun sendVerify() { call("sendOobCode", "requestType" to JsonPrimitive("VERIFY_EMAIL"), "idToken" to JsonPrimitive(token())) }
    /** Whether the link in the email has been tapped. The old token still says no, so a new one is needed too. */
    suspend fun checkVerified(): Boolean { lookup(); if (verified) { expires = 0; Uploads.refresh() }; return verified }
    private suspend fun entered() { sync(first = true); Cloud.start() }
    fun signOut() {
        Hub.stop(); pushing?.cancel(); Cloud.stop(); Gate.signedOut()
        uid = null; email = null; name = null; verified = false; idToken = null; syncError = null
        listOf("acctUid", "acctEmail", "acctName").forEach { Prefs.set(it, null) }; Prefs.on("acctVerified", false, false); Secret.delete("refresh")
        Library.open(null)
    }

    // MARK: Library (users/{uid}: library, updatedAt, device, email — the iPhone app's document)
    fun libraryChanged() { if (!open) return; pushing?.cancel(); pushing = main.launch { delay(3000); sync() } }

    /** Takes in what other phones changed, then saves what this one changed. Never overwrites something it hasn't seen. */
    suspend fun sync(first: Boolean = false) {
        val who = uid ?: return; if (Gate.pending) return
        syncs.withLock { withContext(NonCancellable) {
            try {
                repeat(3) {
                    val url = Fs.DOCS + "users/$who"; val (code, j) = Net.obj(url, bearer = token())
                    if (who != uid) return@withContext
                    if (code != 200 && code != 404) throw Trouble("Couldn't read your account")         // never mistaken for an empty account
                    val raw = j.field("library", "stringValue"); val stamp = j.field("updatedAt", "integerValue")?.toLongOrNull() ?: 0
                    val theirs = raw?.let { t -> try { withContext(Dispatchers.Default) { json.decodeFromString<Snapshot>(t) } } catch (e: Exception) { throw Trouble("Your library couldn't be read. Update Shir.") } }
                    val base = Library.base(); val mine = Library.snapshot()
                    val all = if (theirs == null) mine else if (base == null) (if (first) theirs else Merge.snapshots(Snapshot(), mine, theirs)) else Merge.snapshots(base, mine, theirs)
                    if (all != mine) Library.apply(all)
                    if (theirs != null && all == theirs) { Library.settled(all); syncError = null; return@withContext }
                    val body = Fs.doc("library" to Fs.s(encode(all, raw)), "updatedAt" to Fs.i(maxOf(now(), stamp + 1)), "device" to Fs.s(Prefs.deviceId), "email" to Fs.s(email ?: ""))
                    val seen = j["updateTime"].str?.let { "currentDocument.updateTime=" + java.net.URLEncoder.encode(it, "UTF-8") } ?: "currentDocument.exists=false"
                    val (c, _) = Net.obj("$url?$seen", "PATCH", body, token())
                    if (c in 200..299) { Library.settled(all); syncError = null; return@withContext }
                    if (c != 400 && c != 409 && c != 412) throw Trouble("Couldn't save to your account ($c)")
                    delay(400)          // another phone saved in between: look again
                }
                throw Trouble("Couldn't save to your account")
            } catch (e: Exception) { syncError = if (e is Trouble) e.message else "No connection"; Log.add("sync: ${e.message}") }
        } }
    }
    /** What a newer iPhone version keeps with a playlist, and this one doesn't know, stays there. The account holds 1 MB. */
    private suspend fun encode(s: Snapshot, was: String?): String = withContext(Dispatchers.Default) {
        fun JsonObject.with(o: JsonObject?, known: Set<String>) = if (o == null) this else JsonObject(o.filterKeys { it !in known && it !in this } + this)
        fun text(s: Snapshot): String {
            val old = was?.let { Json.parseToJsonElement(it).jsonObject }; val n = json.encodeToJsonElement(s).jsonObject
            val lists = old?.get("playlists")?.jsonArray?.associateBy { it.jsonObject["id"].str }.orEmpty()
            val p = JsonArray(n["playlists"]!!.jsonArray.map { it.jsonObject.with(lists[it.jsonObject["id"].str].o, setOf("about", "mix", "joins", "weekly", "cover")) })
            return JsonObject(n + ("playlists" to p)).with(old, emptySet()).toString()
        }
        val t = text(s); if (t.toByteArray().size <= 900_000) return@withContext t
        fun bare(l: List<Track>) = l.map { it.copy(thumb = "") }
        text(s.copy(liked = bare(s.liked), playlists = s.playlists.map { it.copy(tracks = bare(it.tracks)) }))
    }
}

/** The second step of signing in, checked by the same server as on the iPhone. The database refuses a sign-in that hasn't passed. */
object Gate {
    class Need(val methods: List<String> = emptyList(), val phone: String? = null, val trouble: String? = null)
    private const val CHECKER = "https://check.shir.invalid/shirgate/"
    var need by mutableStateOf<Need?>(null); private set
    var busy by mutableStateOf(false); private set
    var note by mutableStateOf<String?>(null)
    private var wait by mutableStateOf<Boolean?>(null)
    val pending get() = wait ?: Prefs.on("gate.pending")
    private fun pending(on: Boolean) { wait = on; Prefs.on("gate.pending", false, on) }
    private var waiting: CompletableDeferred<Boolean>? = null

    fun signingIn() { pending(true); need = null; note = null }
    fun signedOut() { pending(false); need = null; note = null; waiting?.complete(false); waiting = null }
    private fun letIn() { pending(false); need = null; note = null; waiting?.complete(true); waiting = null }
    suspend fun pass(): Boolean { ask(); if (!pending) return Account.uid != null; return (waiting ?: CompletableDeferred<Boolean>().also { waiting = it }).await() }
    suspend fun ask() {
        busy = true
        try {
            val j = call("start")
            if (j["ok"]?.jsonPrimitive?.booleanOrNull == true) letIn()
            else { pending(true); need = Need(j["methods"]?.jsonArray?.mapNotNull { it.str }.orEmpty(), j["phone"].str) }
        } catch (e: CancellationException) { throw e } catch (e: Exception) { if (pending && Account.uid != null) need = Need(trouble = (e as? Trouble)?.message ?: "Can't check your sign-in right now. Look at your internet connection.") } finally { busy = false }
    }
    private suspend fun call(what: String, vararg more: Pair<String, JsonElement>): JsonObject {
        val body = JsonObject(mapOf(*more) + ("device" to buildJsonObject { put("id", Prefs.deviceId); put("model", "${phoneName()} · Android ${Build.VERSION.RELEASE}") }))
        val (c, j) = Net.obj(CHECKER + what, "POST", body, Account.token())
        if (c != 200) throw Trouble(j["error"].str ?: "Something went wrong. Try again."); return j
    }
    suspend fun texted(token: String) { busy = true; note = null; try { call("sms", "token" to JsonPrimitive(token)); letIn() } catch (e: CancellationException) { throw e } catch (e: Exception) { note = (e as? Trouble)?.message ?: "No connection. Try again." } finally { busy = false } }
    /** The WhatsApp message to send, from Shir's server, which sees which number it comes from. */
    suspend fun whatsAppLink(): String? = try { Net.obj("https://music.shir.invalid/verify/start", bearer = Account.token()).second["link"].str?.takeIf { it.startsWith("https://wa.me/") } } catch (e: CancellationException) { throw e } catch (_: Exception) { null }
    /** true = in, false = not come yet */
    suspend fun whatsAppArrived(): Boolean = (call("whatsapp")["ok"]?.jsonPrimitive?.booleanOrNull == true).also { if (it) letIn() }
}
fun phoneName(): String = if (Build.MODEL.startsWith(Build.MANUFACTURER, true)) Build.MODEL else Build.MANUFACTURER.replaceFirstChar { it.uppercase() } + " " + Build.MODEL
