# Contributing to medXfer

> Issues, discussions, and pull requests are welcome in **English or French**.  
> *Les issues, discussions et pull requests sont les bienvenues en **anglais comme en français**.*

Thank you for helping improve **medXfer**!

---

## Before You Start

1. **Read the project vision first** ([VISION.md](VISION.md)) — medXfer is strictly local-only, serverless, zero-telemetry, 100 % free/open-source, and security-first. Proposals contradicting `VISION.md` will be declined.
2. **Issue first for features & large changes**: open or join an issue to align on scope **before** writing a feature or refactor PR (small bug fixes and typos can go straight to a PR). Check existing issues and PRs so efforts do not overlap.
3. **Read the architecture rules** (see [AGENTS.md](AGENTS.md) and [docs/medxfer-bible-technique-v8.md](docs/medxfer-bible-technique-v8.md)):
   - **R1**: Each layer only depends on the interface of the layer below.
   - **R2**: Security never depends on an optimization, and no optimization weakens security.
   - **R3**: Optional modules (Web Share, `diag`) can be removed without changing the core.
   - **R4**: Unproven thresholds are parameters, not hardcoded constants.
   - **R5**: Every pull request ships working, self-tested behavior.
4. **Sensitive areas**:
   - `pkg/pake` is **frozen until Gate G4** (external cryptographic audit). Open an issue before proposing changes there.
   - Never add a new Go, Dart, or Gradle dependency without prior discussion in an issue (all dependencies must be free and open-source).
   - Never log or emit secrets (PINs, tokens, private keys, `ekm`, hotspot passwords).
   - Never delete or overwrite a user-owned file (`STO-09`–`STO-14`).

---

## Development Workflow

1. **One topic = one branch = one PR** (`feat/...`, `fix/...`, `docs/...`, `test/...`, `ci/...`).
2. **Keep PRs small**: aim for **under 600 changed lines** excluding tests and golden files (`bash scripts/pr-size.sh origin/main`).
3. **Test-first bug fixes**: include a test that fails before your fix and passes after.
4. **Performance changes**: measure before and after on real hardware and archive results in `bench-results/`.
5. **App strings**: any user-facing Flutter text must be added to **both** `app/lib/l10n/app_en.arb` and `app/lib/l10n/app_fr.arb`.
6. **Changelog**: for user-visible changes, add a concise bullet under `## [Unreleased]` in [CHANGELOG.md](CHANGELOG.md) (human-readable, not raw commit messages).
7. **Code style**: English identifiers, concise comments explaining *why* (not git history), LF line endings enforced by `.gitattributes`.

---

## AI-Assisted Contributions

Using AI tools (Claude, Gemini, Codex, etc.) is welcome when used responsibly:
- **Disclose AI assistance** in the PR checklist (and keep commits free of private session/conversation URLs).
- **Read [AGENTS.md](AGENTS.md) and [VISION.md](VISION.md)** before generating code — AI rules live in `AGENTS.md` as the single source of truth.
- **You own every line**: the contributor opening the PR is responsible for reviewing, understanding, and testing all generated code locally. Unreviewed, untested, oversized (> 600 non-test lines), or off-vision AI PRs may be closed promptly.

---

## Running Checks Locally

### Go core
```bash
gofmt -l .                              # must be empty
go build ./...
go vet ./... && go vet -tags diag ./...
go test ./...
go test -tags diag ./...
GOARCH=386 CGO_ENABLED=0 go test ./...  # 32-bit compatibility (armeabi-v7a)
```

### Flutter app
```bash
# Build & stage the Go C library first if Go code changed:
bash scripts/build-lib.sh --smoke && bash scripts/stage-app-native.sh   # Linux
# Windows: scripts\build-lib.ps1 -Targets windows && scripts\stage-app-native.ps1

cd app
flutter pub get
flutter analyze
flutter test
```

---

## En français (résumé)

- Lis d'abord [VISION.md](VISION.md) : toute proposition contraire aux principes (100 % local, sans serveur/télémétrie, libre, sécurité d'abord) est refusée dès l'issue.
- **Issue d'abord** avant toute nouvelle fonctionnalité ou refonte importante.
- Une branche et une PR par sujet (idéalement **moins de 600 lignes hors tests**), en remplissant `.github/pull_request_template.md` et en ajoutant une ligne sous `## [Unreleased]` dans [CHANGELOG.md](CHANGELOG.md) si le changement est visible.
- **Contributions assistées par IA** : autorisées si transparentes (indiquées dans la PR), conformes à [AGENTS.md](AGENTS.md), relues et testées par l'auteur ; les PR non testées ou hors vision sont fermées rapidement.
- Toute correction commence par un test qui échoue sur l'ancien code, puis passe sur le nouveau.
- Tout texte de l'interface Flutter s'ajoute dans **les deux fichiers** `app/lib/l10n/app_fr.arb` et `app/lib/l10n/app_en.arb`.
- Ne jamais modifier `pkg/pake` (gelé jusqu'à la revue G4) ni ajouter de dépendance sans discussion préalable dans une issue.
- Signalez toute faille de sécurité en privé via [SECURITY.md](SECURITY.md).
