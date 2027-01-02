# medXfer

> 🇬🇧 **English** · 🇫🇷 [Lire en français](README.fr.md)

**Fast, encrypted, serverless local file transfer** for **Android, Windows, Linux, and CLI (`xfer`)**.

medXfer transfers files and full folder trees directly between nearby devices over Wi-Fi, hotspot, or Ethernet—with **no cloud, no account, no telemetry**, and built-in media viewers.

> **Beta notice (`0.9.0-beta` — Gate G4):** PIN and Bluetooth pairing use CPace (`draft-irtf-cfrg-cpace-21`), verified against the draft test vectors, and are pending an independent external cryptographic audit ([review dossier](docs/medxfer-g4-dossier-revue.md)). For the strongest pairing security, use the **QR code**.

---

## Features

- **Encrypted by default**: mutual TLS 1.3 (ECDSA P-256 device identities, pinned SHA-256 fingerprints, no session tickets) and per-chunk SHA-256 verification.
- **Flexible pairing**: QR code, 6-digit PIN (channel-bound CPace), Bluetooth LE proximity discovery with 5 GHz Wi-Fi Direct/hotspot handoff, and opt-in mutual trust (ephemeral sessions by default).
- **Web Share**: share files—or the medXfer app itself—over temporary HTTPS (QR + PIN) with any device that only has a web browser.
- **Safe, resumable storage**: `os.Root` path confinement, atomic `.part` staging with crash-safe journals (`MXST`), automatic pause on disk full, and automatic English receive folders (`Images/`, `Videos/`, `Audio/`, `Apps/`, `Documents/`, `Folders/`, `Other/`) without overwriting user files.
- **Built-in explorer & viewers**: browse apps, photos, videos, audio, and files directly; view images, PDFs, videos, and play background audio without leaving medXfer.
- **Headless CLI (`xfer`)**: `send`, `recv`, `pair`, `node`, `share`, `bench`, `report`, and `bundle` for Termux and servers.

## Supported Platforms

| Platform | Requirements | Distribution |
|---|---|---|
| **Android** (`com.exansial.medxfer`) | Android 11+ (`arm64-v8a` & 32-bit `armeabi-v7a`) | Universal & split APKs on GitHub Releases (Google Play planned) |
| **Windows** | Windows 10/11 (x64) | Inno Setup installer (firewall + *Send to*) & portable `.zip` |
| **Linux** | x64, glibc ≥ 2.34 (Ubuntu 22.04+, Debian 12+, Zorin 17+) | `.deb` package & portable `.tar.gz` |
| **CLI (`xfer`)** | Go 1.25+ (Linux, Windows, macOS, Termux) | Build from source |

*macOS and iOS apps are planned after `v1.0.0` (milestone J9).*

## Installation

Download the latest release from [GitHub Releases](https://github.com/Medboy224/medXfer/releases) and verify the published SHA-256 checksums.

- **App installation & firewall rules**: [docs/guide-utilisation-app.md](docs/guide-utilisation-app.md) *(FR)*
- **CLI usage (`xfer`)**: [docs/guide-utilisation-cli.md](docs/guide-utilisation-cli.md) *(FR)*
- **Android signing & Play App Signing (`pepk.jar`)**: [docs/publication-android.md](docs/publication-android.md) *(FR)*

## Architecture

- **Go core (`pkg/`, `cmd/`)**: networking, TLS 1.3, PAKE/pairing, discovery, transfer engine, crash-safe storage, Web Share, and benchmarks—compiled as a C shared library (`cmd/libmedxfer`) loaded via `dart:ffi`.
- **Flutter app (`app/`)**: cross-platform UI (Android, Windows, Linux) using thin native platform adapters (`Kotlin` on Android, `C++` on Windows/Linux). Decisions live in Go or Dart, never in platform glue.

## Building from Source

Prerequisites: **Go 1.25+** (toolchain managed by `go.mod`), **Flutter 3.47+**, a C compiler (`gcc`/`clang` on Linux, `llvm-mingw` + Visual Studio C++ on Windows, Android NDK `30.0.16248370` for Android).

```bash
# Run Go tests (production and fault-injection/diag builds)
go test ./...
go test -tags diag ./...

# Build the C shared library and run the C-ABI smoke test (Linux)
bash scripts/build-lib.sh --smoke
bash scripts/stage-app-native.sh

# Analyze and test the Flutter app
cd app
flutter pub get
flutter analyze
flutter test
```

On Windows PowerShell, use `scripts\build-lib.ps1`, `scripts\stage-app-native.ps1`, `scripts\package-windows.ps1`, and `scripts\package-android.ps1`.

## Documentation & Governance

- Immutable vision & non-negotiable principles: [VISION.md](VISION.md)
- AI assistant rules (single source of truth): [AGENTS.md](AGENTS.md)
- Technical specification & requirements: [docs/medxfer-bible-technique-v8.md](docs/medxfer-bible-technique-v8.md) *(FR)*
- Cryptographic review dossier (Gate G4): [docs/medxfer-g4-dossier-revue.md](docs/medxfer-g4-dossier-revue.md) *(FR)*
- Security policy & vulnerability reporting: [SECURITY.md](SECURITY.md)
- Contributing guidelines: [CONTRIBUTING.md](CONTRIBUTING.md)
- Changelog: [CHANGELOG.md](CHANGELOG.md)

## License

Licensed under the [Apache License, Version 2.0](LICENSE). All bundled dependencies are free and open-source software (visible inside the app under **Settings → About → Open-source licenses**).
