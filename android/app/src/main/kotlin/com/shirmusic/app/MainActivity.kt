package com.shirmusic.app

import android.content.Intent
import android.os.Build
import android.os.Bundle
import androidx.activity.*
import androidx.activity.compose.*
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.*
import androidx.compose.animation.core.*
import androidx.compose.foundation.*
import androidx.compose.foundation.gestures.*
import androidx.compose.foundation.layout.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.ui.*
import androidx.compose.ui.graphics.*
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.*
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.*
import kotlinx.coroutines.*

class MainActivity : ComponentActivity() {
    private val ask = registerForActivityResult(ActivityResultContracts.RequestPermission()) {}
    override fun onCreate(b: Bundle?) {
        enableEdgeToEdge(SystemBarStyle.dark(0), SystemBarStyle.dark(0)); super.onCreate(b)
        // The check on GitHub, for when YouTube gives its servers nothing: three made-up songs, all playing the sample.
        if (BuildConfig.LAB && intent.getBooleanExtra("sample", false)) Hub.play((1..3).map { Track("sample0000$it", "Sample $it", listOf(ArtistRef("Avraham Fried")), duration = 150) })
        if (intent.getBooleanExtra("player", false) && Hub.current != null) Sheet.go(true)
        setContent { MaterialTheme(darkColorScheme(primary = Green, background = Base, surface = Base, onSurface = Color.White, onBackground = Color.White)) {
            // Shir reads left to right in every language; Hebrew titles still run the right way.
            CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr, LocalContentColor provides Color.White) { Root { if (Build.VERSION.SDK_INT >= 33) ask.launch(android.Manifest.permission.POST_NOTIFICATIONS) } } } }
    }
    override fun onNewIntent(i: Intent) { super.onNewIntent(i); if (i.getBooleanExtra("player", false) && Hub.current != null) Sheet.go(true) }
}

@Composable private fun Root(notifications: () -> Unit) {
    if (!Account.allowed) { AccountGate(); if (Updater.must) MustUpdate(); return }
    val scope = rememberCoroutineScope(); var h by remember { mutableFloatStateOf(1f) }
    DisposableEffect(scope) { Sheet.scope = scope; onDispose { if (Sheet.scope === scope) Sheet.scope = null } }
    LaunchedEffect(Hub.current == null) { if (Hub.current == null) Sheet.close() }
    LaunchedEffect(Hub.playing) { if (Hub.playing && !Prefs.on("askedNotes")) { Prefs.on("askedNotes", false, true); notifications() } }
    BackHandler(!Sheet.open && (Nav.stack.isNotEmpty() || Nav.tab != Tab.HOME)) { if (Nav.stack.isNotEmpty()) Nav.back() else Nav.pick(Tab.HOME) }

    Box(Modifier.fillMaxSize().watchesFinger().background(Color.Black).onSizeChanged { h = it.height.toFloat().coerceAtLeast(1f) }) {
        // The page moves up and back a little as the player comes over it.
        Box(Modifier.fillMaxSize().graphicsLayer { val p = Sheet.at; scaleX = 1 - 0.07f * p; scaleY = scaleX; translationY = -30.dp.toPx() * p }.background(Base)) { Pages() }
        Box(Modifier.align(Alignment.BottomCenter).fillMaxWidth()) {
            fun Modifier.goes() = graphicsLayer { translationY = Sheet.at * 190.dp.toPx() }
            Column {
                // The box that feels the finger stays where it is; only what's in it moves.
                Box(Modifier.fillMaxWidth().pullsUp { h }, Alignment.Center) { Box(Modifier.matchParentSize().goes().background(Brush.verticalGradient(listOf(Color.Transparent, Base)))); Mini(Modifier.widthIn(max = 520.dp).goes()) { Sheet.go(true) } }
                Box(Modifier.goes().background(Base)) { Tabs() }        // solid, however tall the phone's own buttons make it
            }
        }
        val showing by remember { derivedStateOf { Sheet.at > 0f } }
        // Ready below the screen as soon as there's a song, so the first swipe doesn't have to wait for it to be made.
        if (Hub.current != null) Box(Modifier.fillMaxSize().offset { IntOffset(0, ((1 - Sheet.at) * h).toInt()) }) { CompositionLocalProvider(LocalShown provides showing) { PlayerSheet(h) } }
        Menus()
        UpdateNote(Modifier.align(Alignment.TopCenter))
        Gate.need?.let { GateScreen(it) }
        if (Updater.must) MustUpdate()
    }
}
@Composable private fun Pages() { val keep = rememberSaveableStateHolder()
    // Pages slide over each other, and tabs slide the way they lie in the bar.
    AnimatedContent(Nav.tab, transitionSpec = { val d = if (targetState > initialState) 1 else -1; val s = spring<IntOffset>(0.95f, 500f); slideInHorizontally(s) { it * d } togetherWith slideOutHorizontally(s) { -it * d } }, label = "tab") { tab ->
        val stack = Nav.stacks.getValue(tab)
        AnimatedContent(stack.size to stack.lastOrNull(), transitionSpec = { val s = spring<IntOffset>(0.95f, 450f); if (targetState.first >= initialState.first) (slideInHorizontally(s) { it } togetherWith slideOutHorizontally(s) { -it / 3 }) else (slideInHorizontally(s) { -it / 3 } togetherWith slideOutHorizontally(s) { it }).apply { targetContentZIndex = -1f } }, label = "page") { (n, r) ->
            keep.SaveableStateProvider("$tab/$n/${r.hashCode()}") { Box(Modifier.fillMaxSize().background(Base)) { when (r) {
                null -> when (tab) { Tab.HOME -> Home(); Tab.SEARCH -> Search(); Tab.LIBRARY -> LibraryScreen(); Tab.SETTINGS -> Settings() }
                is Route.Album -> AlbumScreen(r.id, r.hint, null); is Route.SongAlbum -> AlbumScreen(r.t.album?.id?.takeIf { it.startsWith("MPRE") } ?: "", null, r.t)
                is Route.Artist -> ArtistScreen(r.a); is Route.ListPage -> PlaylistScreen(r.id); is Route.Theme -> ThemeScreen(r.title, r.query); Route.Liked -> LikedScreen(); Route.Downloads -> DownloadsScreen() } } }
        } } }
@Composable private fun Tabs() = Row(Modifier.fillMaxWidth().navigationBarsPadding().padding(8.dp, 6.dp, 8.dp, 4.dp)) { Tab.entries.forEach { t -> val on = Nav.tab == t
    val icon = when (t) { Tab.HOME -> if (on) Icons.Rounded.Home else Icons.Outlined.Home; Tab.SEARCH -> Icons.Rounded.Search; Tab.LIBRARY -> if (on) Icons.Rounded.LibraryMusic else Icons.Outlined.LibraryMusic; Tab.SETTINGS -> if (on) Icons.Rounded.Settings else Icons.Outlined.Settings }
    Column(Modifier.weight(1f).press(t.label) { Nav.pick(t) }.semantics { selected = on; role = Role.Tab }.padding(vertical = 4.dp), horizontalAlignment = Alignment.CenterHorizontally) { val c = if (on) Color.White else Color(0x9EFFFFFF); Icon(icon, null, Modifier.size(25.dp), c); Spacer(Modifier.height(3.dp)); T(t.label, 11, if (on) FontWeight.SemiBold else FontWeight.Medium, c) } } }
@Composable private fun UpdateNote(m: Modifier) { var gone by remember { mutableStateOf<String?>(null) }; val u = Updater.new
    AnimatedVisibility(u != null && gone != u.version && !Updater.must, m, enter = slideInVertically { -it * 2 }, exit = slideOutVertically { -it * 2 }) { Row(Modifier.statusBarsPadding().padding(12.dp, 6.dp).widthIn(max = 480.dp).background(Color(0xFF2E2E2E), androidx.compose.foundation.shape.RoundedCornerShape(14.dp)).press("Install the update") { Updater.install() }.padding(start = 14.dp), verticalAlignment = Alignment.CenterVertically) { Icon(Icons.Rounded.SystemUpdate, null, tint = Green); Spacer(Modifier.width(12.dp)); Column(Modifier.weight(1f).padding(vertical = 10.dp)) { T("Update available", 14, FontWeight.Bold); T(Updater.progress?.let { "Downloading ${(it * 100).toInt()}%" } ?: "Shir ${u?.version ?: ""} – tap to install", 12, c = Gray) }; IconBtn(Icons.Rounded.Close, "Later", Gray, 18) { gone = u?.version } } } }
