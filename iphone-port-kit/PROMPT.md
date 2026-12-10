# Prompt: port Myta's engine to an iPhone app (Swift)

Paste everything below the line into Gemini, together with this whole folder (`iphone-port-kit`).

---

You are porting a working Mac app to iPhone.

**First, get the files.** They come in a zip called `iphone-port-kit.zip`, most likely in `~/Downloads`. If you
don't have an `iphone-port-kit` folder open, find the zip yourself (look in `~/Downloads`, then search the home
folder), unzip it next to where it is, and work inside the unzipped `iphone-port-kit` folder. Write your output,
the `MytaPhone/` folder, inside it as well. Don't ask me where the files are: find them. Read every file in that
folder before writing code.

## What Myta is

Myta imports photos and videos from Ray-Ban / Oakley Meta smart glasses **without Meta's app**. It already works
on the Mac. On the Mac it is three parts:

1. `reference/swift-mac/BluetoothBridge.swift`: Swift. It holds the glasses over Bluetooth LE (CoreBluetooth), opens
   their L2CAP channel and exposes it to the engine as a localhost TCP socket.
2. `reference/kotlin-engine/`: Kotlin (JVM). This is the engine. It speaks the glasses' protocol over that channel:
   framing, encryption, the owner handshake, the media service (list, download and delete captures), the glasses'
   own Wi-Fi hotspot for fast downloads ("soft AP"), battery/status and settings.
3. `reference/swift-mac/Develop.swift`: Swift. It finishes downloaded captures: photos become upright JPEGs, live
   captures become Apple Live Photos, and videos are stabilized from the glasses' motion logs.

`reference/swift-mac/MytaMacUI.swift` is the Mac window (SwiftUI) and `reference/swift-mac/visor-script.sh` is the
shell script that ties the parts together. Use both to see how the parts are called and in what order.

iPhones cannot run the JVM, so **the Kotlin engine must be rewritten in Swift**. That rewrite is your main job.

## The goal

Build a native iPhone app in SwiftUI, called **Myta** (bundle id `com.myta.ios`, iOS 17+), that does what the Mac
app does:

- **Restore ownership from a `.mytakey` file.** The user picks the file with the Files picker. The file's format is
  the JSON written by `bundlesToJson` in `kotlin-engine/identity/Bundle.kt`. Store the owner key in the iOS Keychain
  (this replaces `MacSealer` in `mac-glue/Mac.kt`, which seals with the macOS `security` tool). Then scan for the
  glasses over Bluetooth and remember their CoreBluetooth identifier. The identifier is different on every device.
- **Check the glasses**: connect and show the battery (see `connection/Status.kt` and the `status` command in
  `mac-glue/Main.kt`).
- **Import**: download everything new, by Wi-Fi when possible and by Bluetooth otherwise. Optionally delete each
  item from the glasses after a safe download. Finish each item with Develop and save it to the Photos library
  (PhotoKit, add-only permission). Remember what was already imported, like `imported.txt` in `mac-glue/Importer.kt`.
- **Settings**: read and change the glasses' settings (`settings/`, `mac-glue/Settings.kt`, and
  `resources/settings.tsv` and `resources/settings_ui.json`).
- **Leave out entirely**: Meta login, first-time setup of new glasses and anything that contacts Meta's servers.
  Ownership only ever comes from the `.mytakey` backup.

## How to port

- **Port, don't invent.** Every byte the app sends must match what the Kotlin sends: framing, headers, Thrift and
  protobuf encoding, the key derivation, the cipher and nonce handling, message ids and constants. Translate each
  Kotlin file into a Swift file of the same name and keep the same function names, so the two can be compared line
  by line. Where you are unsure what the Kotlin does, write `// PORT-CHECK:` with the question. Do not guess
  silently.
- **Crypto**: use CryptoKit (P-256 ECDH, AES-GCM, HKDF, SHA-256, HMAC). For the PEM and DER key formats, port
  `identity/Der.kt` exactly. Match byte order and padding precisely.
- **Coroutines**: Kotlin coroutines and flows become Swift `async`/`await`, actors and `AsyncStream`.
- **Transport**: no localhost TCP on the phone. Open the L2CAP channel directly with CoreBluetooth
  (`openL2CAPChannel`) and feed its input and output streams to the ported transport. That replaces
  `transport/TcpTransport.kt` plus the bridge's socket. Keep the bridge's logic:
  - read the PSM from the FD5F service's characteristic, falling back to PSM 0x80;
  - open a fresh channel for each session;
  - reconnect when the link drops;
  - if the saved identifier is unknown, take the first Meta glasses advert, but never a Neural Band (product 1537).
- **Wi-Fi import**: the glasses create a hotspot (soft AP, see `mac-glue/MacWifi.kt` and `mac-glue/Importer.kt`).
  Join it with `NEHotspotConfiguration` (needs the Hotspot Configuration capability), download over it, then remove
  the configuration. If joining fails, fall back to Bluetooth like the Mac does.
- **Develop.swift** uses only AVFoundation, CoreImage and ImageIO, so it should work on iOS with small changes.
  Wrap it as a function the importer calls; don't make it a separate program.
- **Background**: keep the screen awake during an import (`isIdleTimerDisabled`). Background Bluetooth is not
  needed.
- **Info.plist**:
  - `NSBluetoothAlwaysUsageDescription`
  - `NSPhotoLibraryAddUsageDescription`
  - `NSLocalNetworkUsageDescription`, if needed for the soft AP sockets
  - the `.mytakey` document type, so the file opens Myta from Files and AirDrop

## The UI

Copy the Mac app's look (`MytaMacUI.swift`) and the brand images in `brand/`:

- dark background;
- the Myta logo at the top left;
- small round buttons at the top right for battery, settings and ownership;
- a big glasses image with a red glow, turning green when an import finishes;
- an **Import** button;
- a "Delete from glasses after import" switch;
- a strip of recent imports.

Use plain, friendly messages, like the Mac's `plain()` function. For example: "Couldn't reach your glasses. Take
them out of the case, unfold them, keep them near the phone and try again."

First run: a welcome screen with one button, **Restore ownership…**, plus a line explaining that the `.mytakey` file
comes from the Myta Mac app (Ownership button → Back up ownership…).

## What to hand back

A folder `MytaPhone/` containing:

1. `project.yml` for XcodeGen, so the project can be generated with `xcodegen` (no hand-made .xcodeproj).
   Development team `AZPDRHV9J5`, automatic signing.
2. `Sources/Engine/`: the Swift port, one file per Kotlin file, with the same names.
3. `Sources/App/`: the SwiftUI app, the Bluetooth link and the PhotoKit saving.
4. `Sources/Develop/`: Develop.swift adapted for iOS.
5. `Tests/`: unit tests for everything that doesn't need the glasses:
   - framing, header, Thrift and protobuf round trips;
   - key derivation and cipher using fixed inputs;
   - PEM and DER parsing;
   - `.mytakey` JSON parsing;
   - settings table loading.

   Where the Kotlin code shows exact expected bytes, test against those bytes.
6. `PORTING_NOTES.md`:
   - a table of Kotlin file → Swift file, with done / partial / skipped status;
   - every `PORT-CHECK` question;
   - anything you left out and why.

Write complete files, not snippets or "…rest of implementation". If it is too much for one answer, go module by
module in this order and say which module comes next:

1. protocol
2. transport
3. session
4. identity
5. connection
6. media
7. settings
8. importer
9. app
