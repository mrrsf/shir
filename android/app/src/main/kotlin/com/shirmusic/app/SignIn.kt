package com.shirmusic.app

import android.annotation.SuppressLint
import android.content.Intent
import android.net.Uri
import android.webkit.WebView
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.*
import androidx.compose.foundation.text.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.*
import androidx.compose.ui.autofill.ContentType
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.*
import androidx.compose.ui.platform.*
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.*
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.*
import androidx.compose.ui.viewinterop.AndroidView
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import kotlinx.coroutines.*
import kotlinx.serialization.json.*

@Composable private fun Page(content: @Composable ColumnScope.() -> Unit) = Box(Modifier.fillMaxSize().background(Base).clickable(remember { androidx.compose.foundation.interaction.MutableInteractionSource() }, null) {}) {
    Column(Modifier.fillMaxSize().safeDrawingPadding().verticalScroll(rememberScrollState()).padding(28.dp).widthIn(max = 420.dp).align(Alignment.TopCenter), horizontalAlignment = Alignment.CenterHorizontally, content = content) }
@Composable private fun Field(label: String, v: String, set: (String) -> Unit, type: ContentType, kind: KeyboardType = KeyboardType.Text, secret: Boolean = false, last: Boolean = false, go: () -> Unit = {}) { var show by remember { mutableStateOf(false) }
    Column(Modifier.fillMaxWidth().padding(top = 14.dp)) { T(label, 14, FontWeight.Bold); Spacer(Modifier.height(6.dp))
        BasicTextField(v, set, Modifier.fillMaxWidth().semantics { contentType = type; contentDescription = label }, textStyle = TextStyle(Color.White, 16.sp), singleLine = true, cursorBrush = SolidColor(Green), visualTransformation = if (secret && !show) PasswordVisualTransformation() else VisualTransformation.None,
            keyboardOptions = KeyboardOptions(if (kind == KeyboardType.Text) KeyboardCapitalization.Words else KeyboardCapitalization.None, false, kind, if (last) ImeAction.Done else ImeAction.Next), keyboardActions = if (last) KeyboardActions(onDone = { go() }) else KeyboardActions.Default) { f ->
            Row(Modifier.fillMaxWidth().height(50.dp).background(Color(0xFF3A3A3A), RoundedCornerShape(6.dp)).padding(start = 14.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) { Box(Modifier.weight(1f)) { f() }; if (secret) IconBtn(if (show) Icons.Rounded.VisibilityOff else Icons.Rounded.Visibility, if (show) "Hide password" else "Show password", Gray, 20) { show = !show } } } } }

/** Shir opens only with an account, a verified email and a full name, as on the iPhone. */
@Composable fun AccountGate() {
    val need = Gate.need
    when { !Account.signedIn -> Welcome(); need != null -> GateScreen(need); Gate.pending -> Page { Spacer(Modifier.height(200.dp)); Spinner() }
        !Account.verified -> VerifyScreen(); else -> NameScreen() }
}
@Composable private fun VerifyScreen() { val scope = rememberCoroutineScope(); var note by remember { mutableStateOf<String?>(null) }; var busy by remember { mutableStateOf(false) }
    fun check(quiet: Boolean) { if (busy) return; busy = true; scope.launch { try { if (!Account.checkVerified() && !quiet) note = "Not verified yet. Tap the link in the email first." } finally { busy = false } } }
    androidx.lifecycle.compose.LifecycleResumeEffect(Unit) { check(true); onPauseOrDispose {} }
    Page { Spacer(Modifier.height(60.dp)); Icon(Icons.Rounded.MarkEmailUnread, null, Modifier.size(54.dp), Green); Spacer(Modifier.height(14.dp)); T("Check your email", 28, FontWeight.Bold); Spacer(Modifier.height(12.dp))
        T("We sent a link to ${Account.email ?: "your email"}. Tap it, then come back here. Look in junk too.", 15, c = Gray, lines = 5, align = TextAlign.Center); Spacer(Modifier.height(24.dp))
        Pill(if (busy) "Checking…" else "I've verified my email", true, true, !busy) { check(false) }; Spacer(Modifier.height(12.dp))
        Pill("Send the email again", big = true) { scope.launch { note = try { Account.sendVerify(); "Sent. It can take a minute to arrive." } catch (e: Trouble) { e.message } catch (e: java.io.IOException) { "No connection. Try again." } } }
        note?.let { T(it, 14, c = Color(0xFFFFB04D), lines = 4, align = TextAlign.Center, m = Modifier.padding(top = 16.dp)) }; Spacer(Modifier.height(20.dp)); T("Use a different account", 14, FontWeight.Bold, Color(0xFFFF6B6B), m = Modifier.press { Account.signOut() }.padding(10.dp)) } }
@Composable private fun NameScreen() { val scope = rememberCoroutineScope(); var n by rememberSaveable { mutableStateOf(Account.name ?: "") }; var busy by remember { mutableStateOf(false) }; var note by remember { mutableStateOf<String?>(null) }; val ok = Account.fullName(n) && !busy
    fun save() { if (!ok) return; busy = true; scope.launch { try { Account.setName(n.trim()) } catch (e: Trouble) { note = e.message } catch (e: java.io.IOException) { note = "No connection. Try again." } finally { busy = false } } }
    Page { Spacer(Modifier.height(60.dp)); T("Add your full name", 28, FontWeight.Bold); Spacer(Modifier.height(10.dp)); T("Shir needs your first and last name.", 15, c = Gray); Field("First and last name", n, { n = it }, ContentType.PersonFullName, last = true, go = ::save); Spacer(Modifier.height(24.dp)); Pill("Save", true, true, ok) { save() }; note?.let { T(it, 14, c = Color(0xFFFFB04D), lines = 3, m = Modifier.padding(top = 14.dp)) }; Spacer(Modifier.height(20.dp)); T("Use a different account", 14, FontWeight.Bold, Gray, m = Modifier.press { Account.signOut() }.padding(10.dp)) } }

@Composable private fun Welcome() {
    var step by rememberSaveable { mutableStateOf("") }; var mail by rememberSaveable { mutableStateOf("") }; var pass by remember { mutableStateOf("") }; var first by rememberSaveable { mutableStateOf("") }; var last by rememberSaveable { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }; var note by remember { mutableStateOf<String?>(null) }
    // In the app's own scope: the confirm screen covers this one while signing in waits for it.
    fun run(f: suspend () -> Unit) { if (busy) return; busy = true; note = null; main.launch { try { f() } catch (e: Trouble) { note = e.message } catch (e: java.io.IOException) { note = "No connection. Try again." } finally { busy = false } } }
    BackHandler(step.isNotEmpty()) { step = ""; note = null }
    Page {
        if (step.isEmpty()) { Spacer(Modifier.height(70.dp)); Image(painterResource(R.drawable.icon_full), null, Modifier.size(110.dp).clip(RoundedCornerShape(26.dp))); Spacer(Modifier.height(26.dp)); T("Kosher music.\nAll of it.", 34, FontWeight.Black, lines = 2, align = TextAlign.Center); Spacer(Modifier.height(10.dp)); T("Use the same account as on your iPhone: your liked songs and playlists come with you.", 15, c = Gray, lines = 4, align = TextAlign.Center); Spacer(Modifier.height(36.dp))
            Pill("Sign in", true, true) { step = "in" }; Spacer(Modifier.height(12.dp)); Pill("Create an account", big = true) { step = "up" }; return@Page }
        Row(Modifier.fillMaxWidth()) { IconBtn(Icons.Rounded.Close, "Back") { step = ""; note = null } }
        val up = step == "up"; val ok = mail.contains("@") && pass.length >= 6 && (!up || first.isNotBlank() && last.isNotBlank())
        fun go() { if (ok) run { if (up) Account.signUp(mail.trim(), pass, first.trim() + " " + last.trim()) else Account.signIn(mail.trim(), pass) } }
        T(if (up) "Create your account" else "Sign in to Shir", 26, FontWeight.Bold)
        if (up) { Field("First name (and middle names)", first, { first = it }, ContentType.PersonFirstName); Field("Last name", last, { last = it }, ContentType.PersonLastName) }
        Field("Email", mail, { mail = it }, ContentType.EmailAddress, KeyboardType.Email); Field("Password", pass, { pass = it }, if (up) ContentType.NewPassword else ContentType.Password, KeyboardType.Password, true, true, ::go)
        note?.let { T(it, 14, c = Color(0xFFFFB04D), lines = 4, m = Modifier.padding(top = 14.dp)) }
        Spacer(Modifier.height(24.dp)); if (busy) CircularProgressIndicator(Modifier.size(30.dp), Green, 3.dp) else Pill(if (up) "Create account" else "Sign in", true, true, ok) { go() }
        if (!up) { Spacer(Modifier.height(14.dp)); T("Forgot your password?", 14, FontWeight.Bold, m = Modifier.press { if (!mail.contains("@")) note = "Type your email first." else main.launch { note = try { Account.reset(mail.trim()); "We've emailed you a link to choose a new password." } catch (e: Trouble) { e.message } } }.padding(10.dp)) }
    }
}

/** "Confirm it's you": nothing of the account is read until this has passed. */
@Composable fun GateScreen(n: Gate.Need) { val scope = rememberCoroutineScope(); val ctx = LocalContext.current; var way by remember { mutableStateOf("") }; var link by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(way) { if (way == "whatsapp") { link = Gate.whatsAppLink(); if (link == null) { Gate.note = "WhatsApp checking can't be reached right now. Try again later."; way = "" } else while (true) { delay(3000); try { if (Gate.whatsAppArrived()) break } catch (e: Trouble) { Gate.note = e.message; break } catch (_: java.io.IOException) {} } } }
    BackHandler(way.isNotEmpty()) { way = "" }
    Page { Spacer(Modifier.height(40.dp)); Icon(Icons.Rounded.Lock, null, Modifier.size(54.dp), Green); Spacer(Modifier.height(14.dp)); T("Confirm it's you", 28, FontWeight.Bold); Spacer(Modifier.height(12.dp))
        fun say(s: String): @Composable () -> Unit = { T(s, 15, c = Gray, lines = 6, align = TextAlign.Center) }
        when {
            n.trouble != null -> { say(n.trouble)(); Spacer(Modifier.height(20.dp)); Pill("Try again", true, true) { scope.launch { Gate.ask() } } }
            way == "sms" -> { say("Type your number${n.phone?.let { " ($it)" } ?: ""}, and we'll text you a code.")(); Spacer(Modifier.height(10.dp)); TextPage({ main.launch { Gate.texted(it) } }) { way = "whatsapp" } }
            way == "whatsapp" -> { say("Send us the message we've written for you in WhatsApp, then come back here.")(); Spacer(Modifier.height(20.dp)); if (link == null) Spinner() else { Pill("Open WhatsApp", true, true) { try { ctx.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(link))) } catch (_: android.content.ActivityNotFoundException) { Gate.note = "WhatsApp isn't on this phone." } }; Spacer(Modifier.height(14.dp)); T("Waiting for your message", 13, c = Gray) } }
            "sms" in n.methods -> { say("This sign-in looks new, so we need to check it's you.")(); Spacer(Modifier.height(20.dp)); Pill("Text me a code", true, true) { way = "sms" }; if ("whatsapp" in n.methods) { Spacer(Modifier.height(12.dp)); Pill("Use WhatsApp", big = true) { way = "whatsapp" } } }
            else -> say("This account is checked with a passkey, which Shir on Android can't use yet. On your iPhone, add your phone number in Shir's Settings, then sign in here again.")()
        }
        if (Gate.busy) Spinner(); Gate.note?.let { Spacer(Modifier.height(14.dp)); T(it, 14, c = Color(0xFFFFB04D), lines = 4, align = TextAlign.Center) }; Spacer(Modifier.height(24.dp))
        if (way.isNotEmpty()) T("Another way", 14, FontWeight.Bold, Gray, m = Modifier.press { way = ""; link = null; Gate.note = null }.padding(10.dp)); T("Use a different account", 14, FontWeight.Bold, Color(0xFFFF6B6B), m = Modifier.press { Account.signOut() }.padding(10.dp)) } }
/** The page that texts a code and checks it; Google's signed proof goes to the checker. Only that page may talk to the app. */
@SuppressLint("SetJavaScriptEnabled")
@Composable private fun TextPage(done: (String) -> Unit, whatsApp: () -> Unit) = AndroidView({ c -> WebView(c).apply {
    val host = "https://texts.shir.invalid"; setBackgroundColor(0); settings.javaScriptEnabled = true; settings.domStorageEnabled = true; settings.allowFileAccess = false; settings.allowContentAccess = false
    if (WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER) && WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)) {
        WebViewCompat.addWebMessageListener(this, "shirN", setOf(host)) { _, m, _, mainFrame, _ -> if (mainFrame) { val b = try { Json.parseToJsonElement(m.data ?: "").o } catch (_: Exception) { null }; if (b?.get("whatsapp").str == "true") whatsApp() else b?.get("token").str?.let(done) } }
        WebViewCompat.addDocumentStartJavaScript(this, "window.webkit={messageHandlers:{shir:{postMessage:m=>shirN.postMessage(JSON.stringify(m))}}};", setOf(host)) } else Gate.note = "Update Android System WebView in the Play Store, or use WhatsApp."
    loadUrl("$host/app.html?wa=1&gate=1") } }, Modifier.fillMaxWidth().height(420.dp), onRelease = { it.destroy() })

@Composable fun Settings() { val clip = LocalClipboardManager.current; var out by remember { mutableStateOf(false) }; var log by remember { mutableStateOf(false) }
    @Composable fun Head(s: String) = T(s, 13, FontWeight.Bold, Gray, m = Modifier.padding(16.dp, 22.dp, 16.dp, 6.dp))
    @Composable fun Row2(t: String, s: String? = null, f: (() -> Unit)? = null, end: @Composable () -> Unit = {}) = Row(Modifier.fillMaxWidth().then(if (f != null) Modifier.press(t, f = f) else Modifier).padding(16.dp, 11.dp), verticalAlignment = Alignment.CenterVertically) { Column(Modifier.weight(1f)) { T(t, 16); if (s != null) T(s, 13, c = Gray, lines = 5) }; end() }
    val list = rememberLazyListState(); LaunchedEffect(Nav.again) { if (Nav.again > 0) list.animateScrollToItem(0) }
    LazyColumn(Modifier.fillMaxSize().statusBarsPadding(), list, contentPadding = PaddingValues(bottom = BOTTOM)) {
        item { T("Settings", 24, FontWeight.Bold, m = Modifier.padding(16.dp, 14.dp)) }
        item { if (Account.signedIn) Row(Modifier.padding(16.dp, 8.dp), verticalAlignment = Alignment.CenterVertically) { Avatar(56.dp) {}; Spacer(Modifier.width(14.dp)); Column { T(Account.name ?: "Your account", 18, FontWeight.Bold); T(Account.email ?: "", 13, c = Gray); T(Account.syncError ?: "Synced with your other devices", 13, c = if (Account.syncError == null) Green else Color(0xFFFFB04D)) } } else Row2("Sign in", "Your liked songs and playlists on every device.") }
        item { Head("MUSIC"); Row2("Female Music", "Show songs by female vocalists.") { Switch(K.female, { K.allowFemale(it) }, colors = SwitchDefaults.colors(checkedTrackColor = Green, checkedThumbColor = Color.White)) }; Row2("Theme", "Spotify. More themes are coming to Android.") }
        item { Head("LISTENING"); Row2("Listening history", "Every song you listen to for 30 seconds or more is saved to your Shir account, for a year-end Rewind. The app admin can see this history.") { T("Saved", 14, c = Gray) }; Row2("Listening activity", if (Activity.on) "On. The app admin can see what you're playing." else "Off.") }
        item { Head("SHIR"); val u = Updater.new; Row2("Version ${app.version}", Updater.trouble ?: if (u != null) "Shir ${u.version} is ready to install." else "This is the newest version.", { if (u != null) Updater.install() else Updater.check() }) { if (u != null) T(Updater.progress?.let { "${(it * 100).toInt()}%" } ?: "Install", 14, FontWeight.Bold, Green) }
            Row2("Technical log", "For finding out what went wrong.", { log = !log }) { if (log) T("Copy", 14, FontWeight.Bold, Green, m = Modifier.press { clip.setText(AnnotatedString(Log.lines.joinToString("\n"))) }) } }
        if (log) items(Log.lines.takeLast(80).reversed()) { T(it, 11, c = Gray, lines = 3, m = Modifier.padding(16.dp, 2.dp)) }
        if (Account.signedIn) item { Row2("Sign out", null, { out = true }) }
    }
    if (out) AlertDialog({ out = false }, { TextButton({ out = false; Account.signOut() }) { T("Sign out", 15, FontWeight.Bold, Green) } }, dismissButton = { TextButton({ out = false }) { T("Cancel", 15) } }, title = { T("Sign out?", 20, FontWeight.Bold) }, text = { T("Your music stays in your account.", 15, c = Gray, lines = 3) }, containerColor = Card)
}
@Composable fun MustUpdate() = Page { Spacer(Modifier.height(90.dp)); Icon(Icons.Rounded.SystemUpdate, null, Modifier.size(64.dp), Green); Spacer(Modifier.height(18.dp)); T("Update Shir to carry on", 26, FontWeight.Bold, lines = 2, align = TextAlign.Center); Spacer(Modifier.height(10.dp)); T("This version is too old. Your music, playlists and downloads stay as they are.", 15, c = Gray, lines = 4, align = TextAlign.Center); Spacer(Modifier.height(28.dp)); Pill(Updater.progress?.let { "Downloading ${(it * 100).toInt()}%" } ?: "Install Shir ${Updater.new?.version ?: ""}", true, true) { Updater.install() }; Updater.trouble?.let { T(it, 14, c = Color(0xFFFFB04D), lines = 3, m = Modifier.padding(top = 14.dp)) } }
