package com.macedonga.visor.core.media

import com.macedonga.visor.core.session.DataXConnection
import java.nio.ByteBuffer
import java.util.UUID

// The svc10 (ATC) half of upstream's Wifi.kt, without its Android Wi-Fi Direct group: on a Mac the glasses join an
// ordinary network, or host one of their own.

const val SVC_ATC = 10
private const val MT_JOIN_ACCESS_POINT = 0x1010
const val MT_JOIN_ACCESS_POINT_RESULT = 0x1011

/** LeaveAccessPoint, empty: the glasses drop off the network they joined. */
const val MT_LEAVE_ACCESS_POINT = 0x1012

/** Link type 7, HIGH: what media is registered as, and what gets 4096-byte chunks on Wi-Fi. */
const val LINK_WIFI = 7

const val BW_UNSPECIFIED = 0
const val BW_20MHZ = 1

class JoinResult(val status: Int, val address: String?, val port: Int) {
    val ok: Boolean get() = status == 1 && !address.isNullOrEmpty() && port > 0
    val statusName: String get() = JOIN_STATUS.getOrElse(status) { "status $status" }
}

private val JOIN_STATUS = listOf(
    "UNKNOWN", "SUCCESS", "INTERNAL_ERROR", "JOIN_FAILED", "UNAVAILABLE", "BAD_INPUT", "TIMED_OUT",
    "CANCELLED", "BUSY", "WIFI_NOT_ENABLED", "THROTTLED_THERMAL", "THROTTLED_LOW_BATTERY",
)

/** JoinAccessPoint: put the glasses on a WPA2 network. The uuid must be v4 or they answer status 2. */
suspend fun joinAccessPoint(connection: DataXConnection, ssid: String, passphrase: String, bandwidth: Int = BW_UNSPECIFIED) {
    val payload = ProtoWriter().string(1, ssid).string(2, passphrase).bytes(3, uuidBytes()).varint(4, bandwidth.toLong()).build()
    connection.sendOnService(SVC_ATC, MT_JOIN_ACCESS_POINT, payload)
}

/** JoinAccessPointResult: 1 status, 2 addresses (NetworkAddress, the address as text in 3), 3 port. */
fun parseJoinResult(payload: ByteArray): JoinResult {
    val f = fields(payload)
    val address = f[2].orEmpty().filterIsInstance<ByteArray>()
        .map { fields(it).bytes(3).decodeToString() }
        .firstOrNull { it.isNotEmpty() }
    return JoinResult(f.long(1).toInt(), address, f.long(3).toInt())
}

private const val MT_CREATE_SOFT_AP = 0x1000
const val MT_SOFT_AP_INFO = 0x1001
const val MT_DESTROY_SOFT_AP = 0x1002
private const val BAND_SOFT_AP_2GHZ = 1L
private const val SOFT_AP_CHANNEL = 6L
private const val GLASSES_PORT = 20203

class SoftApInfo(val status: Int, val address: String?, val port: Int, val ssid: String, val password: String) {
    val ok: Boolean get() = status == 1 && !address.isNullOrEmpty() && ssid.isNotEmpty()
    val statusName: String get() = SOFT_AP_STATUS.getOrElse(status) { "status $status" }
}

private val SOFT_AP_STATUS = listOf("UNKNOWN", "SUCCESS", "INTERNAL_ERROR", "START_AP_FAILED", "GET_IP_FAILED")

/** CreateSoftApNetwork: the glasses host a network of their own, 2.4 GHz on channel 6 at 20 MHz. */
suspend fun createSoftAp(connection: DataXConnection, ssid: String, password: String, country: String) {
    val payload = ProtoWriter().varint(3, BAND_SOFT_AP_2GHZ).varint(4, SOFT_AP_CHANNEL).string(6, country).bytes(7, uuidBytes())
        .bytes(8, ProtoWriter().string(1, ssid).string(2, password).build()).varint(9, BW_20MHZ.toLong()).build()
    connection.sendOnService(SVC_ATC, MT_CREATE_SOFT_AP, payload)
}

/** Their reply; the credentials they used, else [ssid] and [password], and port 20203 when they leave it out. */
fun parseSoftApInfo(payload: ByteArray, ssid: String, password: String): SoftApInfo {
    val f = fields(payload)
    val address = f[2].orEmpty().filterIsInstance<ByteArray>()
        .map { fields(it).bytes(3).decodeToString() }
        .firstOrNull { it.isNotEmpty() }
        ?.substringBefore('/')
    val credentials = f[3].orEmpty().filterIsInstance<ByteArray>().firstOrNull()?.let(::fields)
    val theirSsid = credentials?.bytes(1)?.decodeToString().orEmpty()
    val theirPassword = credentials?.bytes(2)?.decodeToString().orEmpty()
    return SoftApInfo(
        f.long(1).toInt(), address, f.long(4).toInt().takeIf { it > 0 } ?: GLASSES_PORT,
        theirSsid.ifEmpty { ssid }, theirPassword.ifEmpty { password },
    )
}

private fun uuidBytes(): ByteArray {
    val uuid = UUID.randomUUID()
    return ByteBuffer.allocate(16).putLong(uuid.mostSignificantBits).putLong(uuid.leastSignificantBits).array()
}
