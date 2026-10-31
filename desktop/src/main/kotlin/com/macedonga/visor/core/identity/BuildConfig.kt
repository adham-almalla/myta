package com.macedonga.visor.core.identity

import java.io.File
import java.util.Properties

/**
 * Stands in for the Android build's generated BuildConfig. Meta's app tokens are read at run time from the
 * environment, else from ~/Library/Application Support/VisorMac/tokens.properties, with the same names as upstream's
 * local.properties.
 */
object BuildConfig {
    val META_HW_TOKEN: String get() = token("VISOR_META_HW_TOKEN")
    val META_AR_TOKEN: String get() = token("VISOR_META_AR_TOKEN")
    val META_FRL_TOKEN: String get() = token("VISOR_META_FRL_TOKEN")

    val tokensFile: File = File(System.getProperty("user.home"), "Library/Application Support/VisorMac/tokens.properties")

    private val file: Properties by lazy {
        Properties().apply { if (tokensFile.exists()) tokensFile.reader().use(::load) }
    }

    private fun token(name: String): String = System.getenv(name) ?: file.getProperty(name).orEmpty()
}
