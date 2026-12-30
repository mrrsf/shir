package com.shirmusic.app

import android.app.Application
import android.content.Context
import android.content.SharedPreferences
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import androidx.compose.runtime.mutableStateListOf
import androidx.core.content.edit
import com.shirmusic.kosher.KosherSettings
import kotlinx.coroutines.*
import kotlinx.serialization.json.*
import okhttp3.*
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.RequestBody.Companion.toRequestBody
import java.io.IOException
import java.security.KeyStore
import java.util.UUID
import java.util.concurrent.TimeUnit
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import kotlin.coroutines.resumeWithException

lateinit var app: ShirApp
val main = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate + CoroutineExceptionHandler { _, e -> Log.add("error: ${e.javaClass.simpleName} ${e.message}") })
val json = Json { ignoreUnknownKeys = true; encodeDefaults = true; explicitNulls = false; coerceInputValues = true }

class ShirApp : Application() {
    override fun onCreate() {
        super.onCreate(); app = this
        if (Build.VERSION.SDK_INT >= 28 && getProcessName() != packageName) return
        Library.load(); Engine.start(); K.start(); Account.start()
    }
    val version: String get() = BuildConfig.VERSION_NAME
    val onWifi: Boolean get() = getSystemService(ConnectivityManager::class.java).run { getNetworkCapabilities(activeNetwork)?.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED) == true }
}

object Log {
    val lines = mutableStateListOf<String>()
    private val secret = Regex("(?i)(usertoken|signature|access_token|token|key|auth)=[^&\\s,>\"]+")
    fun add(t: String) { val s = t.replace(secret, "$1=…"); android.util.Log.i("Shir", s); main.launch { lines += s; if (lines.size > 300) lines.removeRange(0, 50) } }
}

object Prefs : KosherSettings {
    val sp: SharedPreferences by lazy { app.getSharedPreferences("shir", Context.MODE_PRIVATE) }
    override fun get(key: String): String? = sp.getString(key, null)
    override fun set(key: String, value: String?) = sp.edit { if (value == null) remove(key) else putString(key, value) }
    fun long(k: String) = sp.getLong(k, 0)
    fun long(k: String, v: Long) = sp.edit { putLong(k, v) }
    fun on(k: String, default: Boolean = false) = sp.getBoolean(k, default)
    fun on(k: String, default: Boolean, v: Boolean) = sp.edit { putBoolean(k, v) }
    /** This phone, among the account's devices and on the admin page. Stays the same while Shir is installed. */
    val deviceId: String by lazy { get("shirDeviceId") ?: UUID.randomUUID().toString().uppercase().also { set("shirDeviceId", it) } }
    val installId: String by lazy { get("shirInstallId") ?: UUID.randomUUID().toString().uppercase().also { set("shirInstallId", it) } }
}

/** The sign-in key, encrypted with a key that never leaves the phone's secure hardware. */
object Secret {
    private fun key(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey("shir", null) as? SecretKey)?.let { return it }
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").apply {
            init(KeyGenParameterSpec.Builder("shir", KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build())
        }.generateKey()
    }
    fun set(k: String, v: String) {
        val c = Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.ENCRYPT_MODE, key()) }
        Prefs.set("x.$k", Base64.encodeToString(c.iv + c.doFinal(v.toByteArray()), Base64.NO_WRAP))
    }
    fun get(k: String): String? = try {
        Prefs.get("x.$k")?.let { val b = Base64.decode(it, Base64.NO_WRAP)
            String(Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, b, 0, 12)) }.doFinal(b, 12, b.size - 12)) }
    } catch (e: Exception) { Log.add("saved sign-in couldn't be read: ${e.javaClass.simpleName}"); null }
    fun delete(k: String) = Prefs.set("x.$k", null)
}

object Net {
    val client: OkHttpClient by lazy { OkHttpClient.Builder().connectTimeout(12, TimeUnit.SECONDS).readTimeout(20, TimeUnit.SECONDS).build() }
    private val jsonType = "application/json".toMediaType()
    suspend fun run(r: Request, c: OkHttpClient = client): Response = suspendCancellableCoroutine { k ->
        val call = c.newCall(r); k.invokeOnCancellation { call.cancel() }
        call.enqueue(object : Callback {
            override fun onFailure(call: Call, e: IOException) { if (k.isActive) k.resumeWithException(e) }
            override fun onResponse(call: Call, response: Response) { k.resume(response) { _, _, _ -> response.close() } }
        })
    }
    /** (status, body) */
    suspend fun text(url: String, method: String = "GET", body: JsonElement? = null, bearer: String? = null): Pair<Int, String> = withContext(Dispatchers.IO) {
        val b = Request.Builder().url(url).cacheControl(CacheControl.FORCE_NETWORK).method(method, body?.toString()?.toRequestBody(jsonType))
        if (bearer != null) b.header("Authorization", "Bearer $bearer")
        run(b.build()).use { it.code to (it.body?.string() ?: "") }
    }
    suspend fun obj(url: String, method: String = "GET", body: JsonElement? = null, bearer: String? = null): Pair<Int, JsonObject> =
        text(url, method, body, bearer).let { (c, t) -> c to ((try { Json.parseToJsonElement(t) } catch (_: Exception) { null }) as? JsonObject ?: JsonObject(emptyMap())) }
}
val JsonElement?.str: String? get() = (this as? JsonPrimitive)?.contentOrNull
val JsonElement?.o: JsonObject? get() = this as? JsonObject
fun now() = System.currentTimeMillis()

/** Firestore's way of writing values. */
object Fs {
    const val DOCS = "https://firestore.googleapis.com/v1/projects/shir-project/databases/(default)/documents/"
    fun s(v: String) = buildJsonObject { put("stringValue", v) }
    fun i(v: Long) = buildJsonObject { put("integerValue", v.toString()) }
    fun b(v: Boolean) = buildJsonObject { put("booleanValue", v) }
    fun list(v: List<JsonElement>) = buildJsonObject { putJsonObject("arrayValue") { put("values", JsonArray(v)) } }
    fun map(v: Map<String, JsonElement>) = buildJsonObject { putJsonObject("mapValue") { put("fields", JsonObject(v)) } }
    fun doc(vararg f: Pair<String, JsonElement>) = buildJsonObject { put("fields", JsonObject(mapOf(*f))) }
    fun JsonObject.field(k: String, type: String): String? = this["fields"].o?.get(k).o?.get(type).str
}
