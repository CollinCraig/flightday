import java.io.File
import java.util.Properties
import java.util.zip.ZipFile

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

// FE-C3 may change this one constant before the first public release.
val publicApplicationId = "app.flightday"
val signingProperties = Properties().apply {
    val local = rootProject.file("local.properties")
    if (local.exists()) local.inputStream().use { load(it) }
}
fun signingValue(name: String): String? = System.getenv(name)?.takeIf { it.isNotBlank() }
    ?: signingProperties.getProperty(name)?.takeIf { it.isNotBlank() }
val releaseKey = signingValue("FD_RELEASE_STORE_FILE")
val releaseFields = listOf("FD_RELEASE_STORE_PASSWORD", "FD_RELEASE_KEY_ALIAS", "FD_RELEASE_KEY_PASSWORD")
if (releaseKey != null) {
    require(File(releaseKey).isAbsolute && !file(releaseKey).canonicalPath.startsWith(rootProject.projectDir.parentFile.canonicalPath + "/")) { "Release keystore must be outside the repository" }
    require(releaseFields.all { signingValue(it) != null }) { "Release signing configuration is incomplete" }
}

val publicAssets = layout.buildDirectory.dir("generated/publicAssets")
val houseAssets = layout.buildDirectory.dir("generated/houseAssets")
val syncPublicWeb by tasks.registering(Sync::class) {
    from(rootProject.file("../web")); into(publicAssets.map { it.dir("web") })
    // FE-W11 deny rules remain in force, including its private artwork quarantine.
    exclude("**/.DS_Store", "**/*.local.*", "**/house.local.json", "**/.env", "**/.env.*", "**/*.token", "**/*.key", "**/*.jks", "test/**")
    exclude("img/liftoff-*", "img/dawn-*", "house-assets.local/**")
    doLast {
        val index = publicAssets.get().file("web/index.html").asFile
        index.writeText(index.readText().replace("<script src=\"js/app.js\"></script>", "<script src=\"js/onboarding/android-native.js\"></script>\n<script src=\"js/app.js\"></script>"))
    }
}
val syncHouseWeb by tasks.registering(Sync::class) {
    // Compatibility verification supplies the exact 1.9.0 extracted assets directory.
    // Normal coordinator house batches can use the current web source.
    from(providers.gradleProperty("flightdayHouseWeb").map { file(it) }.orElse(rootProject.file("../web")))
    into(houseAssets.map { it.dir("web") }); exclude("**/.DS_Store", "test/**")
    doLast {
        val web = houseAssets.get().dir("web")
        val index = web.file("index.html").asFile
        val adapter = "<script src=\"js/onboarding/android-native.js\"></script>"
        if (!index.readText().contains(adapter) && !providers.gradleProperty("flightdayHouseWeb").isPresent) {
            index.writeText(index.readText().replace("<script src=\"js/app.js\"></script>", adapter + "\n<script src=\"js/app.js\"></script>"))
        }
        val catalog = "<script src=\"house-wallpapers.local.js\"></script>"
        if (web.file("house-wallpapers.local.js").asFile.exists() && !index.readText().contains(catalog)) {
            index.writeText(index.readText().replace("<script src=\"backgrounds.js\"></script>", catalog + "\n<script src=\"backgrounds.js\"></script>"))
        }
    }
}

android {
    namespace = publicApplicationId
    compileSdk = 36
    defaultConfig { minSdk = 29; versionCode = 18; versionName = "1.9.0" }
    flavorDimensions += "distribution"
    productFlavors {
        create("public") { dimension = "distribution"; applicationId = publicApplicationId; targetSdk = 36; versionCode = 19; versionName = "2.0.0-dev" }
    }
    signingConfigs {
        if (releaseKey != null) create("publicRelease") {
            storeFile = file(releaseKey); storePassword = signingValue("FD_RELEASE_STORE_PASSWORD")
            keyAlias = signingValue("FD_RELEASE_KEY_ALIAS"); keyPassword = signingValue("FD_RELEASE_KEY_PASSWORD")
        }
    }
    buildTypes {
        debug { isMinifyEnabled = false }
        release { isMinifyEnabled = false; signingConfig = null }
    }
    productFlavors.getByName("public").signingConfig = if (releaseKey != null) signingConfigs.getByName("publicRelease") else signingConfigs.getByName("debug")
    compileOptions { sourceCompatibility = JavaVersion.VERSION_17; targetCompatibility = JavaVersion.VERSION_17 }
    kotlinOptions { jvmTarget = "17" }
    sourceSets {
        getByName("main") { java.setSrcDirs(listOf("src/shared/java")); manifest.srcFile("src/flavor-base.xml") }
        getByName("public") {
            java.srcDir("src/main/java"); manifest.srcFile("src/public/AndroidManifest.xml"); assets.srcDir(publicAssets)
        }
    }
    buildFeatures { buildConfig = true }
    lint { abortOnError = false; checkReleaseBuilds = false }
}

tasks.withType<org.gradle.api.tasks.testing.Test>().configureEach { maxHeapSize = "256m"; maxParallelForks = 1 }

tasks.matching { it.name.startsWith("mergePublic") && it.name.endsWith("Assets") }.configureEach { dependsOn(syncPublicWeb) }
tasks.matching { it.name.startsWith("mergeHouse") && it.name.endsWith("Assets") }.configureEach { dependsOn(syncHouseWeb) }
for (build in listOf("Debug", "Release")) {
    val verify = tasks.register("verifyPublic${build}Apk") {
        dependsOn("packagePublic$build")
        doLast {
            val apks = fileTree(layout.buildDirectory.dir("outputs/apk/public/${build.lowercase()}")) { include("*.apk") }
            require(!apks.isEmpty) { "No public APK to inspect" }
            apks.forEach { apk -> ZipFile(apk).use { zip ->
                val denied = zip.entries().asSequence().map { it.name }.filter {
                    it.substringAfterLast('/').contains(Regex("\\.local\\.")) || it.endsWith("/house.local.json") || it.contains("house-assets.local/")
                }.toList()
                require(denied.isEmpty()) { "Private asset found in public APK" }
            } }
        }
    }
    tasks.matching { it.name == "assemblePublic$build" }.configureEach { dependsOn(verify) }
}

dependencies {
    implementation("androidx.webkit:webkit:1.14.0")
    implementation("androidx.media3:media3-exoplayer:1.4.1")
    testImplementation("junit:junit:4.13.2")
}

// The public export omits the entire private house source set and its flavor script.
val privateHouseFlavor = file("src/house/flavor.gradle")
if (privateHouseFlavor.exists()) apply(from = privateHouseFlavor)
