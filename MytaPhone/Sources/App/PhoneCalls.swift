import CallKit
import Contacts
import Engine
import UIKit
import UserNotifications

/// "Hey Meta, call Nico": the phone's contacts go to the glasses, which hand the call to Myta with the name. Myta
/// finds it among the contacts; iOS lets no app start a call by itself, so a "Call Nico" notification does: a tap calls.
final class PhoneCalls: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = PhoneCalls()
    static let settingKey = "contactsOnGlasses"

    static var enabled: Bool { UserDefaults.standard.bool(forKey: settingKey) }
    static var allowed: Bool { CNContactStore.authorizationStatus(for: .contacts) == .authorized }

    private let store = CNContactStore()
    private let calls = CXCallObserver()
    private let lock = NSLock()
    private var sync: ContactSync?
    private var pending: Task<Void, Never>?
    private var lastSent: [GlassesContact] = []

    private override init() {
        super.init()
        UNUserNotificationCenter.current().delegate = self
        NotificationCenter.default.addObserver(forName: .CNContactStoreDidChange, object: nil, queue: nil) { [weak self] _ in
            self?.syncSoon(after: 5)
        }
    }

    /// The glasses' link is up: their contacts go through `drive`, sent with `send`.
    func attach(drive: RlDriveResponder, send: @escaping @Sendable (Data) async throws -> Void) {
        lock.withLock { sync = ContactSync(drive: drive, send: send) }
        syncSoon(after: 10)
    }

    func detach() {
        lock.withLock { sync = nil; pending?.cancel(); pending = nil }
    }

    /// The switch in Settings: ask for the contacts (and the notifications the calls need), then send them.
    func turnOn() async -> Bool {
        let granted = (try? await store.requestAccess(for: .contacts)) ?? false
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        guard granted else { return false }
        syncSoon(after: 0)
        return true
    }

    /// The switch turned off: the glasses forget the contacts, now or when they next connect.
    func turnOff() {
        UserDefaults.standard.set(true, forKey: Self.clearKey)
        syncSoon(after: 0)
    }
    private static let clearKey = "contactsClearPending"

    func syncSoon(after seconds: Double) {
        lock.withLock {
            pending?.cancel()
            pending = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                guard !Task.isCancelled else { return }
                await self?.syncNow()
            }
        }
    }

    private func syncNow() async {
        guard let sync = lock.withLock({ sync }) else { return }
        if !Self.enabled {
            guard UserDefaults.standard.bool(forKey: Self.clearKey) else { return }
            let r = await sync.sync([])
            guard r.answered else { return }
            UserDefaults.standard.set(false, forKey: Self.clearKey)
            return assistantLog("Removed \(r.removed) contacts from the glasses")
        }
        UserDefaults.standard.set(false, forKey: Self.clearKey)
        guard Self.allowed else { return }
        // Not done() after: that would end a press's own hold too.
        StayAwake.hold(25)
        let mine = readContacts()
        let r = await sync.sync(mine)
        guard r.answered else { return assistantLog("The glasses didn't answer the contacts sync") }
        lock.withLock { lastSent = mine }
        if r.sent + r.removed > 0 {
            assistantLog("Contacts on the glasses: \(mine.count) on the phone, \(r.sent) sent, \(r.removed) removed")
        }
    }

    // MARK: - Contacts

    func readContacts() -> [GlassesContact] {
        let keys: [CNKeyDescriptor] = [
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
            CNContactPhoneNumbersKey as CNKeyDescriptor,
            CNContactNicknameKey as CNKeyDescriptor,
            CNContactOrganizationNameKey as CNKeyDescriptor,
        ]
        var out: [GlassesContact] = []
        let request = CNContactFetchRequest(keysToFetch: keys)
        try? store.enumerateContacts(with: request) { c, _ in
            var numbers: [GlassesContact.Number] = []
            for labeled in c.phoneNumbers {
                let number = dialable(labeled.value.stringValue)
                guard number.filter(\.isNumber).count >= 3, !numbers.contains(where: { $0.number == number }) else { continue }
                let label = labeled.label.map { CNLabeledValue<CNPhoneNumber>.localizedString(forLabel: $0) } ?? "phone"
                numbers.append(.init(type: Self.type(labeled.label), countryCode: callingCode(number),
                                     label: label.isEmpty ? "phone" : label, number: number))
            }
            let name = CNContactFormatter.string(from: c, style: .fullName) ?? c.organizationName
            guard !numbers.isEmpty, !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            out.append(GlassesContact(id: c.identifier, name: name, numbers: numbers,
                                      nicknames: c.nickname.isEmpty ? [] : [c.nickname]))
        }
        return out
    }

    /// iOS labels to the glasses' kinds: work 0, home 1, mobile 2, other 3.
    private static func type(_ label: String?) -> Int {
        switch label {
        case CNLabelPhoneNumberMobile, CNLabelPhoneNumberiPhone: return 2
        case CNLabelHome: return 1
        case CNLabelWork: return 0
        default: return 3
        }
    }

    // MARK: - Calls

    /// The glasses' call, by name: what to say back.
    func callByName(_ names: [String], whatsApp: Bool, kind: Int? = nil) async -> String {
        guard Self.enabled else { return "Turn on Call by name in Myta first." }
        guard Self.allowed else { return "Myta can't see your contacts. Allow them in Settings." }
        let contacts = readContacts()
        guard let (c, _) = ContactMatch.best(names, in: contacts.map { ($0, [$0.name] + $0.nicknames) }) else {
            assistantLog("No contact matches \(names.map { "\"\($0)\"" }.joined(separator: ", "))")
            return "I couldn't find \(names.last ?? "them") in your contacts."
        }
        // The number asked for, else the mobile, else the first.
        let asked = kind.flatMap { k in c.numbers.first { $0.type == k } }
        let number = asked?.number ?? c.numbers.first { $0.type == 2 }?.number ?? c.numbers[0].number
        let kindName = kind.map { ["work", "home", "mobile"][$0] }
        assistantLog("Calling \(c.name) (…\(number.filter(\.isNumber).suffix(4)))" + (kindName.map { " for \($0)" } ?? ""))
        if let problem = await notify(name: c.name, number: number, whatsApp: whatsApp) { return problem }
        if let kindName, asked == nil { return "\(c.name) has no \(kindName) number. Tap your phone to call the other one." }
        return "Tap your phone to call \(c.name)."
    }

    /// The phone's own call, for the glasses' call-state question.
    func callState() -> CallControl.CallState? {
        let list = calls.calls.filter { !$0.hasEnded }
        if list.contains(where: \.hasConnected) { return .active }
        if list.contains(where: { !$0.isOutgoing && !$0.hasConnected }) { return .ringing }
        return nil
    }

    /// What the glasses asked for, as a notification to tap: iOS starts no call without one.
    func place(provider: Int, callee: String) async -> String? {
        let number = dialable(callee)
        guard !number.isEmpty else { return "No number to call" }
        if callState() != nil { return "A call is already under way" }
        let who = lock.withLock { lastSent }.first { $0.numbers.contains { $0.number == number } }?.name ?? number
        return await notify(name: who, number: number, whatsApp: provider == PROVIDER_WHATSAPP)
            ?? "Tap the notification on your phone to call"
    }

    /// Nil when the notification is up.
    private func notify(name who: String, number: String, whatsApp: Bool) async -> String? {
        if callState() != nil { return "A call is already under way." }
        let url = whatsApp ? "whatsapp://send?phone=\(number.filter(\.isNumber))" : "tel:\(number)"
        let content = UNMutableNotificationContent()
        content.title = whatsApp ? "WhatsApp \(who)" : "Call \(who)"
        content.body = whatsApp ? "Tap to open the chat" : "Tap to call"
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        content.userInfo = ["url": url]
        let request = UNNotificationRequest(identifier: "call", content: content, trigger: nil)
        do { try await UNUserNotificationCenter.current().add(request) }
        catch { return "I couldn't show the call notification." }
        return nil
    }

    @MainActor func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        if let a = info["approval"] as? String { return await Bots.shared.answered(response.actionIdentifier, a) }
        guard let s = info["url"] as? String, let url = URL(string: s) else { return }
        await MainActor.run { UIApplication.shared.open(url) }
    }

    @MainActor func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
