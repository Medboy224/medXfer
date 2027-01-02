# medXfer

> 🇫🇷 **Français** · 🇬🇧 [Read in English](README.md)

**Transfert de fichiers local, chiffré et sans serveur** pour **Android, Windows, Linux et la ligne de commande (`xfer`)**.

medXfer transfère des fichiers et des dossiers complets directement entre appareils proches en Wi-Fi, point d'accès local ou câble Ethernet — **sans cloud, sans compte, sans télémétrie**, avec des lecteurs intégrés.

> **Avertissement bêta (`0.9.0-beta` — Gate G4) :** l'appairage par PIN et Bluetooth utilise CPace (`draft-irtf-cfrg-cpace-21`), vérifié contre les vecteurs de test du brouillon, en attente d'une revue cryptographique externe indépendante ([dossier de revue](docs/medxfer-g4-dossier-revue.md)). Pour l'appairage le plus sûr, utilisez le **QR code**.

---

## Fonctionnalités

- **Chiffré par défaut** : TLS 1.3 mutuel (identités ECDSA P-256 par appareil, empreintes SHA-256 épinglées, sans tickets de session) et vérification SHA-256 par bloc.
- **Appairage souple** : QR code, PIN à 6 chiffres (CPace lié au canal TLS), découverte Bluetooth LE avec bascule Wi-Fi 5 GHz, et confiance mutuelle optionnelle (sessions éphémères par défaut).
- **Web Share** : partagez des fichiers — ou l'APK de medXfer lui-même — en HTTPS temporaire (QR + PIN) avec n'importe quel appareil équipé d'un navigateur.
- **Stockage sûr et reprenable** : confinement `os.Root`, fichiers temporaires `.part` avec journal de reprise (`MXST`), pause automatique si le disque est plein, et rangement automatique en catégories fixes (`Images/`, `Videos/`, `Audio/`, `Apps/`, `Documents/`, `Folders/`, `Other/`) sans jamais écraser un fichier existant.
- **Explorateur et lecteurs intégrés** : parcourez applications, photos, vidéos, musiques et fichiers ; ouvrez images, PDF, vidéos et écoutez l'audio en arrière-plan sans quitter medXfer.
- **Ligne de commande (`xfer`)** : `send`, `recv`, `pair`, `node`, `share`, `bench`, `report` et `bundle` pour Termux et les machines sans écran.

## Plateformes prises en charge

| Plateforme | Prérequis | Distribution |
|---|---|---|
| **Android** (`com.exansial.medxfer`) | Android 11+ (`arm64-v8a` et `armeabi-v7a` 32 bits) | APK universel et split sur GitHub Releases (Google Play prévu) |
| **Windows** | Windows 10/11 (x64) | Installateur Inno Setup (pare-feu + *Envoyer vers*) et `.zip` portable |
| **Linux** | x64, glibc ≥ 2,34 (Ubuntu 22.04+, Debian 12+, Zorin 17+) | Paquet `.deb` et `.tar.gz` portable |
| **CLI (`xfer`)** | Go 1.25+ (Linux, Windows, macOS, Termux) | Compilation depuis les sources |

*Les applications macOS et iOS sont prévues après la `v1.0.0` (jalon J9).*

## Installation

Téléchargez la dernière version depuis [GitHub Releases](https://github.com/Medboy224/medXfer/releases) et vérifiez les empreintes SHA-256 publiées.

- **Installation de l'application et pare-feu Windows** : [docs/guide-utilisation-app.md](docs/guide-utilisation-app.md)
- **Guide de la ligne de commande (`xfer`)** : [docs/guide-utilisation-cli.md](docs/guide-utilisation-cli.md)
- **Signature Android et bascule Play App Signing (`pepk.jar`)** : [docs/publication-android.md](docs/publication-android.md)

## Architecture

- **Cœur en Go (`pkg/`, `cmd/`)** : réseau, TLS 1.3, PAKE/appairage, découverte, moteur de transfert, stockage sûr, Web Share et bancs d'essai — compilé en bibliothèque C partagée (`cmd/libmedxfer`) chargée via `dart:ffi`.
- **Application Flutter (`app/`)** : interface multiplateforme (Android, Windows, Linux) appuyée sur de fins adaptateurs natifs (`Kotlin` sur Android, `C++` sur Windows/Linux). Toute décision vit dans le Go ou le Dart.

## Compiler depuis les sources

Prérequis : **Go 1.25+** (version gérée par `go.mod`), **Flutter 3.47+**, un compilateur C (`gcc`/`clang` sur Linux, `llvm-mingw` + Visual Studio C++ sur Windows, Android NDK `30.0.16248370` pour Android).

```bash
# Tests Go (production et injection de fautes / diag)
go test ./...
go test -tags diag ./...

# Compiler la bibliothèque C et lancer le test smoke C-ABI (Linux)
bash scripts/build-lib.sh --smoke
bash scripts/stage-app-native.sh

# Analyser et tester l'application Flutter
cd app
flutter pub get
flutter analyze
flutter test
```

Sous Windows (PowerShell), utilisez `scripts\build-lib.ps1`, `scripts\stage-app-native.ps1`, `scripts\package-windows.ps1` et `scripts\package-android.ps1`.

## Documentation et gouvernance

- Vision immuable et principes non négociables : [VISION.md](VISION.md)
- Règles pour les assistants IA (source unique) : [AGENTS.md](AGENTS.md)
- Spécification technique et exigences : [docs/medxfer-bible-technique-v8.md](docs/medxfer-bible-technique-v8.md)
- Dossier de revue cryptographique (Gate G4) : [docs/medxfer-g4-dossier-revue.md](docs/medxfer-g4-dossier-revue.md)
- Politique de sécurité et signalement de failles : [SECURITY.md](SECURITY.md)
- Guide de contribution : [CONTRIBUTING.md](CONTRIBUTING.md)
- Journal des versions : [CHANGELOG.md](CHANGELOG.md)

## Licence

Distribué sous licence [Apache 2.0](LICENSE). L'ensemble des dépendances embarquées sont des logiciels libres (consultables dans l'application sous **Réglages → À propos → Licences open source**).
