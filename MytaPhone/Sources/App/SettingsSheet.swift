import Engine
import SwiftUI

struct SettingOptionItem: Hashable {
    let value: String
    var label: String
}

struct SettingRowItem: Identifiable {
    let key: String
    var label: String
    var note: String?
    var group: String
    let pending: Bool
    let kept: Bool
    let type: String
    let on: Bool?
    let textValue: String?
    let numberValue: Double?
    let options: [SettingOptionItem]
    let min: Double
    let max: Double
    let step: Double
    let unit: String
    var id: String { key }
}

@MainActor
final class GlassesSettingsModel: ObservableObject {
    @Published var items: [SettingRowItem] = []
    @Published var status = "Connecting to your glasses\u{2026}"
    @Published var loaded = false
    @Published var failed = false

    private var connection: GlassesConnection?
    private var settings: GlassesSettings?
    private var watchTask: Task<Void, Never>?
    /// Try without glasses: the glasses' defaults, changed here only.
    private var demoState: (catalogue: [String: SettingInfo], specs: [String: SettingSpec], stored: [String: String])?

    func start() {
        if MytaModel.shared.demo {
            if demoState == nil { demoState = (loadCatalogue(), loadSpecs(), [:]) }
            showDemo()
            return
        }
        guard connection == nil else { return }
        let (conn, drive) = MytaModel.shared.settingsLink()
        let gs = GlassesSettings(connection: conn, drive: drive)
        self.connection = conn
        self.settings = gs

        watchTask = Task { [weak self] in
            guard let self else { return }
            let stream = gs.stateStream()
            for await st in stream {
                if Task.isCancelled { break }
                if st.readAt != nil {
                    // With your own wake phrase on the glasses, newer firmware wakes on it only with Muse switched on.
                    let phrase = !(UserDefaults.standard.string(forKey: WakePhraseView.key) ?? "").isEmpty
                    if phrase, st.stored["hatch_enabled"].map(asBool) != true, st.pending["hatch_enabled"] == nil, !st.kept.contains("hatch_enabled") {
                        _ = gs.writeQuietly("hatch_enabled", "true")
                    }
                    self.items = Self.describe(catalogue: gs.catalogue, specs: gs.specs, state: st)
                    self.loaded = true
                    self.status = st.problem
                } else if st.reading {
                    self.status = "Reading settings\u{2026}"
                }
            }
        }
    }

    func stop() {
        watchTask?.cancel()
        watchTask = nil
        // The link is the button's: leave it up.
        settings?.close()
        connection = nil
        settings = nil
    }

    func toggle(_ key: String, on: Bool) {
        let specs = settings?.specs ?? demoState?.specs
        let catalogue = settings?.catalogue ?? demoState?.catalogue
        let bit = on != (specs?[key]?.invert == true)
        set(key, value: catalogue?[key]?.kind == .int ? (bit ? "1" : "0") : (bit ? "true" : "false"))
    }

    func set(_ key: String, value: String) {
        if demoState != nil {
            demoState?.stored[key] = value
            showDemo()
            return
        }
        settings?.write(key, value)
    }

    private func showDemo() {
        guard let d = demoState else { return }
        items = Self.describe(catalogue: d.catalogue, specs: d.specs, state: SettingsState(stored: d.stored, readAt: 1))
        loaded = true
        status = ""
    }

    static func doesNothing(_ note: String?) -> Bool {
        guard let n = note?.lowercased() else { return false }
        return n.contains("nothing on the glasses") || n.contains("stored and synced only")
            || n.contains("stored on the glasses only") || n.contains("has no effect")
    }

    private static func describe(catalogue: [String: SettingInfo], specs: [String: SettingSpec], state: SettingsState) -> [SettingRowItem] {
        let product = state.product
        let shown = specs.values
            .filter { $0.userFacing && $0.offeredOn(product) && catalogue[itKey($0)]?.writable == true }
            .sorted {
                let g0 = GROUPS.firstIndex(of: $0.group) ?? GROUPS.count
                let g1 = GROUPS.firstIndex(of: $1.group) ?? GROUPS.count
                if g0 != g1 { return g0 < g1 }
                return $0.label < $1.label
            }

        var result: [SettingRowItem] = []
        for spec in shown {
            // A switch the glasses never read is noise; so is a second row with the same name.
            if Self.doesNothing(spec.note) { continue }
            let info = catalogue[spec.key]
            guard let value = state.pending[spec.key] ?? state.stored[spec.key] ?? info?.default else { continue }
            let pending = state.pending[spec.key] != nil
            let kept = state.kept.contains(spec.key)
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)

            switch spec.control {
            case .toggle:
                result.append(SettingRowItem(
                    key: spec.key, label: spec.label, note: spec.note, group: spec.group,
                    pending: pending, kept: kept, type: "toggle",
                    on: asBool(value) != spec.invert, textValue: nil, numberValue: nil,
                    options: [], min: 0, max: 1, step: 1, unit: ""
                ))
            case .choice(let opts):
                let visible = opts
                    .filter { !$0.hidden && ($0.offeredOn(product) || $0.value == trimmed) }
                    .map { o in
                        let title = [o.label, o.detail].compactMap { $0 }.joined(separator: " \u{00B7} ")
                        return SettingOptionItem(value: o.value, label: title)
                    }
                result.append(SettingRowItem(
                    key: spec.key, label: spec.label, note: spec.note, group: spec.group,
                    pending: pending, kept: kept, type: "choice",
                    on: nil, textValue: trimmed, numberValue: nil,
                    options: visible, min: 0, max: 1, step: 1, unit: ""
                ))
            case .range(let min, let max, let step, let unit):
                result.append(SettingRowItem(
                    key: spec.key, label: spec.label, note: spec.note, group: spec.group,
                    pending: pending, kept: kept, type: "range",
                    on: nil, textValue: nil, numberValue: Double(trimmed) ?? min,
                    options: [], min: min, max: max, step: step, unit: unit
                ))
            case .duration(let unit, let opts, _, _) where !opts.isEmpty:
                var seen = Set<String>()
                let list = (opts.map(String.init) + [trimmed]).filter { seen.insert($0).inserted }
                result.append(SettingRowItem(
                    key: spec.key, label: spec.label, note: spec.note, group: spec.group,
                    pending: pending, kept: kept, type: "choice",
                    on: nil, textValue: trimmed, numberValue: nil,
                    options: list.map { SettingOptionItem(value: $0, label: "\($0) \(unit)") },
                    min: 0, max: 1, step: 1, unit: unit
                ))
            default:
                continue
            }
        }
        // Only what matters on camera glasses without a display, in a sensible order, with short names.
        let byKey = Dictionary(result.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        var picked: [SettingRowItem] = []
        for pick in PICKED {
            guard var item = byKey[pick.key] else { continue }
            if picked.contains(where: { $0.label == pick.label }) { continue }
            item.group = pick.group
            item.label = pick.label
            item.note = pick.note
            picked.append(item)
        }
        return picked
    }

    private static func itKey(_ spec: SettingSpec) -> String { spec.key }
}

struct SettingsSheet: View {
    let store: IdentityStore
    @Binding var busy: Bool
    @StateObject private var model: GlassesSettingsModel
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    init(store: IdentityStore, busy: Binding<Bool>) {
        self.store = store
        self._busy = busy
        self._model = StateObject(wrappedValue: GlassesSettingsModel())
    }

    private var groups: [(String, [SettingRowItem])] {
        let shown = search.isEmpty
            ? model.items
            : model.items.filter {
                $0.label.localizedCaseInsensitiveContains(search) ||
                $0.group.localizedCaseInsensitiveContains(search)
            }
        var order: [String] = []
        var byGroup: [String: [SettingRowItem]] = [:]
        for item in shown {
            if byGroup[item.group] == nil { order.append(item.group) }
            byGroup[item.group, default: []].append(item)
        }
        return order.map { ($0, byGroup[$0]!) }
    }

    var body: some View {
        NavigationStack {
            Form {
                GrokBotSection(model: model)
                if model.loaded {
                    ForEach(groups, id: \.0) { group, items in
                        Section(group) {
                            ForEach(items) { item in
                                SettingRow(item: item, model: model)
                            }
                        }
                    }
                } else {
                    Section {
                        HStack(spacing: 10) {
                            if !model.failed { ProgressView() }
                            Text(model.status).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .searchable(text: $search, prompt: "Search")
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear { busy = true; model.start() }
        .onDisappear { model.stop(); busy = false }
    }
}

func plainSettingNote(_ note: String?) -> String? {
    guard var note, !note.isEmpty else { return nil }
    note = note.replacingOccurrences(of: "Nothing on the glasses acts on this switch; it is stored and synced only.", with: "Has no effect on these glasses.")
    note = note.replacingOccurrences(of: "Stored and synced only. Nothing on the glasses reads it.", with: "Has no effect on these glasses.")
    note = note.replacingOccurrences(of: "Android's bold text: it adds this much to every font weight (Settings.Secure.FONT_WEIGHT_ADJUSTMENT).", with: "Makes text on the glasses bolder.")
    note = note.components(separatedBy: ". ").filter { !$0.contains("Java") }.joined(separator: ". ")
    note = note.trimmingCharacters(in: .whitespaces)
    if !note.isEmpty && !note.hasSuffix(".") { note += "." }
    return note.isEmpty ? nil : note
}

struct SettingRow: View {
    let item: SettingRowItem
    let model: GlassesSettingsModel
    @State private var slider: Double = 0

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.label)
                if let note = plainSettingNote(item.note) {
                    Text(note).font(.myta(12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            if item.pending { ProgressView().controlSize(.small) }
            if item.kept { Image(systemName: "exclamationmark.triangle").foregroundStyle(.yellow) }
            control
        }
    }

    @ViewBuilder private var control: some View {
        switch item.type {
        case "toggle":
            Toggle("", isOn: Binding(
                get: { item.on ?? false },
                set: { model.toggle(item.key, on: $0) }
            ))
            .labelsHidden()
        case "choice":
            let current = item.textValue ?? ""
            Picker("", selection: Binding(
                get: { current },
                set: { model.set(item.key, value: $0) }
            )) {
                if !item.options.contains(where: { $0.value == current }) {
                    Text("Default").tag(current)
                }
                ForEach(item.options, id: \.value) { opt in
                    Text(opt.label).tag(opt.value)
                }
            }
            .labelsHidden()
        case "range":
            HStack {
                Slider(value: $slider, in: item.min...item.max, step: item.step) { editing in
                    if !editing { model.set(item.key, value: clean(slider)) }
                }
                .frame(width: 120)
                Text(clean(slider) + (item.unit.isEmpty ? "" : " \(item.unit)"))
                    .monospacedDigit()
                    .font(.myta(12))
            }
            .onAppear { slider = item.numberValue ?? item.min }
            .onChange(of: item.numberValue) { _, v in slider = v ?? slider }
        default:
            EmptyView()
        }
    }

    private func clean(_ v: Double) -> String {
        v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v)
    }
}

/// Grok Bot: sign in, pick a bot, pick the button that sends to it.
struct GrokBotSection: View {
    @ObservedObject var model: GlassesSettingsModel
    @ObservedObject private var grok = GrokBot.shared
    @ObservedObject private var hearing = PhoneHearing.shared
    @ObservedObject private var status = AssistantStatus.shared
    @AppStorage("grokButton") private var button = "touchpad"
    @AppStorage("sendBothVersions") private var bothVersions = false
    @AppStorage(PhoneCalls.settingKey) private var contactsOn = false
    @AppStorage(WakePhraseView.key) private var wakePhrase = ""
    @State private var contactsRefused = false
    @State private var confirmDisconnect = false

    private var hasActionButton: Bool {
        model.items.contains { $0.key == "assignable_action_button_short_press_mapping" }
    }

    var body: some View {
        Section("AI bot") {
            if !grok.signedIn {
                Button {
                    grok.signIn()
                } label: {
                    HStack {
                        Text("Connect")
                        Spacer()
                        if grok.busy { ProgressView() }
                    }
                }
            } else {
                Picker("Bot", selection: Binding(
                    get: { grok.botId },
                    set: { id in if let b = grok.bots.first(where: { $0.id == id }) { grok.choose(b); applyButton() } }
                )) {
                    if grok.botId.isEmpty { Text("Choose").tag("") }
                    if !grok.botId.isEmpty, !grok.bots.contains(where: { $0.id == grok.botId }) {
                        Text(grok.botName).tag(grok.botId)
                    }
                    ForEach(grok.bots) { Text($0.name).tag($0.id) }
                }
                Picker("Button", selection: Binding(get: { button }, set: { button = $0; applyButton() })) {
                    Text("Touchpad hold").tag("touchpad")
                    if hasActionButton {
                        Text("Action button").tag("press")
                        Text("Action button hold").tag("hold")
                    }
                }
                Picker("Transcription", selection: Binding(get: { hearing.mode }, set: { mode in
                    hearing.mode = mode
                    if mode == .phone { hearing.prepare() }
                })) {
                    Text("Glasses").tag(PhoneHearing.Mode.glasses)
                    Text("On phone").tag(PhoneHearing.Mode.phone)
                }
                if !MytaModel.shared.demo {
                    NavigationLink {
                        WakePhraseView(model: model)
                    } label: {
                        LabeledContent("Wake phrase", value: wakePhrase.isEmpty ? "Off" : wakePhrase)
                    }
                }
                Toggle(isOn: Binding(get: { contactsOn }, set: { on in
                    if !on { contactsOn = false; PhoneCalls.shared.turnOff(); return }
                    Task {
                        let ok = await PhoneCalls.shared.turnOn()
                        contactsOn = ok
                        contactsRefused = !ok
                    }
                })) {
                    Text("Call by name")
                    Text("Copies your contacts to the glasses so “Hey Meta, call…” works.")
                }
                if contactsRefused {
                    Button("Allow Contacts in Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                }
                if hearing.mode == .phone {
                    Toggle(isOn: $bothVersions) {
                        Text("Send both versions")
                        Text("Adds what the glasses heard when it differs, so your bot can compare.")
                    }
                }
                if hearing.mode == .phone, let p = hearing.progress {
                    ProgressView(value: p)
                }
                if hearing.mode == .phone, !hearing.problem.isEmpty, hearing.progress == nil {
                    Button("Retry download") { hearing.prepare() }
                }
                if !status.line.isEmpty, let at = status.at {
                    LabeledContent("Button status") {
                        Text("\(status.line) · \(at.formatted(date: .omitted, time: .shortened))")
                    }
                }
                if status.waiting > 0 {
                    LabeledContent("Waiting to send", value: "\(status.waiting)")
                }
                if !status.lines.isEmpty {
                    ShareLink("Share button log", item: status.logText)
                }
                if status.at != nil, let audio = lastAudioFile() {
                    ShareLink("Share last recording", item: audio)
                }
                if status.at != nil, let raw = lastPacketsFile() {
                    ShareLink("Share raw audio", item: raw)
                }
                Button("Disconnect", role: .destructive) { confirmDisconnect = true }
                    .confirmationDialog("Disconnect your AI bot?", isPresented: $confirmDisconnect, titleVisibility: .visible) {
                        Button("Disconnect", role: .destructive) { grok.signOut() }
                        Button("Cancel", role: .cancel) {}
                    }
            }
            if !grok.problem.isEmpty {
                Text(grok.problem).font(.myta(12)).foregroundStyle(.red)
            }
        }
        .task(id: grok.signedIn) { if grok.signedIn && grok.bots.isEmpty { await grok.loadBots() } }
        .onChange(of: model.loaded) { _, loaded in if loaded { applyButton() } }
        .onChange(of: grok.enabled) { _, on in if on { applyButton(); GlassesWaker.shared.refresh() } }
    }

    /// The chosen button opens the assistant, which goes to the AI bot; "Hey Meta" goes off. Written whenever the
    /// glasses' settings are read and differ, so a choice made before they loaded still lands.
    private func applyButton() {
        guard model.loaded, grok.enabled else { return }
        func value(_ key: String) -> String? { model.items.first { $0.key == key }?.textValue ?? model.items.first { $0.key == key }?.on.map { $0 ? "true" : "false" } }
        // The glasses' assistant on: the button needs it. "Hey Meta" is left as the user set it.
        model.set("assistant_enabled", value: "true")
        // No second listen after the reply: one press, one note.
        model.set("assistant_follow_up_enabled", value: "false")
        let key = button == "press" ? "assignable_action_button_short_press_mapping"
            : button == "hold" ? "assignable_action_button_long_press_mapping" : nil
        if let key, value(key) != "2" { model.set(key, value: "2") }
    }
}

/// The glasses settings worth showing. Everything else (display, neural band, Meta AI and cloud, calendar,
/// partner apps, privacy toggles, switches the glasses never read) stays out. Same label twice = one row,
/// the first one these glasses offer.
let PICKED: [(key: String, group: String, label: String, note: String)] = [
    ("assignable_action_button_short_press_mapping", "Buttons", "Action button press", "What one press of the action button does."),
    ("assignable_action_button_long_press_mapping", "Buttons", "Action button hold", "What holding the action button does."),
    ("capture_button_short_long_press", "Buttons", "Capture button", "Which takes a photo and which records video: a press or a hold."),
    ("tap_and_hold_mapping", "Buttons", "Touchpad hold", "What touching and holding the side of the glasses does."),
    ("wakeword_enabled", "Buttons", "Hey Meta", "The glasses' own voice commands, like \u{201C}take a photo\u{201D}. Questions go to your bot."),
    ("captouch_enabled", "Buttons", "Touchpad", "Turn off to stop accidental touches. Comes back when you fold the glasses."),
    ("sg_captouch_invert_swipe_direction_horizontal", "Buttons", "Reverse side swipes", "Flips forward and back swipes, like volume."),
    ("sg_captouch_invert_swipe_direction_vertical", "Buttons", "Reverse up/down swipes", "Flips up and down swipes."),
    ("resolution_and_framerate", "Camera", "Video quality", "Higher uses more battery and storage."),
    ("video_duration_ms", "Camera", "Video length", "Longest a video records before it stops."),
    ("eis_mode", "Camera", "Stabilization", "Smooths out shaky video."),
    ("capture_aspect_ratio", "Camera", "Orientation", "Portrait or landscape photos and videos."),
    ("media_auto_leveling_enabled", "Camera", "Auto level", "Straightens tilted photos and videos."),
    ("quick_clips_photo_capture_enabled", "Camera", "Dynamic photo", "Takes a few frames per photo so you can pick the best."),
    ("media_occlusion_removal_enabled", "Camera", "Crop blocked shots", "Crops out hair or a hat when it blocks the camera."),
    ("audio_playback_during_capture_enabled", "Camera", "Music while recording", "Keep your music playing while recording. It may end up in the video."),
    ("music_concurrency_enabled", "Camera", "Music while recording", "Keep your music playing while recording. It may end up in the video."),
    ("avc_enabled", "Sound", "Adaptive volume", "Turns volume up in loud places and down in quiet ones."),
    ("leak_crusher_enabled", "Sound", "Discreet audio", "Makes sound harder for people nearby to hear."),
    ("leak_crusher_intensity", "Sound", "Discreet audio", "Makes sound harder for people nearby to hear."),
    ("audio_balance", "Sound", "Balance", "Left and right speaker balance."),
    ("mono_audio_enabled", "Sound", "Mono", "Same sound from both speakers."),
    ("spatial_media_enabled", "Sound", "Spatial audio", "Music and videos sound like they come from around you."),
    ("tts_speak_speed", "Sound", "Speech speed", "How fast the glasses talk."),
    ("auto_play_pause_on_don_doff", "Sound", "Pause music when taken off", "Pauses when you take the glasses off, resumes when you put them on."),
    ("user_setup_ica_toggle_enabled", "Sound", "Announce calls", "Say who's calling."),
    ("voice_notification_enabled", "Sound", "Status announcements", "Spoken alerts like low battery."),
    ("device_custom_name", "Glasses", "Name", "Shown when your phone connects."),
    ("wear_detection_enabled", "Glasses", "Wear detection", "Pauses things when the glasses come off."),
    ("notification_led_brightness", "Glasses", "Light brightness", "How bright the light on the frame is."),
]
