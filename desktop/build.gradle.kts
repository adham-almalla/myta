plugins {
    kotlin("jvm") version "2.4.20"
    kotlin("plugin.serialization") version "2.4.20"
    application
}

repositories {
    mavenCentral()
}

kotlin {
    jvmToolchain(21)
}

// Upstream Visor's core modules, compiled as plain JVM. Only the files that touch Android are left out;
// their Mac counterparts live in src/main/kotlin.
val upstream = file("../upstream/core")
val upstreamSources = tasks.register<Sync>("upstreamSources") {
    into(layout.buildDirectory.dir("upstream/kotlin"))
    for (module in listOf("protocol", "session", "connection")) from("$upstream/$module/src/main/kotlin")
    from("$upstream/settings/src/main/kotlin") {
        exclude("**/Contacts.kt")
    }
    from("$upstream/transport/src/main/kotlin") {
        exclude("**/BluetoothLeTransport.kt", "**/LeKeeper.kt", "**/BluetoothRfcommTransport.kt")
    }
    from("$upstream/identity/src/main/kotlin") {
        exclude("**/KeystoreSealer.kt")
    }
    from("$upstream/media/src/main/kotlin") {
        include("**/Airship.kt", "**/Captures.kt", "**/Proto.kt")
    }
}

sourceSets.main {
    kotlin.srcDir(upstreamSources)
    resources.srcDir("$upstream/identity/src/main/resources")
    resources.srcDir("$upstream/settings/src/main/resources")
}

dependencies {
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-core:1.10.2")
    implementation("org.jetbrains.kotlinx:kotlinx-serialization-json:1.11.0")
    implementation("org.bouncycastle:bcprov-jdk18on:1.86")
    // Android ships org.json; upstream's settings catalogue reads it.
    implementation("org.json:json:20250517")
}

application {
    mainClass.set("visor.mac.MainKt")
    applicationName = "visor-jvm"
}
