package visor.mac

import com.macedonga.visor.core.settings.Control
import com.macedonga.visor.core.settings.GlassesSettings
import com.macedonga.visor.core.settings.GROUPS
import com.macedonga.visor.core.settings.Kind
import com.macedonga.visor.core.settings.SettingsState
import com.macedonga.visor.core.settings.asBool
import com.macedonga.visor.core.settings.offeredOn
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.FlowPreview
import kotlinx.coroutines.flow.debounce
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

/**
 * The glasses' settings for the Mac app, as upstream's Settings screen shows them: every user-facing setting these
 * glasses offer that can be written, read over RLDrive. Prints `@settings {json}` each time they change, and takes
 * `toggle <key> on|off` and `set <key> <value>` lines on stdin until stdin closes.
 */
@OptIn(FlowPreview::class)
suspend fun settings(port: Int) {
    store.load() ?: fail("no glasses set up yet: visor setup <uuid>")
    val stack = Stack(port)
    val settings = GlassesSettings(stack.connection, stack.drive)
    stack.scope.launch { settings.notes.collect { say("@note $it") } }
    stack.connect()
    withTimeoutOrNull(30_000) { settings.state.first { it.readAt != null } } ?: fail("the glasses did not send their settings")
    stack.scope.launch { settings.state.debounce(300).collect { say("@settings " + describe(settings, it)) } }

    withContext(Dispatchers.IO) {
        while (true) {
            val line = readlnOrNull()?.trim() ?: break
            val parts = line.split(' ', limit = 3)
            val key = parts.getOrNull(1) ?: continue
            val spec = settings.specs[key]
            val info = settings.catalogue[key]
            when (parts[0]) {
                "toggle" -> {
                    val bit = (parts.getOrNull(2) == "on") != (spec?.invert == true)
                    settings.write(key, if (info?.kind == Kind.INT) (if (bit) "1" else "0") else bit.toString())
                }
                "set" -> settings.write(key, parts.getOrNull(2).orEmpty())
                "read" -> settings.read(full = true)
            }
        }
    }
    stack.close()
}

private fun describe(settings: GlassesSettings, state: SettingsState): JsonObject {
    val product = state.product
    val shown = settings.specs.values
        .filter { it.userFacing && it.offeredOn(product) && settings.catalogue[it.key]?.writable == true }
        .sortedWith(compareBy({ GROUPS.indexOf(it.group).let { i -> if (i < 0) GROUPS.size else i } }, { it.label }))
    val all = mutableListOf<JsonObject>()
    run {
        for (spec in shown) {
            val info = settings.catalogue[spec.key]
            val value = state.pending[spec.key] ?: state.stored[spec.key] ?: info?.default ?: continue
            val item = buildJsonObject {
                put("key", spec.key)
                put("label", spec.label)
                spec.note?.let { put("note", it) }
                put("group", spec.group)
                put("pending", spec.key in state.pending)
                put("kept", spec.key in state.kept)
                when (val c = spec.control) {
                    Control.Toggle -> {
                        put("type", "toggle")
                        put("on", asBool(value) != spec.invert)
                    }
                    is Control.Choice -> {
                        put("type", "choice")
                        put("value", value.trim())
                        put("options", options(c.options.filter { !it.hidden && (it.offeredOn(product) || it.value == value.trim()) }.map { it.value to listOfNotNull(it.label, it.detail).joinToString(" · ") }))
                    }
                    is Control.Range -> {
                        put("type", "range")
                        put("value", value.trim().toDoubleOrNull() ?: c.min)
                        put("min", c.min)
                        put("max", c.max)
                        put("step", c.step)
                        put("unit", c.unit)
                    }
                    is Control.Duration -> {
                        if (c.options.isEmpty()) return@buildJsonObject
                        put("type", "choice")
                        put("value", value.trim())
                        val list = (c.options.map { it.toString() } + value.trim()).distinct()
                        put("options", options(list.map { it to "$it ${c.unit}" }))
                    }
                    else -> Unit
                }
            }
            if (item.containsKey("type")) all.add(item)
        }
    }
    return buildJsonObject {
        put("reading", state.reading)
        put("problem", state.problem)
        put("items", picked(all))
    }
}

private fun options(list: List<Pair<String, String>>): JsonArray = buildJsonArray {
    for ((value, label) in list) add(JsonObject(mapOf("value" to JsonPrimitive(value), "label" to JsonPrimitive(label))))
}

/** Only what matters on camera glasses without a display, in a sensible order, with short names (as on the iPhone). */
private data class Pick(val key: String, val group: String, val label: String, val note: String)

private val PICKED = listOf(
    Pick("assignable_action_button_short_press_mapping", "Buttons", "Action button press", "What one press of the action button does."),
    Pick("assignable_action_button_long_press_mapping", "Buttons", "Action button hold", "What holding the action button does."),
    Pick("capture_button_short_long_press", "Buttons", "Capture button", "Which takes a photo and which records video: a press or a hold."),
    Pick("tap_and_hold_mapping", "Buttons", "Touchpad hold", "What touching and holding the side of the glasses does."),
    Pick("wakeword_enabled", "Buttons", "Hey Meta", "The glasses' own voice commands, like “take a photo”. Questions go to your bot."),
    Pick("captouch_enabled", "Buttons", "Touchpad", "Turn off to stop accidental touches. Comes back when you fold the glasses."),
    Pick("sg_captouch_invert_swipe_direction_horizontal", "Buttons", "Reverse side swipes", "Flips forward and back swipes, like volume."),
    Pick("sg_captouch_invert_swipe_direction_vertical", "Buttons", "Reverse up/down swipes", "Flips up and down swipes."),
    Pick("resolution_and_framerate", "Camera", "Video quality", "Higher uses more battery and storage."),
    Pick("video_duration_ms", "Camera", "Video length", "Longest a video records before it stops."),
    Pick("eis_mode", "Camera", "Stabilization", "Smooths out shaky video."),
    Pick("capture_aspect_ratio", "Camera", "Orientation", "Portrait or landscape photos and videos."),
    Pick("media_auto_leveling_enabled", "Camera", "Auto level", "Straightens tilted photos and videos."),
    Pick("quick_clips_photo_capture_enabled", "Camera", "Dynamic photo", "Takes a few frames per photo so you can pick the best."),
    Pick("media_occlusion_removal_enabled", "Camera", "Crop blocked shots", "Crops out hair or a hat when it blocks the camera."),
    Pick("audio_playback_during_capture_enabled", "Camera", "Music while recording", "Keep your music playing while recording. It may end up in the video."),
    Pick("music_concurrency_enabled", "Camera", "Music while recording", "Keep your music playing while recording. It may end up in the video."),
    Pick("avc_enabled", "Sound", "Adaptive volume", "Turns volume up in loud places and down in quiet ones."),
    Pick("leak_crusher_enabled", "Sound", "Discreet audio", "Makes sound harder for people nearby to hear."),
    Pick("leak_crusher_intensity", "Sound", "Discreet audio", "Makes sound harder for people nearby to hear."),
    Pick("audio_balance", "Sound", "Balance", "Left and right speaker balance."),
    Pick("mono_audio_enabled", "Sound", "Mono", "Same sound from both speakers."),
    Pick("spatial_media_enabled", "Sound", "Spatial audio", "Music and videos sound like they come from around you."),
    Pick("tts_speak_speed", "Sound", "Speech speed", "How fast the glasses talk."),
    Pick("auto_play_pause_on_don_doff", "Sound", "Pause music when taken off", "Pauses when you take the glasses off, resumes when you put them on."),
    Pick("user_setup_ica_toggle_enabled", "Sound", "Announce calls", "Say who's calling."),
    Pick("voice_notification_enabled", "Sound", "Status announcements", "Spoken alerts like low battery."),
    Pick("device_custom_name", "Glasses", "Name", "Shown when your phone connects."),
    Pick("wear_detection_enabled", "Glasses", "Wear detection", "Pauses things when the glasses come off."),
    Pick("notification_led_brightness", "Glasses", "Light brightness", "How bright the light on the frame is."),
)

private fun picked(all: List<JsonObject>): JsonArray {
    val byKey = all.associateBy { (it["key"] as JsonPrimitive).content }
    val labels = mutableSetOf<String>()
    return buildJsonArray {
        for (pick in PICKED) {
            val item = byKey[pick.key] ?: continue
            if (!labels.add(pick.label)) continue
            add(JsonObject(item + mapOf(
                "group" to JsonPrimitive(pick.group),
                "label" to JsonPrimitive(pick.label),
                "note" to JsonPrimitive(pick.note),
            )))
        }
    }
}
