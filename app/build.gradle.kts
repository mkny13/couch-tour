import java.util.Properties

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.compose)
    alias(libs.plugins.kotlin.serialization)
    alias(libs.plugins.ksp)
}

/**
 * Release signing comes from local.properties, which is gitignored — the keystore and its
 * passwords must never land in the repo. If release.storeFile isn't set, the release build
 * type is left unsigned (fine for CI/local verification builds); if it is set, the keystore
 * it points at must actually exist, or the build fails below with a clear message instead of
 * a confusing signing-tool error.
 */
val localProperties = Properties().apply {
    val file = rootProject.file("local.properties")
    if (file.exists()) file.inputStream().use { load(it) }
}
val releaseStoreFile = localProperties.getProperty("release.storeFile")

fun gitVersionName(isBeta: Boolean): String {
    val cmd = if (isBeta) {
        "git tag -l 'v*' | sort -V | tail -n 1"
    } else {
        "gh release view --json tagName -q .tagName 2>/dev/null || (git tag -l 'v*' | sort -V | tail -n 1)"
    }
    return try {
        val proc = ProcessBuilder("sh", "-c", cmd).directory(rootDir).start()
        val out = proc.inputStream.bufferedReader().readText().trim().removePrefix("v")
        out.ifEmpty { if (isBeta) "0.51" else "0.50" }
    } catch (_: Exception) {
        if (isBeta) "0.51" else "0.50"
    }
}

android {
    namespace = "dev.mike.couchtour"
    compileSdk {
        version = release(37) {
            minorApiLevel = 1
        }
    }

    defaultConfig {
        applicationId = "dev.mike.couchtour"
        minSdk = 26
        targetSdk = 36
        versionCode = 1
        // A workflow_dispatch release build passes -PversionName=$TAG (see
        // build-debug-apk.yml) so BuildConfig.VERSION_NAME reflects the actual release tag
        // (e.g. "v0.23") rather than this static placeholder; local and plain CI push builds
        // fall back to git tag or release.
        val isBeta = project.findProperty("sideInstall") == "true"
        versionName = project.findProperty("versionName") as? String ?: gitVersionName(isBeta)
        manifestPlaceholders["appLabel"] = "Couch Tour"
        manifestPlaceholders["appIcon"] = "ic_launcher"
    }

    signingConfigs {
        if (releaseStoreFile != null) {
            create("release") {
                val file = rootProject.file(releaseStoreFile)
                if (!file.exists()) {
                    error(
                        "local.properties sets release.storeFile=$releaseStoreFile, but no " +
                            "keystore exists at that path. Generate one (see CLAUDE.md) or " +
                            "remove the release.* properties to produce an unsigned build."
                    )
                }
                storeFile = file
                storePassword = localProperties.getProperty("release.storePassword")
                keyAlias = localProperties.getProperty("release.keyAlias")
                keyPassword = localProperties.getProperty("release.keyPassword")
            }
        }
    }

    buildTypes {
        debug {
            // Staging by default (D314) so betas and local builds never touch real sync
            // history. The production APK is also an assembleDebug build, so CI passes
            // -PsyncProd=true for it; without that it paired against staging while the Mac
            // app used prod ("incorrect code", #757).
            val syncHost = if (project.findProperty("syncProd") == "true") {
                "couch-tour-sync"
            } else {
                "couch-tour-sync-staging"
            }
            buildConfigField(
                "String",
                "SYNC_BASE_URL",
                "\"https://$syncHost.mkastellec.workers.dev\""
            )
            // Opt-in only (-PsideInstall=true): a distinct applicationId so this build
            // installs alongside the regular debug sideload rather than updating over it —
            // for trying a risky change without disturbing the working install. Every
            // ordinary debug build (local or CI) is unaffected and keeps sharing one
            // applicationId/signing key so it always updates in place, per
            // build-debug-apk.yml's own reasoning.
            if (project.findProperty("sideInstall") == "true") {
                applicationIdSuffix = ".beta"
                versionNameSuffix = "-beta"
                manifestPlaceholders["appLabel"] = "Couch Tour Beta"
                // A ribboned launcher icon, so the side-installed build is visually
                // distinguishable from the regular app in the launcher/app drawer, not
                // just by label text.
                manifestPlaceholders["appIcon"] = "ic_launcher_beta"
            }
        }
        release {
            buildConfigField(
                "String",
                "SYNC_BASE_URL",
                "\"https://couch-tour-sync.mkastellec.workers.dev\""
            )
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
            if (releaseStoreFile != null) {
                signingConfig = signingConfigs.getByName("release")
            }
        }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    buildFeatures {
        compose = true
        buildConfig = true
    }
    testOptions {
        unitTests {
            // Robolectric needs the merged manifest and resources.
            isIncludeAndroidResources = true
        }
    }
}

ksp {
    arg("room.schemaLocation", "$projectDir/schemas")
}

kotlin {
    compilerOptions {
        jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
    }
}

dependencies {
    implementation(libs.androidx.core.ktx)
    implementation(libs.androidx.lifecycle.runtime.ktx)
    implementation(libs.androidx.lifecycle.viewmodel.compose)
    implementation(libs.androidx.activity.compose)

    implementation(platform(libs.androidx.compose.bom))
    implementation(libs.androidx.ui)
    implementation(libs.androidx.ui.graphics)
    implementation(libs.androidx.ui.tooling.preview)
    implementation(libs.androidx.material3)
    implementation(libs.androidx.material.icons.extended)
    implementation(libs.androidx.navigation.compose)
    debugImplementation(libs.androidx.ui.tooling)

    implementation(libs.media3.exoplayer)
    implementation(libs.media3.datasource)
    implementation(libs.media3.session)
    implementation(libs.media3.common)
    implementation(libs.media3.cast)
    implementation(libs.media3.ui)

    // Cast discovery and the session lifecycle. mediarouter arrives transitively with the
    // Cast framework, but the device picker is ours and uses it directly, so it's declared.
    implementation(libs.play.services.cast.framework)
    implementation(libs.androidx.mediarouter)

    implementation(libs.androidx.room.runtime)
    implementation(libs.androidx.room.ktx)
    ksp(libs.androidx.room.compiler)

    implementation(libs.okhttp)
    implementation(libs.kotlinx.serialization.json)
    // NewPipeExtractor pulls okhttp transitively; keeping it out of the resolution means
    // the app's audited 4.12.0 (see the version catalog header) stays the single copy on
    // the classpath — our own Downloader injects it into NewPipe, so nothing is lost.
    implementation(libs.newpipe.extractor) { exclude(group = "com.squareup.okhttp3") }
    implementation(libs.coil.compose)
    implementation(libs.androidx.palette.ktx)
    implementation(libs.androidx.security.crypto)
    implementation(libs.androidx.work.runtime.ktx)

    // Google TV / Android TV foundation (#182): the Leanback-launched entry point renders
    // with Compose for TV, not the phone's material3 screens.
    implementation(libs.androidx.tv.foundation)
    implementation(libs.androidx.tv.material)

    implementation(libs.zxing.core)
    implementation(libs.androidx.camera.core)
    implementation(libs.androidx.camera.camera2)
    implementation(libs.androidx.camera.lifecycle)
    implementation(libs.androidx.camera.view)
    implementation(libs.mlkit.barcode.scanning)

    testImplementation(libs.junit)
    testImplementation(libs.robolectric)
    testImplementation(libs.okhttp.mockwebserver)
    testImplementation(libs.kotlinx.coroutines.test)
    testImplementation(libs.androidx.test.core)
    testImplementation(libs.androidx.room.testing)
    testImplementation(libs.androidx.work.testing)
    testImplementation(platform(libs.androidx.compose.bom))
    testImplementation(libs.androidx.ui.test.junit4)
    debugImplementation(libs.androidx.ui.test.manifest)
}
