# MytaPhone Porting Notes

## File Mapping

| Reference File | iOS Swift File | Status | Notes |
|---|---|---|---|
| `protocol/Constants.kt` | `Sources/Engine/protocol/Constants.swift` | done | Exact constants and enums |
| `protocol/Wire.kt` | `Sources/Engine/protocol/Wire.swift` | done | Protobuf-lite varint & length-delimited codec |
| `protocol/Framing.kt` | `Sources/Engine/protocol/Framing.swift` | done | AirShield 1-byte substream framing |
| `protocol/Header.kt` | `Sources/Engine/protocol/Header.swift` | done | DataX 4-byte header + extension tags |
| `protocol/Thrift.kt` | `Sources/Engine/protocol/Thrift.swift` | done | Compact protocol reader, writer, and in-place patchers |
| `protocol/Messages.kt` | `Sources/Engine/protocol/Messages.swift` | done | `RequestEncryption`, `EnableEncryption`, `EndLinkSetup`, `LinkSetupConfig`, `LinkUuid` |
| `protocol/Ecdh.kt` | `Sources/Engine/protocol/Ecdh.swift` | done | `CryptoKit` P-256 ECDH (`secp256r1`) |
| `protocol/Kdf.kt` | `Sources/Engine/protocol/Kdf.swift` | done | `CryptoKit` HKDF-SHA256 key derivation |
| `protocol/Cipher.kt` | `Sources/Engine/protocol/Cipher.swift` | done | `CommonCrypto` AES-256-CBC + `CryptoKit` HMAC-SHA256 + `+0xC0` padding |
| `protocol/Binding.kt` | `Sources/Engine/protocol/Binding.swift` | done | `HandshakeBinding` TX/RX channel binding |
| `transport/Transport.kt` | `Sources/Engine/transport/Transport.swift` | done | `Transport` protocol and error types |
| `transport/Sdu.kt` | `Sources/Engine/transport/Sdu.swift` | done | DataX & AirShield SDU length framing |
| `transport/SduStream.kt` | `Sources/Engine/transport/SduStream.swift` | done | Async SDU reader/writer over `AsyncByteChannel` |
| `transport/TcpTransport.kt` | `Sources/Engine/transport/TcpTransport.swift` | done | `NWConnection` TCP transport for Wi-Fi soft AP |
| `transport/WireLog.kt` | `Sources/Engine/transport/WireLog.swift` | done | `WireLog` and `FileWireLog` |
| `transport/LinkMeter.kt` | `Sources/Engine/transport/LinkMeter.swift` | done | Receive byte/timestamp meter |
| `session/ChannelRegistry.kt` | `Sources/Engine/session/ChannelRegistry.swift` | done | Local/peer DataX channel registry |
| `session/DataXConnection.kt` | `Sources/Engine/session/DataXConnection.swift` | done | Channel mux, delta type cache, padding strip |
| `session/Events.swift` | `Sources/Engine/session/Events.swift` | done | `SessionEvent`, `LinkState`, `ServiceData`, etc. |
| `session/SecureLink.kt` | `Sources/Engine/session/SecureLink.swift` | done | AirShield handshake and encrypted `PlaintextLink` |
| `session/TrustExchange.kt` | `Sources/Engine/session/TrustExchange.swift` | done | `TrustResult` and `TrustExchange` |
| `session/GlassesSession.kt` | `Sources/Engine/session/GlassesSession.swift` | done | Reconnecting session supervisor and pump |
| `identity/Der.kt` | `Sources/Engine/identity/Der.swift` | done | Minimal DER TLV reader |
| `identity/Bundle.kt` | `Sources/Engine/identity/Bundle.swift` | done | `IdentityBundle` & `.mytakey` JSON serialization |
| `identity/Credentials.kt` | `Sources/Engine/identity/Credentials.swift` | done | SEC1 & PKCS#8 PEM parsing into `P256.Signing.PrivateKey` |
| `identity/Diagnosis.kt` | `Sources/Engine/identity/Diagnosis.swift` | done | Key/link diagnosis state machine |
| `identity/IdentityStore.kt` | `Sources/Engine/identity/IdentityStore.swift` | done | Sealed `identities.sealed` persistence |
| `identity/Sealing.kt` | `Sources/Engine/identity/Sealing.swift` | done | `Sealer` protocol & `SealingException` |
| `identity/Trust.kt` | `Sources/Engine/identity/Trust.swift` | done | svc36 `IdentityTrustExchange` & ECDSA digest signing |
| `identity/Verify.kt` | `Sources/Engine/identity/Verify.swift` | done | `verifyBundle` probe |
| `connection/Canary.kt` | `Sources/Engine/connection/Canary.swift` | done | svc100 peer build info announcement |
| `connection/Clock.kt` | `Sources/Engine/connection/Clock.swift` | done | svc22 clock/timezone sync |
| `connection/DeviceInfo.kt` | `Sources/Engine/connection/DeviceInfo.swift` | done | svc100/3 `DeviceInfo` decoder |
| `connection/GlassesConnection.kt` | `Sources/Engine/connection/GlassesConnection.swift` | done | High-level connection coordinator |
| `connection/GlassesSessionHost.kt` | `Sources/Engine/connection/GlassesSessionHost.swift` | done | `GlassesSessionHost` & `RealSessionHostFactory` |
| `connection/GlassesState.kt` | `Sources/Engine/connection/GlassesState.swift` | done | `GlassesLink`, `GlassesTarget`, `GlassesState` |
| `connection/SessionHost.kt` | `Sources/Engine/connection/SessionHost.swift` | done | `SessionHost` & `SessionHostFactory` |
| `connection/Shutter.kt` | `Sources/Engine/connection/Shutter.swift` | done | svc28 `SNIntent` camera control |
| `connection/Status.kt` | `Sources/Engine/connection/Status.swift` | done | svc28 `DeviceState` & `Battery` decoder |
| `connection/TransportFactory.kt` | `Sources/Engine/connection/TransportFactory.swift` | done | `TransportFactory` protocol |
| `media/Airship.kt` | `Sources/Engine/media/Airship.swift` | done | svc20 `AirshipReceiver` + Adler-32 verification |
| `media/Captures.kt` | `Sources/Engine/media/Captures.swift` | done | svc18 capture list & FlatBuffer parser |
| `media/Proto.kt` | `Sources/Engine/media/Proto.swift` | done | Minimal protobuf writer/reader for airship & svc10 |
| `mac-glue/MacWifi.kt` | `Sources/Engine/media/Wifi.swift` | done | svc10 `createSoftAp`, `parseSoftApInfo`, `joinAccessPoint` |
| `settings/GlassesSettings.swift` | `Sources/Engine/settings/GlassesSettings.swift` | done | svc31 write + svc33 RLDrive sync & `settings.tsv` loader |
| `settings/ProtoValue.kt` | `Sources/Engine/settings/ProtoValue.swift` | done | Protobuf field order editor |
| `settings/RlDrive.swift` | `Sources/Engine/settings/RlDrive.swift` | done | svc33 chunked RLDrive sync responder |
| `settings/SettingSpec.swift` | `Sources/Engine/settings/SettingSpec.swift` | done | `settings_ui.json` loader & display formatting |
| `mac-glue/Mac.kt` | `Sources/Engine/importer/KeychainSealer.swift` | done | `AesGcmSealer` (`VMS1`) + iOS Keychain key storage |
| `mac-glue/Importer.kt` | `Sources/Engine/importer/Importer.swift` | done | Capture import over SoftAP/Bluetooth + `imported.txt` |
| `mac-glue/Settings.kt` | `Sources/App/SettingsSheet.swift` | done | In-process SwiftUI settings sheet |
| `mac-glue/Main.kt` | — | skipped | CLI runner replaced by `MytaModel.swift` |
| `swift-mac/BluetoothBridge.swift` | `Sources/App/BluetoothTransport.swift` | done | Direct CoreBluetooth L2CAP CoC transport & scanner |
| `swift-mac/Develop.swift` | `Sources/Develop/Develop.swift` | done | Adapted as `Develop.process(captureDir:outDir:log:)` |
| `swift-mac/MytaMacUI.swift` | `Sources/App/MytaApp.swift`, `MainView.swift`, `WelcomeView.swift`, `MytaModel.swift` | done | Native iOS SwiftUI app |
| `swift-mac/visor-script.sh` | — | skipped | Shell orchestration replaced by in-process Swift |

## Porting Notes & Key Decisions

- **ECDSA Raw Digest Signing (`Trust.swift`)**: `Trust.kt` uses `Signature.getInstance("NONEwithECDSA")` to sign the 32-byte `txChallenge` without hashing it again. `CryptoKit.P256.Signing.PrivateKey.signature(for: Data)` hashes its input with SHA-256, so `Trust.swift` uses `SecKeyCreateWithData` + `SecKeyCreateSignature(..., .ecdsaSignatureDigestX962SHA256, txChallenge)` to sign the 32-byte digest directly, followed by low-S canonicalization.
- **L2CAP Transport (`BluetoothTransport.swift`)**: Replaces `BluetoothBridge.swift` + `TcpTransport` for Bluetooth. Reads the PSM from `05ACBE9F-6F61-4CA9-80BF-C8BBB52991C0` on service `FD5F` (falling back to `0x80`), opens a fresh `CBL2CAPChannel` per session, ignores Meta Neural Band (`product == 1537`), and updates the stored CoreBluetooth UUID if the peripheral's identifier changes.
- **Soft AP Wi-Fi (`HotspotManager.swift`)**: Uses `NEHotspotConfigurationManager` (requires the `com.apple.developer.networking.HotspotConfiguration` entitlement). If joining fails or is declined, `Importer` falls back to Bluetooth transfer.
- **Omitted**: Meta OAuth login, first-time device provisioning (`change-owner`), and any Meta server communication, per requirements. Ownership is restored exclusively from `.mytakey` files.
