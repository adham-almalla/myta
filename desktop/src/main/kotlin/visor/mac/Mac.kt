package visor.mac

import com.macedonga.visor.core.identity.Sealer
import com.macedonga.visor.core.identity.SealingException
import java.io.File
import java.security.GeneralSecurityException
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

object Paths {
    val home = File(System.getProperty("user.home"), "Library/Application Support/VisorMac")
    val login = File(home, "meta_login.sealed")
    val spool = File(home, "spool")
    val index = File(home, "imported.txt")
    /** Each capture's files as they came, until visor-develop has made what is kept. */
    val raw = File(home, "raw")
}

/** Runs a command and returns its exit code and output. */
fun run(vararg command: String): Pair<Int, String> {
    val process = ProcessBuilder(*command).redirectErrorStream(true).start()
    val out = process.inputStream.bufferedReader().readText()
    return process.waitFor() to out.trim()
}

/** The Mac counterpart of upstream's KeystoreSealer: AES-256-GCM, its key in the login keychain. */
class MacSealer(private val service: String = "visor-mac", private val account: String = "store") : Sealer {
    private val key by lazy { SecretKeySpec(loadKey(), "AES") }

    override fun seal(data: ByteArray): ByteArray {
        val iv = ByteArray(IV_BYTES).also(SecureRandom()::nextBytes)
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, key, GCMParameterSpec(TAG_BITS, iv))
        cipher.updateAAD(MAGIC)
        return MAGIC + iv + cipher.doFinal(data)
    }

    override fun unseal(blob: ByteArray): ByteArray {
        if (blob.size < MAGIC.size + IV_BYTES || !MAGIC.indices.all { blob[it] == MAGIC[it] }) throw SealingException("not a sealed bundle")
        return try {
            val cipher = Cipher.getInstance(TRANSFORMATION)
            cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(TAG_BITS, blob, MAGIC.size, IV_BYTES))
            cipher.updateAAD(MAGIC)
            cipher.doFinal(blob, MAGIC.size + IV_BYTES, blob.size - MAGIC.size - IV_BYTES)
        } catch (error: GeneralSecurityException) {
            throw SealingException("the store will not open: damaged, or its keychain item is gone", error)
        }
    }

    private fun loadKey(): ByteArray {
        val (found, hex) = run("security", "find-generic-password", "-s", service, "-a", account, "-w")
        if (found == 0 && hex.length == 64) return hex.chunked(2).map { it.toInt(16).toByte() }.toByteArray()
        val fresh = ByteArray(32).also(SecureRandom()::nextBytes)
        val (added, why) = run("security", "add-generic-password", "-U", "-s", service, "-a", account, "-w", fresh.joinToString("") { "%02x".format(it) })
        check(added == 0) { "could not store the key in the keychain: $why" }
        return fresh
    }

    private companion object {
        val MAGIC = "VMS1".toByteArray(Charsets.US_ASCII)
        const val TRANSFORMATION = "AES/GCM/NoPadding"
        const val IV_BYTES = 12
        const val TAG_BITS = 128
    }
}

/** The Mac's own Wi-Fi, for the glasses' hotspot mode. */
object MacWifi {
    val device: String by lazy {
        val (_, ports) = run("networksetup", "-listallhardwareports")
        Regex("Hardware Port: Wi-Fi\\s*\\nDevice: (\\S+)").find(ports)?.groupValues?.get(1) ?: "en0"
    }

    fun join(ssid: String, password: String) {
        val (code, out) = run("networksetup", "-setairportnetwork", device, ssid, password)
        if (code != 0 || out.contains("Could not", ignoreCase = true) || out.contains("Error", ignoreCase = true)) {
            error("the Mac could not join $ssid: ${out.ifEmpty { "exit $code" }}")
        }
    }

    /** Leave the glasses' network; macOS goes back to its preferred one. */
    fun forget(ssid: String) {
        run("networksetup", "-removepreferredwirelessnetwork", device, ssid)
        run("networksetup", "-setairportpower", device, "off")
        run("networksetup", "-setairportpower", device, "on")
    }
}
