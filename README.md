# Myta

Myta brings photos and videos from Meta glasses to a Mac, with no Meta AI app and no Meta account kept. Myta is
not made by or connected with Meta.

It is a Mac port of [Visor](https://github.com/macedonga/visor) (AGPL-3.0), whose `core/` modules it compiles
unchanged, so Myta is AGPL-3.0 too.

## Using it

Myta is one self-contained app: its engine, Bluetooth helper and its own Java are inside it. To put it on another
Mac (Apple Silicon), open `mac-app/build/Myta.dmg` there and drag Myta to Applications. The first time, macOS may
say it cannot check the app: open **System Settings → Privacy & Security** and click **Open Anyway** once.

Open **Myta** from `~/Applications`.

- **First time on a Mac**, Myta offers two ways in:
  - **New setup**: log in to Meta inside Myta, put the glasses in pairing mode (open them, hold the capture
    button about 5 seconds), and Myta makes this Mac their owner. The Meta login is erased when setup ends; only
    the owner key is kept. The Meta AI app loses the glasses until it sets them up again.
  - **I have an ownership backup**: pick a `.mytakey` file made on another Mac. No Meta login.
- **The glasses** (or **Import**, or Return): connects, copies everything new over the glasses' own Wi-Fi
  (your Mac's Wi-Fi drops for a minute; Ethernet stays up), steadies videos, makes live photos, and clears the
  glasses if *Delete from glasses after import* is on. Red while working, green when done.
- **Show in Finder** (above the strip of imports): `~/Pictures/Myta`.
- Top right: the **battery** button checks the glasses, the **gear** opens the glasses' own settings (82 on
  Ray-Ban Meta Gen 2; listed in `Myta Settings.txt`), and the **key** is ownership: *Back up ownership…* saves the
  owner key to a file, *Restore ownership…* loads one, and *Set up glasses again…* is for after a factory reset or
  for new glasses.
- **Using two Macs**: back up ownership on one, choose *I have an ownership backup* on the other. Both own the
  glasses; they connect to one Mac at a time.

Keep an ownership backup somewhere private (whoever has it controls the glasses). Without it, a new Mac or a
factory reset needs a Meta login again. Do not factory-reset the glasses, keep their automatic updates off, and do
not open them in the Meta AI app.

## Where things are

| Path | What |
|---|---|
| `~/Applications/Myta.app` | the app, with everything it runs on inside |
| `~/custom scripts/Myta` | this folder: the source and the build |
| `~/Library/Application Support/VisorMac` | `identities.sealed` (owner key, locked), `tokens.properties` (Meta's app tokens, for new setups), `glasses.uuid` (the glasses' Bluetooth id on this Mac), `imported.txt` (what is already imported), logs |
| Keychain item `visor-mac` | the key that unlocks `identities.sealed` |
| `~/Pictures/Myta` | photos and videos |

Never publish `tokens.properties` or an ownership backup.

## The parts

- `mac-app/`: the Myta app (SwiftUI). `Myta.swift` is the main window, menu bar and settings; `Setup.swift` the
  first-run setup. `brand/` holds the logo, icon and glasses images (`glasses-photo.webp` is Meta's product photo:
  replace it before publishing).
- `visor`: the command the app runs (a copy sits in `Myta.app/Contents/Resources/engine`). `scan`, `login`, `setup`, `status`, `import`, `settings`, `backup`, `restore`;
  `./visor help` lists the options.
- `desktop/`: Kotlin/JVM. Upstream's protocol, session, identity, connection, media and settings code, plus the
  Keychain store, Wi-Fi joining, importer and CLI.
- `bridge/`: Swift. Holds the glasses over Bluetooth LE and exposes their L2CAP channel on `127.0.0.1:47720`.
- `develop/`: Swift. Finishes each capture: steadies videos (upstream's Steady, ported), crops landscape shots,
  turns live photos into Apple Live Photos, and writes upright JPEGs.
- `upstream/`: the Visor checkout it builds from (not in this repository; clone
  `https://github.com/macedonga/visor`, built against `68e45e7`).

Only login and setup talk to Meta (`accounts.meta.com`, `graph.facebook-hardware.com`). Everything else talks only
to the glasses.

## Build

Needs Homebrew `openjdk@21` and Xcode (for the Liquid Glass button; accept its license once with
`sudo /Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild -license accept`).

    cd bridge && swiftc -O main.swift -o visor-bridge -Xcc -ivfsoverlay -Xcc overlay.yaml -vfsoverlay overlay.yaml \
        -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker Info.plist
    cd develop && swiftc -O -swift-version 5 main.swift -o visor-develop \
        -Xcc -ivfsoverlay -Xcc ../bridge/overlay.yaml -vfsoverlay ../bridge/overlay.yaml
    cd desktop && JAVA_HOME=/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home ./gradlew installDist
    cd mac-app && ./build.sh        # packs Myta.app, installs it in ~/Applications, makes build/Myta.dmg

`build.sh` packs the three parts above, a trimmed Java (jlink, about 33 MB) and the window into one app, signs
every program inside with the best certificate on this Mac (Developer ID, else Apple Development, else ad hoc;
`MYTA_SIGN` overrides) and makes the .dmg. With a Developer ID certificate (only the Apple developer team's Account
Holder can create one) and a saved notary profile (`xcrun notarytool store-credentials myta-notary`), it also
notarizes the .dmg so it opens on any Mac with no warning.

The overlay works around a duplicate `SwiftBridging` modulemap in some Command Line Tools releases.
