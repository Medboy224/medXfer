# Vision & Non-Negotiable Principles / Vision et principes non négociables

> 🇬🇧 **English** · 🇫🇷 *Résumé complet en français ci-dessous.*

This document defines **what medXfer is and will never become**. Every human contributor and every AI assistant (Claude, Gemini, Codex, or any future tool) MUST check proposals against these principles before writing code. **Any idea or pull request that contradicts a principle below is declined at the issue stage**, regardless of code quality.

---

## 1. What medXfer Is

**medXfer** is a fast, encrypted, serverless local file-transfer tool for Android, Windows, Linux, and CLI (`xfer`) — built to feel instant, private, and dependable on any local network.

## 2. Non-Negotiable Principles

1. **100 % local — never cloud, never server, never account.**
   - Transfers travel directly between nearby devices (Wi-Fi, hotspot, Wi-Fi Direct, Ethernet).
   - No central server, no relay, no login, no ads, no analytics, no telemetry, no silent background pings to external services.
2. **Security first (`R2`).**
   - Security never depends on an optimization, and no optimization may weaken security.
   - Secrets (PINs, tokens, private keys, TLS `ekm`, hotspot passphrases, BLE session keys) never appear in logs, UI events, errors, or diagnostic bundles.
   - `pkg/pake` stays frozen until Gate G4 (independent external cryptographic review) is closed.
3. **Never touch user files (`STO-09`–`STO-14`).**
   - medXfer never overwrites or deletes a file it did not create itself, and confines all received writes (`os.Root`, `.part` + `MXST` journal).
4. **100 % free and open-source (Apache 2.0).**
   - No proprietary SDKs or closed binaries are ever bundled. Every dependency is free software, lives behind an interface, and requires explicit maintainer approval before being added.
5. **Speed is measured, not guessed.**
   - Performance work starts and ends with reproducible before/after benchmarks on real hardware (`bench-results/`).
6. **Clean, dense, content-first UI ("Version 4").**
   - medXfer keeps its own visual identity: content first, minimal chrome, accessible controls, bilingual EN/FR, no bloat.
7. **Architecture discipline (`R1`–`R5`).**
   - One layer knows only the interface below it (`R1`); optional modules (`webshare`, `diag`) stay removable (`R3`); unproven limits are parameters (`R4`); every PR ships working, tested behavior (`R5`).
   - Decisions live in Go or Dart where they are unit-tested; native adapters (Kotlin, C++) only execute and report.

## 3. Governance & Final Decision

- The maintainer (`@Medboy224`, Exansial) holds final decision authority on scope, architecture, dependencies, releases, and merges to `main`.
- AI assistants propose, implement, test, and measure — they never change written decisions, bypass gates, merge to `main`, or publish releases without explicit approval.

---

## Résumé en français

**medXfer** est un outil de transfert local chiffré, rapide et sans serveur (Android, Windows, Linux, CLI `xfer`). **Toute proposition (humaine ou IA) qui contredit l'un des principes suivants est refusée dès l'issue :**

1. **100 % local** : jamais de cloud, de serveur relais, de compte, de publicité ni de télémétrie.
2. **Sécurité d'abord (`R2`)** : aucune optimisation ne l'affaiblit ; aucun secret dans les journaux ou événements ; `pkg/pake` gelé jusqu'à la revue externe **Gate G4**.
3. **Zéro perte de données (`STO-09` à `STO-14`)** : medXfer n'écrase et ne supprime jamais un fichier appartenant à l'utilisateur.
4. **100 % logiciel libre (Apache 2.0)** : aucune dépendance propriétaire ; toute nouvelle dépendance demande validation préalable dans une issue.
5. **Vitesse mesurée** : aucune optimisation sans mesure avant/après archivée dans `bench-results/`.
6. **Interface V4 sobre, dense et bilingue (FR/EN)** : le contenu d'abord, sans surcharge.
7. **Discipline d'architecture (`R1`–`R5`)** : les décisions vivent dans le Go ou le Dart (testables) ; le natif (Kotlin, C++) exécute et rapporte sans choisir.

Le mainteneur (`@Medboy224`, Exansial) décide des orientations, dépendances, fusions sur `main` et publications.
