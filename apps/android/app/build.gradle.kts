import java.io.File
import java.util.zip.ZipFile

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

// FE-C3 may change this one constant before the first public release.
val publicApplicationId = "app.flightday"
// Public release is intentionally unsigned; signing happens only on the Mac.

val haPolicyText = rootProject.file("../web/js/ha-credentials.js").readText()
val haPolicy = groovy.json.JsonSlurper().parseText(haPolicyText.substringAfter("const POLICY = ").substringBefore(";")) as Map<*, *>
val haGenerated = layout.buildDirectory.dir("generated/haPolicy")
val generateHaPolicy = tasks.register("generateHaPolicy") {
    inputs.file(rootProject.file("../web/js/ha-credentials.js")); outputs.dir(haGenerated)
    doLast {
        val dest = haGenerated.get().file("app/flightday/HaPolicyGenerated.kt").asFile
        dest.parentFile.mkdirs()
        dest.writeText("package app.flightday\ninternal object HaPolicyGenerated { val authority = Regex(" + groovy.json.JsonOutput.toJson(haPolicy["authority"]) + ") }\n")
    }
}
tasks.matching { it.name.startsWith("compilePublic") && it.name.endsWith("Kotlin") }.configureEach { dependsOn(generateHaPolicy) }

val publicAssets = layout.buildDirectory.dir("generated/publicAssets")
val syncPublicWeb by tasks.registering(Sync::class) {
    val allowlist = rootProject.file("public-web-files.txt")
    inputs.file(allowlist)
    allowlist.readLines().forEach { path ->
        val override = rootProject.file("public-web-overrides/$path")
        val common = if (path.startsWith("fixtures/")) rootProject.file("../../$path")
            else rootProject.file("../web/$path")
        val source = if (override.isFile) override else common
        require(source.isFile) { "Missing public Android source asset: $path" }
        from(source) { into(path.substringBeforeLast('/', "")) }
    }
    from(rootProject.files("../../THIRD_PARTY_NOTICES.md", "../../NOTICE")) { into("vendor") }
    into(publicAssets.map { it.dir("web") })
    doFirst {
        val canonical = rootProject.file("../../fixtures/demo-house")
        require(canonical.resolve("manifest.json").isFile) { "Missing canonical demo house" }
        val manifest = groovy.json.JsonSlurper().parse(canonical.resolve("manifest.json")) as Map<*, *>
        fun checkFiles(value: Any?) {
            when (value) {
                is String -> require(canonical.resolve(value).isFile) { "Missing canonical demo dependency" }
                is Map<*, *> -> value.values.forEach { checkFiles(it) }
                is List<*> -> value.forEach { checkFiles(it) }
            }
        }
        checkFiles(manifest["files"])
    }
    inputs.file(file("src/public/public-alarm-setup.js"))
    inputs.file(file("src/public/web-patches.json"))
    inputs.file(file("src/public/webview83.js"))
    inputs.file(file("src/public/globe-webview83.js"))
    // FE-W11 deny rules remain in force, including its private artwork quarantine.
    exclude("**/.DS_Store", "**/*.local.*", "**/house.local.json", "**/.env", "**/.env.*", "**/*.token", "**/*.key", "**/*.jks", "test/**")
    exclude("img/liftoff-*", "img/dawn-*", "house-assets.local/**")
    doLast {
        val patches = groovy.json.JsonSlurper().parse(file("src/public/web-patches.json")) as Map<*, *>
        patches.forEach { (name, changes) ->
            val target = publicAssets.get().file(name.toString()).asFile
            if (!target.exists()) return@forEach
            var text = target.readText()
            (changes as List<*>).forEach { change ->
                val pair = change as List<*>
                require(text.contains(pair[0].toString())) { "Public patch preimage changed" }
                text = text.replace(pair[0].toString(), pair[1].toString())
            }
            target.writeText(text)
        }
        file("src/public/globe-webview83.js").copyTo(publicAssets.get().file("web/vendor/globe.gl.min.js").asFile, overwrite = true)
        val adapter = publicAssets.get().file("web/js/onboarding/android-native.js").asFile
        adapter.appendText("\n" + file("src/public/public-alarm-setup.js").readText())
        val index = publicAssets.get().file("web/index.html").asFile
        index.writeText(index.readText().replace("<head>", "<head><script>window.FlightDayPublicAssets=true;" + file("src/public/webview83.js").readText() + "</script>").replace("<script src=\"js/app.js\"></script>", "<script src=\"js/onboarding/android-native.js\"></script>\n<script src=\"js/app.js\"></script>"))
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
    buildTypes {
        debug { isMinifyEnabled = false }
        release { isMinifyEnabled = false; isDebuggable = false; signingConfig = null }
    }
    // Debug retains the SDK debug signer; release never falls back to it.
    productFlavors.getByName("public").signingConfig = null
    compileOptions { sourceCompatibility = JavaVersion.VERSION_17; targetCompatibility = JavaVersion.VERSION_17 }
    kotlinOptions { jvmTarget = "17" }
    sourceSets {
        getByName("main") { java.setSrcDirs(listOf("src/shared/java")); manifest.srcFile("src/flavor-base.xml") }
        getByName("public") {
            java.srcDir(haGenerated); java.srcDir("src/main/java"); manifest.srcFile("src/public/AndroidManifest.xml"); assets.srcDir(publicAssets)
        }
    }
    buildFeatures { buildConfig = true }
    lint { abortOnError = false; checkReleaseBuilds = false }
}

tasks.withType<org.gradle.api.tasks.testing.Test>().configureEach { maxHeapSize = "256m"; maxParallelForks = 1 }

tasks.matching { it.name.startsWith("mergePublic") && it.name.endsWith("Assets") }.configureEach { dependsOn(syncPublicWeb) }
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
