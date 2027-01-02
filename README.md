<p align="center">
  <img src="MytaPhone/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png" width="120" alt="Myta icon">
</p>

<h1 align="center">Myta</h1>

<p align="center"><b>Your Ray-Ban Meta glasses, without the Meta AI app.</b><br>
Import in one tap, tune every setting, and talk to your own AI. On iPhone and Mac.</p>

<p align="center">
  <a href="https://apps.apple.com/app/id6846834637"><b>📱 Get it on the App Store</b></a>
  &nbsp;·&nbsp;
  <a href="https://github.com/adham-almalla/myta/releases/latest"><b>💻 Download for Mac</b></a>
</p>

<p align="center">
  <img src="docs/screenshots/duo-main.png" width="720" alt="Myta main screen">
</p>

## ✨ What it can do

- 📸 **One-tap import.** Every photo and video comes off the glasses straight into Photos. The glow turns red while it works and green when it's done.
- 🎬 **Finished, not raw.** Steadied videos, upright photos, Live Photos and a proper landscape crop, all done on your phone.
- 🤖 **Your AI, not Meta's.** Press the button or say your own wake phrase, and what you say goes to the bot you pick: ChatGPT, Claude, Muse, Grok, Gemini, Apple Intelligence, OpenClaw, Hermes, Manus, or your own server. The glasses say the answer. Speech can be transcribed on the phone, so your voice never leaves it.
- 🗣️ **Your own wake phrase.** Swap "Hey Meta" for whatever you like. "Take a photo" and the other built-in commands still work.
- 📞 **Call by name.** Say "call Mom" and the glasses find her in your phone's contacts.
- ⚙️ **Every setting that matters.** Buttons, touchpad, camera, sound and more, in a short list that makes sense.
- 🔐 **You own the glasses.** Your phone or Mac becomes the owner. Your Meta login is used once during setup, then erased. Back up ownership to a file and restore it anytime.
- 👀 **Try it without glasses.** Demo mode shows the whole app with sample photos.

<p align="center">
  <img src="docs/screenshots/duo-ai.png" width="320" alt="AI bot settings">
</p>

## 💻 On the Mac too

<p align="center"><img src="docs/screenshots/mac.jpg" width="420" alt="Myta for Mac"></p>

Imports go over the glasses' own Wi-Fi hotspot, so they never get online and never get pushed a firmware update. Photos land in `~/Pictures/Myta`.

**Install:** download `Myta-1.0-mac.dmg` from [the latest release](https://github.com/adham-almalla/myta/releases/latest) and drag Myta to Applications. The first time, macOS blocks it because it isn't notarized: go to **System Settings → Privacy & Security** and click **Open Anyway**. Needs macOS 14 or later.

**Set up:** make the glasses yours with the iPhone app, tap the key → **Back up ownership**, then choose **Restore from backup** on the Mac. New setup on the Mac only works if you build it yourself with your own Meta app tokens.

> Myta is not made by or connected with Meta.

---

## 🛠️ Under the hood

The rest of this page is for people who want to read or build the code.

- **Myta for iPhone** (`MytaPhone/`) is the main app, on the App Store as **Myta glasses**.
- **Myta for Mac** (`mac-app/` plus `bridge/`, `desktop/`, `develop/` and `visor`) was built first. It's a self-contained Mac app.

---

## Feature list

| Feature | iPhone | Mac |
|---|---|---|
| Import photos and videos from the glasses in one tap (big glasses button: red while working, green when done) | ✓, saved to Photos | ✓, saved to `~/Pictures/Myta` |
| Finish each capture: steady videos, upright photos, Live Photos, landscape crop | ✓ | ✓ |
| Delete from the glasses after import (switch) | ✓ | ✓ |
| Battery and connection chip | ✓ | ✓ |
| Glasses settings (a hand-picked short list with plain descriptions) | ✓ | ✓, the same list |
| New setup: make this device the glasses' owner, with a Meta login used once | ✓ | ✓ |
| Back up and restore ownership (`.mytakey` file) | ✓ | ✓ |
| AI bot: the glasses' button or wake phrase sends what you say to your own bot | ✓ | – |
| Your own wake phrase (for example "Hey Ltl") instead of "Hey Meta" | ✓ | – |
| Call by name: phone contacts are copied to the glasses so "call Mom" works | ✓ | – |
| Demo mode ("Try without glasses") | ✓ | – |

---

## Why it's built this way (the owner's choices)

**No Meta AI app and no Meta account kept.** This is a privacy choice. The Meta login is only used during New setup to make this phone or Mac the glasses' owner, and it is erased as soon as setup finishes. The only thing kept is the owner key, which is sealed and stored on the device. After setup, Myta only ever talks to the glasses.

**No internet for the glasses.** On the Mac, imports use the glasses' own Wi-Fi hotspot (`--softap`) rather than your home Wi-Fi. That way the glasses never get online and can't force a firmware update. Automatic updates are also switched off on the glasses.
- Don't factory-reset the glasses.
- Don't open them in the Meta AI app (it takes them back).

**Your own AI bot instead of Meta AI.** Questions go to the bot picked in Settings, and the glasses say its answer. One that takes longer than the glasses wait comes as a notification.
- **Sign in:** ChatGPT, Claude, Muse, ChatGPT dot, Grok Bot. Claude, Muse, the dot and Grok Bot have no official way in for other apps, so those can stop working.
- **On the iPhone:** Apple Intelligence.
- **Your agents:** OpenClaw, Hermes, Manus. When one needs approval, the phone asks.
- **API key:** OpenAI, Claude, Gemini, Grok, OpenRouter, Groq, or any server that speaks Chat Completions.
- Speech can be transcribed **on the phone**, by [TinyASR](https://huggingface.co/TelegramMessenger/TinyASR) (small, 90+ languages) or Parakeet through FluidAudio (English only, fewer mistakes), so audio never leaves the phone. Only the text goes to the bot.
- If the phone is offline, questions wait in an outbox and are asked later.

**Your own wake phrase.** "Hey Meta" commands that the glasses handle themselves, like taking a photo or playing music, are left alone. Everything else goes to the bot, and the wake phrase is removed from the message first.

**Minimal UI.**
- Few words on screen, and no descriptions except short ones in Settings.
- Info (ⓘ) buttons only where really needed.
- Destructive actions always ask for confirmation first: disconnect, factory reset and sign-out.

**Look.**
- A black background with a grainy, drifting color glow behind a white glasses mark that was traced from the owner's own drawing.
- The glow is red while working and green when done.
- The font is Bricolage Grotesque, as `BricolageMyta` in `Resources/Fonts` (OFL licence).
- Liquid Glass buttons on the Mac.

**Demo mode** exists for App Review, because reviewers don't have the glasses. "Try without glasses" uses sample photos and default settings, and never touches Bluetooth, Wi-Fi or Photos.

---

## How it was built

1. **Visor**: [macedonga/visor](https://github.com/macedonga/visor) is an open-source Android app (Kotlin, AGPL-3.0) that worked out the glasses' private protocol. That protocol is Bluetooth LE L2CAP plus an encrypted "AirShield" link, "DataX" channels, and services for media, settings and identity.
2. **Mac (Oct–Nov 2026).** The Mac version compiles Visor's `core/` Kotlin modules unchanged.
   - It adds Mac glue: the Keychain, Wi-Fi, a CLI, and a Swift Bluetooth bridge (`bridge/`) that exposes the glasses' L2CAP channel on `127.0.0.1:47720`.
   - A SwiftUI app (`mac-app/`) runs the `visor` script.
   - `build.sh` packs everything, including a trimmed Java, into one `Myta.app` and `.dmg`.
3. **iPhone (Dec 2026).** The Kotlin engine was ported line by line to Swift (`MytaPhone/Sources/Engine`).
   - Gemini did the first pass from `iphone-port-kit/`; Claude fixed it and finished it.
   - Golden tests check the Swift engine byte for byte against the Kotlin one.
   - `PORTING_NOTES.md` maps every Kotlin file to its Swift file.
   - Features beyond Visor were added after that: the AI bot, on-phone transcription, wake phrase, call by name, demo mode and the new design.
4. **App Store.**
   - Build 42 was rejected because App Review couldn't use the app without glasses.
   - Build 43 added demo mode and passed TestFlight review.
   - Version 1.0 was submitted. App Review asked for more information (Guideline 2.1), which was sent on 2026-12-21 with a screen recording.
   - Version 1.0 is now build 44, Waiting for Review.

The full history is in `git log`, with one commit per build and messages that say what changed and why.

---

## Folder map

| Path | What |
|---|---|
| `MytaPhone/` | **iPhone app** (its own git repo) |
| `MytaPhone/Sources/App/` | SwiftUI app; the main files are listed below |
| `MytaPhone/Sources/Engine/` | Glasses protocol in Swift: `protocol/`, `transport/`, `session/`, `identity/`, `connection/`, `media/`, `settings/`, `importer/`, `assistant/`, `bots/` |
| `MytaPhone/Sources/Develop/` | Finishing captures (steadying, Live Photos, upright JPEGs) |
| `MytaPhone/Resources/` | `settings.tsv` and `settings_ui.json` (the settings list and labels), fonts, art, app icon |
| `MytaPhone/Tests/` | Engine, golden, provisioning, bot, button, contacts, mic and backup tests |
| `MytaPhone/project.yml` | XcodeGen project: version, **build number**, packages (FluidAudio, swift-opus) |
| `MytaPhone/Vendor/` | TinyASR built for iPhone (Telegram, Apache-2.0), and `build-tinyasr.sh`, which builds it |
| `MytaPhone/tools/gen-tokens.sh` | Writes Meta's app tokens into a gitignored Swift file before archiving |
| `MytaPhone/install-on-phone.sh` | Installs straight onto the paired iPhone, without TestFlight |
| `MytaPhone/PORTING_NOTES.md` | Kotlin → Swift file map and porting decisions |
| `App Store/` | Screenshots (iPhone 6.3", 6.9" and iPhone Duo), the review recording, and the answers sent to App Review |
| `mac-app/` | **Mac app** (SwiftUI): `Myta.swift` is the window, menu bar and settings; `Setup.swift` is first-run setup; `brand/` has the logo and icons; `build.sh` packs and installs |
| `visor` | The command the Mac app runs: `scan`, `login`, `setup`, `status`, `import`, `settings`, `backup`, `restore` (`./visor help`) |
| `desktop/` | Kotlin/JVM engine for the Mac: Visor's core plus Mac glue |
| `bridge/` | Swift Bluetooth LE ↔ TCP bridge for the Mac |
| `develop/` | Swift capture finishing for the Mac |
| `upstream/` | Visor checkout the Mac version builds from (commit `68e45e7`) |
| `iphone-port-kit/` (+ `.zip`) | What the iPhone port was made from |
| `Myta Settings.txt` | All 82 settings the glasses expose (Ray-Ban Meta Gen 2) |

### iPhone app files worth knowing

- `MytaApp.swift`: the entry point. It shows the welcome screen, or the main screen once glasses are saved.
- `MytaModel.swift`: all app state, plus connect, check, import, setup and restore.
- `MainView.swift`: the main screen, with the glasses button, Import, gallery and the key menu (Set up glasses, Restore ownership, Leave demo).
- `WelcomeView.swift`: the first screen, with New setup, Restore from backup and Try without glasses.
- `SettingsSheet.swift`: glasses settings, AI bot, transcription, wake phrase, call by name, Disconnect.
- `Demo.swift`: demo mode.
- `BluetoothTransport.swift`, `HotspotManager.swift`, `GlassesWaker.swift`: the Bluetooth L2CAP link, joining the glasses' Wi-Fi, and waking up when the glasses connect.
- `Bots.swift`, `BotSettings.swift`, `BotWeb.swift`: the chosen bot, its conversation, approvals and sign-in screens.
- `SpeechPack.swift`, `TinyEar.swift`: TinyASR's language files (downloaded and checked on first use) and the model itself.
- `GrokBot.swift`, `Outbox.swift`, `PhoneHearing.swift`, `WakePhraseView.swift`, `PhoneCalls.swift`: Grok Bot, offline sending, on-phone transcription, wake phrase setup, and call by name.
- `LoginView.swift`: the one-time Meta login used during New setup.
- `Style.swift`, `GlassesMark.swift`, `GlassesContours.swift`: fonts, colors, the glasses mark and its glow.

---

## Where data lives

**iPhone** (inside the app; deleting the app deletes it):
- `Library/Application Support/Myta/`:
  - `identities.sealed`: the owner key, locked with a Keychain key.
  - `recent/`: the latest imports shown in the gallery.
  - `imported.txt`: what has already been imported.
  - `raw/` and `spool/`: work folders.
- The Keychain holds the sealing key and the bots' sign-ins and keys.
- Photos and videos are saved to the Photos library.

**Mac:**
- `/Applications/Myta.app`: the app, with its engine, Bluetooth helper and Java inside.
- `~/Library/Application Support/VisorMac/`:
  - `identities.sealed`
  - `tokens.properties`: Meta's app tokens, used for new setups.
  - `glasses.uuid`
  - `imported.txt`
  - logs
- Keychain item `visor-mac`: unlocks `identities.sealed`.
- `~/Pictures/Myta`: photos and videos.

**Never publish** `tokens.properties`, `MetaTokens.generated.swift`, any `.mytakey` ownership backup, or the owner key. Whoever has an ownership backup controls the glasses.

---

## Building

### iPhone

Needs Xcode and `xcodegen` (Homebrew). Team `AZPDRHV9J5`, bundle `com.myta.ios`, App Store Connect app id 6846834637.

```bash
cd MytaPhone
tools/gen-tokens.sh                      # once, before archiving (needs the Mac's tokens.properties)
# bump CFBundleVersion in project.yml
xcodegen
nice -n 15 xcodebuild -project MytaPhone.xcodeproj -scheme Myta -destination 'generic/platform=iOS' \
  -archivePath build/Myta.xcarchive -jobs 5 archive -allowProvisioningUpdates
nice -n 15 xcodebuild -exportArchive -archivePath build/Myta.xcarchive \
  -exportOptionsPlist build/ExportOptions.plist -exportPath build/export -allowProvisioningUpdates   # uploads to App Store Connect
```

For a quick test on your own phone, run `./install-on-phone.sh`. Builds run at low priority (`nice -n 15`, `-jobs 5`) so the Mac stays usable.

### Mac

Needs Homebrew `openjdk@21` and Xcode (accept its licence once).

```bash
cd bridge && sed "s|@BRIDGE@|$PWD|" overlay.yaml.in > overlay.yaml   # the overlay needs this folder's full path
swiftc -O main.swift -o visor-bridge -Xcc -ivfsoverlay -Xcc overlay.yaml -vfsoverlay overlay.yaml \
    -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker Info.plist
cd develop && swiftc -O -swift-version 5 main.swift -o visor-develop \
    -Xcc -ivfsoverlay -Xcc ../bridge/overlay.yaml -vfsoverlay ../bridge/overlay.yaml
cd desktop && JAVA_HOME=/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home ./gradlew installDist
cd mac-app && ./build.sh        # packs Myta.app, installs it in /Applications, makes build/Myta.dmg
```

- The overlay works around a duplicate `SwiftBridging` modulemap in some Command Line Tools releases.
- `build.sh` signs the app with the best certificate it finds.
- There's no Developer ID (the account role is Admin, not Account Holder). So on another Mac, the first open needs **System Settings → Privacy & Security → Open Anyway**.

---

## Using it

**iPhone**
1. On the first screen, choose one of:
   - **New setup**: log in to Meta once and put the glasses in pairing mode (hold the capture button about 5 seconds).
   - **Restore from backup**: pick a `.mytakey` file.
   - **Try without glasses**: demo mode.
2. Tap the glasses button or **Import**.
3. Use the gear for Settings.
4. Use the key menu to set up other glasses, restore ownership, or leave demo mode.

**Mac:** the steps are the same. Using two devices works too: back up ownership on one and restore it on the other. Both then own the glasses, but the glasses connect to one device at a time.

---

## Notes and gotchas

- The glasses only advertise over Bluetooth when no phone is holding them, or when they're in pairing mode.
- iOS and macOS sometimes give the glasses a new Bluetooth id. Myta notices this and saves the new one.
- The glasses' microphone audio is Opus. It's decoded with libopus (swift-opus) because Apple's decoder turned it into noise.
- Importing on the Mac drops your Mac's Wi-Fi for about a minute while it joins the glasses' hotspot. Ethernet stays up.
- `simctl io screenshot` fails on the iPhone Duo simulator, so the Duo App Store shots were taken on a real phone.
- The support and privacy page is at https://adham-almalla.github.io/myta-glasses/ (repo `adham-almalla/myta-glasses`).

## Licence

Built on Visor's code, so Myta is **AGPL-3.0**.
