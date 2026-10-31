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
    val items = buildJsonArray {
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
            if (item.containsKey("type")) add(item)
        }
    }
    return buildJsonObject {
        put("reading", state.reading)
        put("problem", state.problem)
        put("items", items)
    }
}

private fun options(list: List<Pair<String, String>>): JsonArray = buildJsonArray {
    for ((value, label) in list) add(JsonObject(mapOf("value" to JsonPrimitive(value), "label" to JsonPrimitive(label))))
}
