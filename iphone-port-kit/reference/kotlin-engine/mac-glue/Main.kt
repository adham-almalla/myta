package visor.mac

import com.macedonga.visor.core.connection.GlassesConnection
import com.macedonga.visor.core.connection.GlassesLink
import com.macedonga.visor.core.connection.GlassesTarget
import com.macedonga.visor.core.connection.RealSessionHostFactory
import com.macedonga.visor.core.connection.TransportFactory
import com.macedonga.visor.core.identity.BuildConfig
import com.macedonga.visor.core.identity.BundleState
import com.macedonga.visor.core.identity.IdentityBundle
import com.macedonga.visor.core.identity.IdentityStore
import com.macedonga.visor.core.identity.bundlesFromJson
import com.macedonga.visor.core.identity.bundlesToJson
import com.macedonga.visor.core.identity.nowIso
import com.macedonga.visor.core.identity.provision.WrongOwnerError
import com.macedonga.visor.core.identity.readPrivateKeyPem
import com.macedonga.visor.core.identity.provision.provision
import com.macedonga.visor.core.identity.token.WebLoginSource
import com.macedonga.visor.core.media.AirshipReceiver
import com.macedonga.visor.core.media.SVC_AIRSHIP
import com.macedonga.visor.core.session.LinkState
import com.macedonga.visor.core.settings.RlDriveResponder
import com.macedonga.visor.core.settings.SVC_RLDRIVE
import com.macedonga.visor.core.transport.TcpTransport
import java.io.File
import kotlin.system.exitProcess
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeoutOrNull

private const val USAGE = """visor-jvm: Visor for Mac (run through the `visor` script, which starts the Bluetooth bridge)

  login [--gui]                 log in to Meta in your browser (once); --gui: print `@url <url>`, open nothing, and
                                read the redirect URL from stdin (the Mac app shows the login itself)
  setup --glasses <uuid>        make this Mac the glasses' owner (once; the Meta app is cut off)
      --forget-login              erase the Meta login once the glasses are set up
  status                        connect and show battery and firmware
  import [options]              bring new photos and videos to the Mac
      --wifi <ssid> --pass <pw>   the glasses join this network, which the Mac must be on too (fast)
      --softap                    the glasses host a network and the Mac joins it (fast, drops the Mac's Wi-Fi meanwhile)
      (neither)                   over Bluetooth (slow: about 1 MB a minute or less)
      --out <dir>                 where files go (default ~/Pictures/Myta)
      --all                       everything on the glasses, not just what no phone has had
      --delete                    delete each capture from the glasses once it is saved here
  settings                      read the glasses' settings; change them with lines on stdin (for the Mac app)
  backup --to <file>            save this Mac's ownership of the glasses (the owner key) to a file
  restore --from <file>         take ownership from a backup, on this or another Mac (no Meta login)
  common: --port <n>            the bridge's port (default 47720)"""

class Args(raw: Array<String>) {
    val command = raw.firstOrNull().orEmpty()
    private val options = HashMap<String, String>()
    private val flags = HashSet<String>()

    init {
        var i = 1
        while (i < raw.size) {
            val key = raw[i].removePrefix("--")
            if (i + 1 < raw.size && !raw[i + 1].startsWith("--")) {
                options[key] = raw[i + 1]
                i += 2
            } else {
                flags += key
                i++
            }
        }
    }

    operator fun get(key: String): String? = options[key]
    fun has(key: String) = key in flags
}

fun say(text: String) = println(text)

fun fail(text: String): Nothing {
    System.err.println("error: $text")
    exitProcess(1)
}

val sealer by lazy { MacSealer() }
val store by lazy { IdentityStore(Paths.home, sealer) }
val login by lazy { WebLoginSource(Paths.login, sealer) }

/** The session stack upstream's app builds with Hilt: Bluetooth goes to the bridge, Wi-Fi straight to the glasses. */
class Stack(port: Int) {
    val receiver = AirshipReceiver(Paths.spool)
    val drive = RlDriveResponder()
    val hosts = RealSessionHostFactory(
        TransportFactory { link ->
            when (link) {
                is GlassesLink.Bluetooth -> TcpTransport("127.0.0.1", port)
                is GlassesLink.Wifi -> TcpTransport(link.host, link.port)
            }
        },
        responders = mapOf(SVC_AIRSHIP to receiver, SVC_RLDRIVE to drive),
    )
    val connection = GlassesConnection(store, hosts)
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    /** Connect, saying each step, and return once the session is up and trusted. */
    suspend fun connect(timeoutMs: Long = 90_000) {
        scope.launch {
            connection.state.map { it.link to it.reason }.distinctUntilChanged().collect { (link, reason) ->
                say("  link: ${link.name.lowercase()}" + if (reason.isNotEmpty()) " ($reason)" else "")
            }
        }
        scope.launch { connection.warnings.collect { say("  warning: $it") } }
        connection.start(scope)
        withTimeoutOrNull(timeoutMs) { connection.state.first { it.link == LinkState.READY } }
            ?: fail("the glasses did not connect. Are they out of the case, near the Mac, and is the bridge up? See bridge.log")
        // The trust verdict follows READY by a moment.
        delay(1_500)
        connection.state.value.diagnosis?.let { say("  trust: ${it.name.lowercase()}") }
    }

    suspend fun close() {
        connection.stop()
    }
}

fun main(raw: Array<String>) {
    val args = Args(raw)
    val port = args["port"]?.toIntOrNull() ?: 47720
    Paths.home.mkdirs()
    when (args.command) {
        "login" -> login(gui = args.has("gui"))
        "setup" -> setup(args["glasses"] ?: fail("setup needs --glasses <uuid> (from `visor scan`)"), port, args.has("forget-login"))
        "status" -> runBlocking { status(port) }
        "import" -> runBlocking { Importer(Stack(port), args).run() }
        "settings" -> runBlocking { settings(port) }
        "backup" -> backup(File(args["to"] ?: fail("backup needs --to <file>")))
        "restore" -> restore(File(args["from"] ?: fail("restore needs --from <file>")))
        "selftest" -> selftest()
        else -> {
            println(USAGE)
            exitProcess(if (args.command.isEmpty() || args.command == "help") 0 else 2)
        }
    }
    exitProcess(0)
}

fun requireTokens(vararg names: String) {
    val missing = names.filter { name ->
        when (name) {
            "HW" -> BuildConfig.META_HW_TOKEN.isEmpty()
            "AR" -> BuildConfig.META_AR_TOKEN.isEmpty()
            else -> false
        }
    }
    if (missing.isNotEmpty()) {
        fail(
            "Meta's app tokens are missing (${missing.joinToString { "VISOR_META_${it}_TOKEN" }}). Put them in\n  " +
                BuildConfig.tokensFile + "\nas NAME=value lines, the same as upstream's local.properties.",
        )
    }
}

fun login(gui: Boolean = false) {
    requireTokens("AR")
    val request = login.begin()
    if (gui) {
        say("@url ${request.url}")
        val line = readlnOrNull()?.trim().orEmpty()
        try {
            when {
                line.startsWith("http") -> login.finish(line, request)
                line.isNotEmpty() -> login.finishCode(line)
                else -> fail("the login was closed before it finished")
            }
            login.get()
            say("Logged in to Meta")
        } catch (error: Exception) {
            fail(error.message ?: error.javaClass.simpleName)
        }
        return
    }
    say("Opening Meta's login in your browser. Log in with a password or an email code (passkeys do not work).")
    say("Afterwards Meta redirects to a URL starting with")
    say("  https://accounts.meta.com/native/oidc/redirect/metaai?code=...")
    say("Copy that whole URL from the address bar and paste it here. If the page moves on before you can, open the")
    say("browser's developer tools first (Network tab, Preserve log) and copy the request URL from there.")
    say("You can also paste just the code, or `token:<frla>` if you already have one.")
    say("")
    say(request.url)
    run("open", request.url)
    print("\nredirect URL> ")
    val line = readlnOrNull()?.trim().orEmpty()
    try {
        when {
            line.startsWith("http") -> login.finish(line, request)
            line.startsWith("token:") -> login.finishToken(line.removePrefix("token:"))
            line.isNotEmpty() -> login.finishCode(line)
            else -> fail("nothing pasted")
        }
        val token = login.get()
        say("Logged in to Meta (${token.universe}). The login is kept, sealed, in ${Paths.login}")
    } catch (error: Exception) {
        fail(error.message ?: error.javaClass.simpleName)
    }
}

fun setup(glasses: String, port: Int, forgetLogin: Boolean = false) = runBlocking {
    requireTokens("AR", "HW")
    if (!login.hasCachedLogin) fail("log in first: visor login")
    val existing = store.ownerKeyPem()
    say(if (existing != null) "Reusing this Mac's owner key" else "Making a new owner key")
    say("Changing the glasses' owner to this Mac. The Meta AI app will lose them until it sets them up again.")
    val result = try {
        provision(TcpTransport("127.0.0.1", port), login, existing) { step -> say("  ${step.name.lowercase().replace('_', ' ')}") }
    } catch (wrong: WrongOwnerError) {
        fail("${wrong.message}. Log in with the account the glasses are set up with.")
    } catch (error: Exception) {
        fail("setup stopped: ${error.message ?: error.javaClass.simpleName}")
    }
    store.save(IdentityBundle(result.keyPem, glasses, result.serial, nowIso(), "change-owner", BundleState.UNVERIFIED))
    if (forgetLogin && Paths.login.delete()) say("Forgot the Meta login; the glasses only need this Mac's owner key now")
    say("Done: serial ${result.serial}. Try `visor status`, then `visor import`.")
}

/**
 * The owner key and serial of every glasses this Mac owns, as upstream's transfer payload (a JSON array of bundles).
 * Whoever has the file can control the glasses, so it is readable by this user only.
 */
fun backup(file: File) {
    val bundles = store.all()
    if (bundles.isEmpty()) fail("this Mac does not own any glasses yet")
    file.absoluteFile.parentFile?.mkdirs()
    file.writeText(bundlesToJson(bundles))
    file.setReadable(false, false)
    file.setReadable(true, true)
    file.setWritable(false, false)
    file.setWritable(true, true)
    say("Saved ownership of ${bundles.joinToString { it.serial }} to $file")
}

/** The other half of [backup]. The glasses' Bluetooth id differs per Mac, so the `visor` script scans for it next. */
fun restore(file: File) {
    if (!file.isFile) fail("no file at $file")
    val bundles = try {
        bundlesFromJson(file.readText())
    } catch (error: Exception) {
        fail("this is not a Myta ownership backup")
    }
    if (bundles.isEmpty()) fail("the backup is empty")
    for (bundle in bundles) {
        try {
            readPrivateKeyPem(bundle.privateKeyPem)
        } catch (error: Exception) {
            fail("the owner key for ${bundle.serial} in the backup is damaged: ${error.message}")
        }
    }
    for (bundle in bundles) {
        store.save(IdentityBundle(bundle.privateKeyPem, bundle.glassesAddress, bundle.serial, bundle.createdAt, bundle.provenance, BundleState.UNVERIFIED))
    }
    say("Restored ownership of ${bundles.joinToString { it.serial }}")
}

/** What can be checked without glasses: the keychain sealer, the store, and Meta's tokens. */
fun selftest() {
    val testSealer = MacSealer(service = "visor-mac-selftest")
    val dir = kotlin.io.path.createTempDirectory("visor-selftest").toFile()
    try {
        val testStore = IdentityStore(dir, testSealer)
        val pem = com.macedonga.visor.core.identity.provision.generateOwnerKey().pem
        testStore.save(IdentityBundle(pem, "00000000-0000-0000-0000-000000000000", "SELFTEST", nowIso(), "change-owner", BundleState.UNVERIFIED))
        val back = IdentityStore(dir, MacSealer(service = "visor-mac-selftest")).load("SELFTEST")
        check(back != null && back.privateKeyPem.contentEquals(pem)) { "store round trip failed" }
        say("ok   keychain sealer and identity store round trip")
    } finally {
        dir.deleteRecursively()
        run("security", "delete-generic-password", "-s", "visor-mac-selftest", "-a", "store")
    }
    say((if (BuildConfig.META_AR_TOKEN.isNotEmpty()) "ok  " else "MISSING") + " VISOR_META_AR_TOKEN (login)")
    say((if (BuildConfig.META_HW_TOKEN.isNotEmpty()) "ok  " else "MISSING") + " VISOR_META_HW_TOKEN (setup)")
    say((if (login.hasCachedLogin) "ok  " else "no  ") + " Meta login cached")
    say((if (store.all().isNotEmpty()) "ok  " else "no  ") + " glasses set up")
}

suspend fun status(port: Int) {
    val bundle = store.load() ?: fail("no glasses set up yet: visor setup <uuid>")
    say("Glasses ${bundle.serial}")
    val stack = Stack(port)
    stack.connect()
    stack.connection.refreshDeviceState()
    delay(4_000)
    val state = stack.connection.state.value
    state.info?.let { say("  firmware ${it.build}" + if (it.model.isNotEmpty()) ", ${it.model}" else "") }
    state.device?.battery?.let { say("  battery ${it.percent}%" + if (it.charging) ", charging" else "") }
    state.device?.case?.takeIf { it.present }?.let { say("  case " + (it.percent?.let { p -> "$p%" } ?: "present")) }
    state.device?.storageLevel?.let { say("  storage $it") }
    stack.close()
}
