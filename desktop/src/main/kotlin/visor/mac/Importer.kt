package visor.mac

import com.macedonga.visor.core.connection.GlassesLink
import com.macedonga.visor.core.connection.GlassesTarget
import com.macedonga.visor.core.identity.IdentityBundle
import com.macedonga.visor.core.media.Asset
import com.macedonga.visor.core.media.Capture
import com.macedonga.visor.core.media.JoinResult
import com.macedonga.visor.core.media.LINK_BLUETOOTH
import com.macedonga.visor.core.media.LINK_WIFI
import com.macedonga.visor.core.media.MT_CAPTURE
import com.macedonga.visor.core.media.MT_DELETE_FAIL
import com.macedonga.visor.core.media.MT_DELETE_OK
import com.macedonga.visor.core.media.MT_DESTROY_SOFT_AP
import com.macedonga.visor.core.media.MT_JOIN_ACCESS_POINT_RESULT
import com.macedonga.visor.core.media.MT_LEAVE_ACCESS_POINT
import com.macedonga.visor.core.media.MT_LINK_CHANGE_OK
import com.macedonga.visor.core.media.MT_LIST_DONE
import com.macedonga.visor.core.media.MT_SOFT_AP_INFO
import com.macedonga.visor.core.media.Received
import com.macedonga.visor.core.media.SVC_ATC
import com.macedonga.visor.core.media.SVC_MEDIA
import com.macedonga.visor.core.media.SoftApInfo
import com.macedonga.visor.core.media.createSoftAp
import com.macedonga.visor.core.media.deleteCapture
import com.macedonga.visor.core.media.enumerateCaptures
import com.macedonga.visor.core.media.joinAccessPoint
import com.macedonga.visor.core.media.parseCapture
import com.macedonga.visor.core.media.parseJoinResult
import com.macedonga.visor.core.media.parseSoftApInfo
import com.macedonga.visor.core.media.requestAsset
import com.macedonga.visor.core.media.requestCapture
import com.macedonga.visor.core.media.sizeWords
import com.macedonga.visor.core.session.LinkState
import com.macedonga.visor.core.session.LinkStateChanged
import com.macedonga.visor.core.session.ProtocolError
import java.io.File
import java.security.SecureRandom
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Collections
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

/** One import, as upstream's MediaImport does it, minus the Android gallery: files land in a folder. */
class Importer(private val stack: Stack, private val args: Args) {
    private val connection = stack.connection
    private val receiver = stack.receiver
    private val out = File(args["out"] ?: (System.getProperty("user.home") + "/Pictures/Myta"))

    private val captures = ConcurrentHashMap<String, Capture>()
    private val listed = CompletableDeferred<Unit>()
    private val joined = CompletableDeferred<JoinResult>()
    private val softAp = CompletableDeferred<SoftApInfo>()
    private var softApSsid = ""
    private var softApPassword = ""

    // Asset ids asked for and not here yet: the photo or video, a live photo's clip, and the motion logs.
    private val awaited: MutableSet<String> = Collections.synchronizedSet(HashSet())
    // Captures whose photo or video has come over, and those finished into the out folder.
    private val received: MutableSet<String> = Collections.synchronizedSet(LinkedHashSet())
    private val saved: MutableSet<String> = Collections.synchronizedSet(LinkedHashSet())
    private var chosen: List<Capture> = emptyList()

    suspend fun run() {
        val bundle = store.load() ?: fail("no glasses set up yet: visor setup <uuid>")
        out.mkdirs()
        listen()
        say("Connecting to ${bundle.serial}")
        stack.connect()

        connection.submit { enumerateCaptures(it) }
        withTimeoutOrNull(30_000) { listed.await() } ?: fail("the glasses did not send their capture list")
        val done = index()
        chosen = captures.values
            .filter { it.isMedia && (args.has("all") || it.isNew) && it.handle !in done }
            .sortedBy { it.timestampNs }
        say("${captures.size} captures on the glasses, ${chosen.size} to import")
        // Captures an earlier run saved here; --delete clears those off the glasses too.
        val imported = captures.values.map { it.handle }.filter { it in done }
        if (chosen.isEmpty()) {
            if (args.has("delete")) delete(imported)
            return stack.close()
        }
        for (c in chosen) say("  ${c.type.name.lowercase()} ${name(c)}  ${sizeWords(c.main?.size ?: 0)}")
        chosen.forEach { c -> c.wanted.forEach { awaited += it.id } }

        val wifi = args["wifi"]
        val ok = when {
            wifi != null -> overNetwork(bundle, wifi, args["pass"] ?: fail("--wifi needs --pass"))
            args.has("softap") -> overSoftAp(bundle)
            else -> overBluetooth()
        }
        develop()
        say(if (ok) "Imported ${saved.size} into $out" else "Imported ${saved.size} of ${chosen.size} into $out; run it again for the rest")

        if (args.has("delete")) delete(imported + saved)
        stack.close()
    }

    /** Delete captures from the glasses, only ever ones whose files are already saved here. */
    private suspend fun delete(handles: List<String>) {
        if (handles.isEmpty()) return
        withTimeoutOrNull(60_000) { connection.state.first { it.link == LinkState.READY } }
        say("Deleting ${handles.size} from the glasses")
        connection.submit { link -> handles.forEach { deleteCapture(link, it) } }
        delay(5_000)
    }

    private fun listen() {
        stack.scope.launch {
            connection.serviceData.collect { d ->
                when (d.serviceId) {
                    SVC_MEDIA -> when (d.messageType) {
                        MT_CAPTURE -> parseCapture(d.payload)?.let { captures[it.handle] = it }
                        MT_LIST_DONE -> listed.complete(Unit)
                        MT_LINK_CHANGE_OK -> Unit
                        MT_DELETE_OK -> say("  deleted ${d.payload.decodeToString().trimEnd('\u0000').take(8)} from the glasses")
                        MT_DELETE_FAIL -> say("  the glasses kept one: ${d.payload.decodeToString().trimEnd('\u0000')}")
                        else -> if (d.messageType >= 0x8000) say("  the glasses refused a request (0x%04x)".format(d.messageType))
                    }
                    SVC_ATC -> when (d.messageType) {
                        MT_JOIN_ACCESS_POINT_RESULT -> joined.complete(parseJoinResult(d.payload))
                        MT_SOFT_AP_INFO -> softAp.complete(parseSoftApInfo(d.payload, softApSsid, softApPassword))
                    }
                }
            }
        }
        stack.scope.launch { receiver.notes.collect { say("  $it") } }
        stack.scope.launch { receiver.received.collect(::keep) }
    }

    /** Queue the chosen captures for [linkType]. Ask first: once on Wi-Fi the glasses leave Bluetooth. */
    private suspend fun queue(link: com.macedonga.visor.core.session.DataXConnection, linkType: Int) {
        for (c in chosen) {
            // An asset already delivered to some phone is skipped by the capture request: ask for it by name.
            if (linkType == LINK_WIFI) for (asset in c.wanted) if (asset.delivered) requestAsset(link, c.handle, asset.id)
            requestCapture(link, c.handle, linkType)
        }
    }

    private suspend fun overNetwork(bundle: IdentityBundle, ssid: String, password: String): Boolean {
        say("Asking the glasses to join $ssid")
        connection.submit { link ->
            queue(link, LINK_WIFI)
            joinAccessPoint(link, ssid, password)
        }
        val result = withTimeoutOrNull(45_000) { joined.await() } ?: fail("the glasses did not answer the Wi-Fi join")
        if (!result.ok) fail("the glasses could not join $ssid (${result.statusName}). WPA2 on 2.4 or 5 GHz works; WPA3-only does not")
        say("The glasses joined at ${result.address}:${result.port}")
        try {
            return receive(GlassesTarget(GlassesLink.Wifi(checkNotNull(result.address), result.port), bundle.serial), bundle)
        } finally {
            withContext(NonCancellable) {
                connection.resume()
                withTimeoutOrNull(60_000) { connection.state.first { it.link == LinkState.READY } }
                connection.submit { it.sendOnService(SVC_ATC, MT_LEAVE_ACCESS_POINT, ByteArray(0)) }
            }
        }
    }

    private suspend fun overSoftAp(bundle: IdentityBundle): Boolean {
        val random = SecureRandom()
        softApSsid = "Visor-" + (1..4).map { "abcdefghjkmnpqrstuvwxyz23456789"[random.nextInt(31)] }.joinToString("")
        softApPassword = (1..16).map { "abcdefghjkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789"[random.nextInt(55)] }.joinToString("")
        val country = Locale.getDefault().country.takeIf { it.length == 2 } ?: "US"
        say("Asking the glasses to start their own network")
        connection.submit { link ->
            queue(link, LINK_WIFI)
            createSoftAp(link, softApSsid, softApPassword, country)
        }
        val info = withTimeoutOrNull(45_000) { softAp.await() } ?: fail("the glasses did not start their network")
        if (!info.ok) fail("the glasses could not start their network (${info.statusName})")
        say("Joining ${info.ssid} (the Mac's own Wi-Fi drops meanwhile)")
        try {
            MacWifi.join(info.ssid, info.password)
            return receive(GlassesTarget(GlassesLink.Wifi(checkNotNull(info.address), info.port), bundle.serial), bundle)
        } finally {
            withContext(NonCancellable) {
                MacWifi.forget(info.ssid)
                connection.resume()
                withTimeoutOrNull(60_000) { connection.state.first { it.link == LinkState.READY } }
                connection.submit { it.sendOnService(SVC_ATC, MT_DESTROY_SOFT_AP, ByteArray(0)) }
            }
        }
    }

    /** One session over Wi-Fi, held until everything asked for is saved or airship goes quiet. */
    private suspend fun receive(target: GlassesTarget, bundle: IdentityBundle): Boolean = coroutineScope {
        val host = stack.hosts.create(target, bundle)
        val ready = CompletableDeferred<Boolean>()
        var lost = false
        // Connect first and let go of Bluetooth after: the window to connect is short.
        host.start(this)
        val watcher = launch {
            host.events.collect { event ->
                when (event) {
                    is LinkStateChanged -> when (event.state) {
                        LinkState.READY -> ready.complete(true)
                        LinkState.LOST, LinkState.DISCONNECTED -> if (ready.isCompleted) lost = true
                        else -> Unit
                    }
                    is ProtocolError -> say("  Wi-Fi: ${event.detail}")
                    else -> Unit
                }
            }
        }
        try {
            connection.pause("paused while media comes over Wi-Fi")
            receiver.abandon()
            if (withTimeoutOrNull(45_000) { ready.await() } != true) {
                say("The glasses did not open a session over Wi-Fi")
                return@coroutineScope false
            }
            say("Connected over Wi-Fi")
            val readyAt = now()
            while (!lost) {
                delay(250)
                progress()
                val idle = receiver.transfers.value.isEmpty()
                if (idle && awaited.isEmpty()) break
                if (now() - maxOf(receiver.lastActivity, readyAt) > 12_000 || now() - readyAt > 30 * 60_000) break
            }
            if (lost) say("The Wi-Fi link dropped")
            awaited.isEmpty()
        } finally {
            host.stop()
            watcher.cancel()
        }
    }

    /** The slow way: stay on Bluetooth until everything is saved, or the glasses are gone for half a minute. */
    private suspend fun overBluetooth(): Boolean {
        say("Over Bluetooth. This is slow; --wifi is much faster.")
        connection.submit { link -> queue(link, LINK_BLUETOOTH) }
        var awaySince = 0L
        val started = now()
        while (awaited.isNotEmpty() && now() - started < 60 * 60_000) {
            delay(500)
            progress()
            if (connection.state.value.link != LinkState.READY) {
                if (awaySince == 0L) awaySince = now()
                if (now() - awaySince > 30_000) {
                    say("The glasses went away")
                    break
                }
            } else {
                awaySince = 0L
            }
        }
        return awaited.isEmpty()
    }

    private var lastProgress = 0L

    private fun progress() {
        if (now() - lastProgress < 2_000) return
        lastProgress = now()
        val moving = receiver.transfers.value
        if (moving.isEmpty()) return
        val rate = moving.sumOf { it.bytesPerSecond }
        say("  ${received.size}/${chosen.size} saved; " + moving.joinToString { "${sizeWords(it.received)} of ${sizeWords(it.size)}" } + " at ${sizeWords(rate)}/s")
    }

    /** Everything a capture sends goes to its raw folder; [develop] makes the files kept from it. */
    private fun keep(file: Received) {
        val id = file.offer.uuid
        try {
            val capture = chosen.firstOrNull { c -> c.assets.any { it.id == id } }
            val asset: Asset? = capture?.assets?.first { it.id == id }
            when {
                capture == null || asset == null || asset !in capture.wanted -> Unit
                !file.verified -> say("  a file arrived damaged and was not saved (${name(capture)}); run again to retry")
                else -> {
                    val dir = rawDir(capture)
                    val target = when (asset) {
                        capture.main -> "main." + (extension(file.file) ?: "bin")
                        capture.motion -> "motion.mp4"
                        capture.imu -> "imu.bin"
                        else -> "frames.bin"
                    }
                    val dest = File(dir, target)
                    if (!file.file.renameTo(dest)) file.file.copyTo(dest, overwrite = true)
                    if (asset == capture.main) {
                        received += capture.handle
                        say("  received ${name(capture)} (${sizeWords(dest.length())})")
                    }
                }
            }
        } catch (error: Exception) {
            say("  could not save a file: ${error.message}")
        } finally {
            file.file.delete()
            awaited -= id
        }
    }

    private fun rawDir(c: Capture): File = File(Paths.raw, c.handle).apply {
        mkdirs()
        val meta = File(this, "meta.json")
        if (!meta.exists()) {
            meta.writeText(
                """{"type":"${c.type.name}","takenAt":${c.takenAtMillis ?: "null"},"landscape":${c.landscape},""" +
                    """"steadiness":${c.steadiness},"name":"${name(c)}"}""",
            )
        }
    }

    /**
     * Each capture that came over, finished by visor-develop: photos upright as JPEGs, live photos as Apple Live Photos,
     * videos steadied and landscape ones cut. Where that fails the glasses' own files are kept instead.
     */
    private fun develop() {
        val tool = System.getenv("VISOR_DEVELOP") ?: (System.getProperty("user.home") + "/custom scripts/projects/Myta/develop/visor-develop")
        for (c in chosen) {
            val dir = File(Paths.raw, c.handle)
            val main = dir.listFiles().orEmpty().firstOrNull { it.nameWithoutExtension == "main" } ?: continue
            val ok = runCatching {
                val process = ProcessBuilder(tool, dir.path, out.path).redirectErrorStream(true).start()
                process.inputStream.bufferedReader().forEachLine { line -> say(if (line.startsWith("  ")) line else "  $line") }
                process.waitFor() == 0
            }.getOrDefault(false)
            if (!ok) {
                say("  could not finish ${name(c)}: keeping it as the glasses sent it")
                val file = unique(name(c), main.extension)
                main.copyTo(file)
                File(dir, "motion.mp4").takeIf { it.exists() }?.copyTo(unique(name(c) + "_motion", "mp4"))
                c.takenAtMillis?.let { file.setLastModified(it) }
                say("  saved ${file.name} (${sizeWords(file.length())})")
            }
            saved += c.handle
            Paths.index.appendText(c.handle + "\n")
            dir.deleteRecursively()
        }
    }

    private fun unique(base: String, ext: String): File {
        var file = File(out, "$base.$ext")
        var n = 2
        while (file.exists()) file = File(out, "${base}_${n++}.$ext")
        return file
    }

    private fun name(c: Capture): String =
        "Myta_" + NAME.format(Instant.ofEpochMilli(c.takenAtMillis ?: System.currentTimeMillis()))

    private fun index(): Set<String> = if (Paths.index.exists()) Paths.index.readLines().filter { it.isNotBlank() }.toSet() else emptySet()

    private companion object {
        val NAME: DateTimeFormatter = DateTimeFormatter.ofPattern("yyyyMMdd_HHmmss").withZone(ZoneId.systemDefault())
        val HEIF_BRANDS = setOf("heic", "heix", "hevc", "mif1", "msf1", "heim", "heis")

        fun now() = System.nanoTime() / 1_000_000

        /** jpg, heic or mp4 from the first bytes, or null for anything else (the sensor logs). */
        fun extension(file: File): String? {
            val head = ByteArray(12)
            val n = file.inputStream().use { it.read(head) }
            if (n >= 3 && head[0] == 0xFF.toByte() && head[1] == 0xD8.toByte() && head[2] == 0xFF.toByte()) return "jpg"
            if (n >= 12 && String(head, 4, 4, Charsets.US_ASCII) == "ftyp") {
                return if (String(head, 8, 4, Charsets.US_ASCII) in HEIF_BRANDS) "heic" else "mp4"
            }
            return null
        }
    }
}
