plugins {
    id("com.android.application"); id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose"); id("org.jetbrains.kotlin.plugin.serialization")
}
val signing = System.getenv("SHIR_KEYSTORE")
android {
    namespace = "com.shirmusic.app"
    compileSdk = 36
    defaultConfig { applicationId = "com.shirmusic.app"; minSdk = 26; targetSdk = 36; versionCode = (System.getenv("SHIR_BUILD") ?: "1").toInt(); versionName = "1.6"; buildConfigField("boolean", "LAB", "false") }
    signingConfigs { if (signing != null) create("shir") { storeFile = file(signing); storePassword = System.getenv("SHIR_KEYSTORE_PASSWORD"); keyAlias = "shir"; keyPassword = System.getenv("SHIR_KEYSTORE_PASSWORD") } }
    buildTypes {
        release { isMinifyEnabled = true; isShrinkResources = true; proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro"); if (signing != null) signingConfig = signingConfigs.getByName("shir") }
        debug { applicationIdSuffix = ".debug" }
        // What the emulator check uses: built exactly like the real app, but opens without an account and plays a sample.
        create("lab") { initWith(getByName("release")); applicationIdSuffix = ".lab"; signingConfig = signingConfigs.getByName("debug"); matchingFallbacks += "release"; buildConfigField("boolean", "LAB", "true") }
    }
    compileOptions { sourceCompatibility = JavaVersion.VERSION_17; targetCompatibility = JavaVersion.VERSION_17 }
    buildFeatures { compose = true; buildConfig = true }
    lint { checkReleaseBuilds = false; abortOnError = false }
    packaging { resources.excludes += setOf("META-INF/*.version", "META-INF/LICENSE*", "DebugProbesKt.bin") }
}
kotlin { jvmToolchain(21); compilerOptions { jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17); freeCompilerArgs.add("-opt-in=androidx.media3.common.util.UnstableApi,androidx.compose.foundation.ExperimentalFoundationApi,androidx.compose.material3.ExperimentalMaterial3Api") } }

// The YouTube engine is the iPhone app's own file: one fix there fixes both apps.
val engine = tasks.register<Copy>("engine") { from("../../swift/ShirLab/Sources/ShirLab/Resources/shir.js"); into(layout.buildDirectory.dir("engine")) }
android.sourceSets["main"].assets.srcDir(layout.buildDirectory.dir("engine"))
tasks.named("preBuild") { dependsOn(engine) }

dependencies {
    implementation(project(":kosher"))
    implementation(platform("androidx.compose:compose-bom:2025.09.01"))
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-extended")
    implementation("androidx.compose.ui:ui-tooling-preview")
    implementation("androidx.activity:activity-compose:1.11.0")
    implementation("androidx.core:core-ktx:1.17.0")
    implementation("androidx.webkit:webkit:1.14.0")
    implementation("androidx.lifecycle:lifecycle-process:2.9.4")
    implementation("androidx.media3:media3-exoplayer:1.8.0")
    implementation("androidx.media3:media3-session:1.8.0")
    implementation("com.squareup.okhttp3:okhttp:4.12.0")
    implementation("io.coil-kt.coil3:coil-compose:3.3.0")
    implementation("io.coil-kt.coil3:coil-network-okhttp:3.3.0")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.10.2")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-guava:1.10.2")
    testImplementation(kotlin("test")); testImplementation("junit:junit:4.13.2")
}
