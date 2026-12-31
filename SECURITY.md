# Security Policy / Politique de sécurité

> Reports in **English or French** are equally welcome. · *Les signalements en **anglais ou en français** sont les bienvenus.*

## Reporting a Vulnerability (Private Disclosure)

**Please do not open a public GitHub issue for security vulnerabilities.**

Use **GitHub Private Vulnerability Reporting** (*Security → Advisories → Report a vulnerability*) on this repository:
- https://github.com/Medboy224/medXfer/security/advisories/new

Please include:
- A clear description of the issue and the affected component (`pkg/securechan`, `pkg/pairing`, `pkg/pake`, `pkg/store`, `pkg/webshare`, Android/Windows/Linux app, etc.).
- Steps to reproduce, proof of concept, or failing test if available.
- Version/commit and operating system(s) involved.

We aim to acknowledge reports within **72 hours** and coordinate a fix and disclosure timeline with you.

---

## Supported Versions

| Version | Supported |
|---|---|
| `0.9.x-beta` (`main`) | Yes (active pre-release) |
| `< 0.9.0` | No (internal development builds) |

---

## Cryptographic Audit Status (Gate G4)

medXfer `0.9.0-beta` is a **pre-release**:

- **Transport**: Mutual TLS 1.3 (`crypto/tls`, ECDSA P-256 device identity, SHA-256 fingerprint pinning, session tickets disabled).
- **PIN & Bluetooth pairing (pending external review — Gate G4)**: Uses **CPace (`CPACE-RISTR255-SHA512`, `draft-irtf-cfrg-cpace-21`)** bound to the TLS channel (`RFC 8446` EKM) or BLE session key, verified against the draft test vectors. `pkg/pake` is frozen pending an independent external cryptographic review before `v1.0.0`.
- **Public review dossier**: [docs/medxfer-g4-dossier-revue.md](docs/medxfer-g4-dossier-revue.md) *(French; English translation available upon reviewer selection)*.
- **Strongest pairing method**: Until Gate G4 is closed, **QR code pairing** (128-bit secret + pinned fingerprint) does not rely on PAKE and is recommended for the highest security.

---

## Security Scope

In scope:
- Cryptography, TLS 1.3 pinning, pairing, PIN rate limits, BLE key exchange (`pkg/securechan`, `pkg/pairing`, `pkg/pake`, `pkg/identity`).
- Path traversal, symlink escape, or user file overwrite/deletion (`pkg/engine/safepath.go`, `pkg/store`, `pkg/transfer`, `pkg/webshare`).
- Secret leakage into logs, diagnostic bundles, or UI events (PINs, tokens, private keys, `ekm`, hotspot passwords).
- Web Share authentication, session TTL, and quota enforcement (`pkg/webshare`).

Out of scope:
- Physical compromise of an unlocked device.
- An attacker who already knows the 6-digit PIN during an active PIN pairing window (inherent to any PAKE).

---

## Résumé en français

**Ne publiez jamais une faille de sécurité dans une issue publique.** Signalez-la de manière privée via [GitHub Security Advisories](https://github.com/Medboy224/medXfer/security/advisories/new) (en français ou en anglais). Accusé de réception visé sous **72 h**.

La version `0.9.0-beta` est une pré-version en attente de revue cryptographique externe (**Gate G4**, dossier public dans [docs/medxfer-g4-dossier-revue.md](docs/medxfer-g4-dossier-revue.md)). Pour l'appairage le plus sûr, privilégiez le **QR code**.
