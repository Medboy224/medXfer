# medXfer — Feuille de route d'exécution (prête à coder)

**Statut :** remplace l'*ordre* du §15 de la bible v8. Le *contenu* des phases (ce qui est construit, avec quelles exigences) reste celui de la bible ; ce document fixe **dans quel ordre on le construit**, en lots (« WP ») assez petits pour être faits, testés et fusionnés un par un.
**Références :** [bible v8](medxfer-bible-technique-v8.md) · [plan de la phase 0](medxfer-plan-phase-0.md) · [plan du prototype G2a](medxfer-plan-prototype-g2a.md).
**Conventions :** *Jalon* = `J0` à `J9`. *Phase* = le nom thématique de la bible (0, 0b, 1, 2a…). *Lot* = `WP-<jalon>.<n>`.

---

## 1. Ce qui change par rapport au §15 de la bible, et pourquoi

| # | Changement | Raison |
|---|---|---|
| 1 | **Nouveau jalon J0 « Mise en route »** (CI, état de référence, version de Go) avant tout correctif. | Sans intégration continue ni état de référence, on ne sait pas si une modification casse quelque chose. La CI donne aussi la couverture macOS sans Mac. |
| 2 | **Les phases 1 et 2a sont fusionnées en un seul jalon « Confiance » (J3).** | Un canal à empreintes épinglées est inutilisable tant qu'aucun appairage n'enregistre ces empreintes. Les séparer obligerait à écrire deux fois un mécanisme provisoire. |
| 3 | **Le port unique et `DATA_JOIN` (`CHAN-01`, `CHAN-06`) passent de la phase 1 à la phase 3 (J4a).** En J3, les connexions de données gardent un port par transfert mais passent en **TLS mutuel à empreinte épinglée**, et le cœur refuse toute connexion de données dont l'empreinte n'est pas celle du pair du transfert. | Le port unique oblige à changer l'API du moteur (`Sender` n'écoute plus lui-même). C'est un gros changement de structure, indépendant du chiffrement. Le chiffrement et l'authentification des données (fautes 1 et 3) sont obtenus tout de suite sans lui. |
| 4 | **L'appairage par PIN (phase 2b) passe après le transfert v1.** | Le QR suffit pour livrer un cœur sûr. Le PIN dépend de la gate G1 (choix du PAKE) et d'une revue externe ; son délai ne doit pas bloquer l'intégrité et la durabilité (J4), plus utiles à l'utilisateur. La veille sur G1 démarre en parallèle dès J3. |
| 5 | **L'outillage de base (0b) vient juste après la phase 0**, avant « Confiance ». | `testkit` et `xfer ctl` raccourcissent tous les tests des jalons suivants. |
| 6 | **Le prototype G2a est une piste parallèle à créneau fixe** (après J1), pas un travail intercalé chaque jour. | Un prototype à plafond de 8 jours perd son sens s'il est découpé en heures éparses. |
| 7 | **La phase 3 est coupée en deux** : J4a (protocole) et J4b (stockage). | C'est le plus gros chantier. Chaque moitié est livrable seule. |
| 8 | **La phase 4a est coupée en deux** : J6a (API du cœur en-processus, mDNS) et J6b (application Flutter MVP). | Le cœur peut être prêt et testé en ligne de commande avant qu'une interface existe. |
| 9 | **Les détails des jalons lointains ne sont pas écrits maintenant.** Le plan détaillé d'un jalon est produit à son entrée. | Un plan détaillé de J6 écrit aujourd'hui serait périmé après J3 (le vocabulaire des messages aura changé). |

### 1.1 Correspondance anciennes phases → jalons
| Ancienne phase | Jalon |
|---|---|
| (nouveau) | **J0** Mise en route |
| 0 | **J1** Sécurité immédiate |
| 0b | **J2** Outils de base |
| (prototype G2a) | **P** Piste parallèle |
| 1 + 2a | **J3** Confiance |
| 3 | **J4a** Protocole + **J4b** Stockage |
| 2b | **J5** Appairage par PIN |
| 4a | **J6a** Cœur en-processus + mDNS · **J6b** Application MVP |
| 5 | **J7** Web Share v2 |
| 6 | **J8** Refonte, lecteurs, mesure, optimisation, bêta publique |
| 4b | **J9** macOS et iOS (dépend de la gate G8) |

### 1.2 Graphe de dépendances
```
J0 ─▶ J1 ─▶ J2 ─▶ J3 ─▶ J4a ─▶ J4b ─┬─▶ J5 ─┐
       │            │                │       ├─▶ J8 ─▶ (v1 Windows/Linux/Android)
       └─▶ P (G2a) ─┴───────────────▶ J6a ─▶ J6b ─▶ J7 ─┘
                                      J9 (macOS/iOS) : après G8, en parallèle de J8
Veille G1 (PAKE) : démarre pendant J3, alimente J5
```

---

## 2. Pistes de travail

| Piste | Contenu | Jalons |
|---|---|---|
| **C — Cœur** | Sécurité, protocole, stockage. C'est le chemin critique. | J1, J3, J4, J5 |
| **O — Outils** | CI, diagnostics, tests, benchmarks. | J0, J2, puis en continu |
| **P — Plateformes** | Prototype G2a, puis application Flutter, mDNS, empaquetage. | P, J6, J9 |
| **V — Veille** | Choix du PAKE (G1), plan de revue externe (G4), contraintes Android/iOS. | Lecture et décisions écrites, pas de code |

Une personne seule suit l'ordre des jalons ; la piste P n'intervient que dans son créneau (§3, P). Avec une deuxième personne : C pour l'une, O et P pour l'autre à partir de J2.

---

## 3. Les jalons

Les durées sont des **ordres de grandeur pour une personne à temps plein qui connaît le code** ; elles sont à réestimer à la fin de J1 d'après la vitesse réelle. Hypothèse : une semaine = 5 jours.

### J0 — Mise en route · 1 à 1,5 jour
**Objectif :** un dépôt où chaque changement est compilé, vérifié et testé sur trois systèmes, avec un état de référence connu.

| Lot | Tâche | Détail |
|---|---|---|
| WP-0.1 | Branche et version de Go | `git checkout -b chore/j0-setup` ; `go.mod` passe à `go 1.24` ; `go mod tidy`. **Constat :** `go.mod` déclare `gorilla/websocket` en `// indirect` alors que `pkg/api` l'importe directement ; `go mod tidy` corrige cela. |
| WP-0.2 | Isoler le test matériel | Déplacer `TestHotspotWebSocketCommands` dans `pkg/api/hotspot_hw_test.go` avec l'étiquette `//go:build windows && hardware`. Ce test démarre un vrai Wi-Fi Direct sous Windows et ne peut pas réussir ailleurs (le contrôleur non-Windows renvoie « Windows-only »). |
| WP-0.3 | Intégration continue | Fichier `.github/workflows/ci.yml` (ci-dessous). |
| WP-0.4 | État de référence | Lancer la CI et `go test` en local ; noter chaque échec préexistant dans une issue ; ne rien « corriger en passant ». |
| WP-0.5 | Documents dans le dépôt | Créer `docs/` ; y placer la bible v8, les trois plans et ce document ; déplacer la v7 dans `docs/archive/`. Le `README.md` reste vide (volontaire). |
| WP-0.6 | Suivi | Créer les jalons GitHub `J0` à `J9` et une issue par lot du jalon courant (modèle de titre : `[J1][WP-1.2] SafeRelPath et fin des suppressions`). |

**Workflow de CI à coller dans `.github/workflows/ci.yml`** (versions des actions à vérifier au moment de la mise en place) :
```yaml
name: ci
on:
  push:
    branches: [main]
  pull_request:

jobs:
  test:
    strategy:
      fail-fast: false
      matrix:
        os: [ubuntu-latest, windows-latest, macos-latest]
    runs-on: ${{ matrix.os }}
    # Temporaire : le temps de connaître l'état de référence sur Windows et macOS.
    # À supprimer à la fin de WP-0.4 quand les trois systèmes sont verts.
    continue-on-error: ${{ matrix.os != 'ubuntu-latest' }}
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-go@v5
        with:
          go-version-file: go.mod
      - run: go build ./...
      - run: go vet ./...
      - run: go test ./pkg/...
      - if: matrix.os == 'ubuntu-latest'
        run: go test -race ./pkg/...
```
**Critère de sortie :** la CI s'exécute sur les trois systèmes ; la liste des échecs préexistants est publiée ; `docs/` est en place.

---

### J1 — Sécurité immédiate (ancienne phase 0) · ≈ 5,5 jours
Le détail complet de chaque tâche est dans [medxfer-plan-phase-0.md](medxfer-plan-phase-0.md). Ordre d'exécution :

| Lot | PR | Contenu | Taille |
|---|---|---|---|
| WP-1.1 | PR 0 | **`/status` refusé hors loopback** (faille 9). À faire dès que la CI est verte, le jour même. | S |
| WP-1.2 | PR 2 | Tâche C : `SafeRelPath`, fin des suppressions par un pair. | M |
| WP-1.3 | PR 3 | Tâche D : `fsync` avant la progression, fenêtre bornée (tas-minimum), métadonnées validées, taille de chunk bornée. | L |
| WP-1.4 | PR 4 | Tâche B : PIN en `crypto/rand`, plus de secret dans les journaux, comparaisons en temps constant, en-têtes. | S |
| WP-1.5 | PR 5 | Tâche A : jeton, `Origin`, `Host`, tableau de bord, migration des 23 connexions de test. | L |

(La « PR 1 » du plan de la phase 0 — version de Go, étiquette `hardware`, état de référence — est absorbée par J0.)
**Critère de sortie :** tous les tests du §14.1 de la bible qui concernent ces tâches sont verts ; les trois `curl` du plan sont conformes depuis un autre appareil ; la CI est verte sur les trois systèmes.

---

### J2 — Outils de base (ancienne phase 0b) · ≈ 4 à 5 jours
**Objectif :** pouvoir écrire, lire et rejouer des scénarios sans écrire de code d'interface.
Les lots sont indépendants entre eux sauf mention.

| Lot | Contenu | Remarques |
|---|---|---|
| WP-2.1 | `pkg/diag` : déplacer `TransferSessionTracker` et le rapport depuis `pkg/api/telemetry.go` (`DEV-01`) | Alias de types dans `pkg/api` pour ne rien casser ; les tests suivent. |
| WP-2.2 | Rapport JSON versionné et `xfer report show` / `compare` (`DEV-05`, `DEV-06`) | Ne contient ni noms de fichiers ni IP par défaut. |
| WP-2.3 | `pkg/testkit` v0 : `NewPair`, `WaitEvent`, `AssertTreesEqual`, bâtis sur le WebSocket durci de J1 (`DEV-15`) | Remplace les aides de test de J1 ; sera ré-implémenté en appels directs en J6a sans changer les tests. |
| WP-2.4 | `xfer ctl` v0 : démarre un daemon intégré sur un port aléatoire avec jeton et relaie en NDJSON (`DEV-16`) | Version directe (sans WebSocket) en J6a. |
| WP-2.5 | `faultconn` et `faultfs` sous l'étiquette `diag` (`DEV-10`) | Servira aux tests de chaos de J4. |
| WP-2.6 | `xfer bench disk` et `xfer bench net` (`DEV-07`, version de base) | Le réseau n'est pas encore chiffré : la marche R2 viendra avec J3. |
| WP-2.7 | `xfer bundle` et tampon de journaux avec masquage (`DEV-11`) + test « aucun secret dans les journaux » | |
| WP-2.8 | `xfer dev-ui` : étiquette `devui`, absent des binaires publiés (`DEV-19`) + test de CI qui le vérifie | |

**Critère de sortie :** `go test ./...` passe sans aucun ancien assistant de test WebSocket dupliqué ; un scénario NDJSON enregistré se rejoue avec `xfer ctl` ; la CI vérifie l'absence de `faultconn`, `pprof` et `devui` dans le binaire de production.

---

### P — Prototype G2a (piste parallèle) · 5 à 8 jours, créneau fixe après J1
Détail complet dans [medxfer-plan-prototype-g2a.md](medxfer-plan-prototype-g2a.md). **Créneau :** juste après J1, avant J3, en une seule séquence. Raison : son résultat conditionne J6, pas J3 ; mais il vaut mieux le connaître avant d'écrire l'API du cœur. **L'étape S0 (installation des outils) peut se faire pendant les attentes de la CI de J0 et J1.**
**Critère de sortie :** rapport `g2a-report.md` ; gate G2a fermée ou plan B décidé.
**Résultat (11/10/2026) :** gate G2a fermée, `c-shared` + `dart:ffi` sur Windows, Linux et Android, événements lus par un isolat de fond ; réserves et changements pour J6a dans [g2a-report.md](g2a-report.md).

---

### J3 — Confiance (anciennes phases 1 et 2a) · ≈ 10 à 14 jours
**Objectif :** plus aucun octet en clair, plus de connexion sans identité vérifiée, appairage par QR. Bible : chapitres 4, 6.1 et 7.

| Lot | Contenu | Exigences |
|---|---|---|
| WP-3.1 | `pkg/identity` : clé P-256 persistante, certificat, empreinte (SPKI), magasin de confiance en écriture atomique | `ID-01` à `ID-06` |
| WP-3.2 | `pkg/securechan` : configuration TLS 1.3 + mTLS, `VerifyConnection` à épinglage, ALPN `medxfer/1`, tickets désactivés, états `UNAUTH`/`AUTH`. **Suppression** de `UpgradeToTLSIfClientHello` et du repli de `DialTLSPeer`. | `CHAN-02` à `CHAN-05`, `CHAN-07` |
| WP-3.3 | **Confiance provisoire en ligne de commande** : à la première connexion, afficher l'empreinte courte du pair et demander confirmation (comme SSH, jamais silencieux) ; refuser tout changement d'empreinte d'un appareil connu. Disparaît du chemin normal avec WP-3.5. | `ID-05` |
| WP-3.4 | **Données en TLS mutuel épinglé**, ports par transfert conservés : `Sender` et `Receiver` reçoivent le listener / le dialer sécurisé ; le listener de données refuse toute connexion dont l'empreinte n'est pas celle du pair du transfert. | Objectif de `CHAN-06` sans `DATA_JOIN` |
| WP-3.5 | Appairage QR (P1) : secret 128 bits à usage unique, URI `medxfer://v1/pair?...`, TTL 120 s, commandes `xfer pair --show` et `xfer pair <uri>` | `PAIR-08`, §6.1 |
| WP-3.6 | Retrait de l'ancien code d'appairage `XXX-YYY` du chemin d'authentification ; limites de connexions non authentifiées | `LIM-01` à `LIM-03` |
| WP-3.7 | Tests de sécurité : repli interdit, MITM par proxy, connexion de données non autorisée, changement d'empreinte | §14.1 |

**Veille G1 pendant J3 (2 à 3 jours cumulés, sans code de production) :** comparer SPAKE2 (RFC 9382), CPace et `schollz/pake` d'après les critères de la gate ; écrire la décision recommandée.
**Critère de sortie :** une capture réseau d'un transfert complet ne montre aucun contenu lisible ; les tests MITM et de repli passent ; deux appareils s'appairent par QR puis transfèrent.
**Résultat (11/10/2026) :** jalon terminé, les cinq critères du plan sont remplis (PR #51 à #64) : plus rien en clair, y compris dans la découverte (#64) ; trois façons d'être admis (appareil de confiance, QR, comparaison des empreintes) ; le code `XXX-YYY` ne fait plus que localiser. Réserves et suites dans [j3-report.md](j3-report.md).

---

### J4a — Protocole de transfert v1 · ≈ 6 à 9 jours
Bible chapitre 8. **Décision G6 (SHA-256 ou BLAKE3) prise en tête de jalon**, par un petit benchmark de hachage sur le téléphone : **SHA-256 retenu** (11/10/2026). Plan détaillé : [medxfer-plan-j4a.md](medxfer-plan-j4a.md).

| Lot | Contenu |
|---|---|
| WP-4.1 | Trames bornées pour le contrôle (`CONTROL`, JSON ≤ 1 Mio) et messages typés (`pkg/protocol`) ; suppression du CRC32 |
| WP-4.2 | Écouteur unique par appareil et `DATA_JOIN` : **`Sender` ne crée plus de listener** ; fin des ports par transfert. C'est le lot qui change l'API du moteur. |
| WP-4.3 | Offre unique pour un fichier, un lot ou un dossier ; acceptation ; ordonnancement piloté par le receveur |
| WP-4.4 | SHA-256 par chunk ; `digest` de fin ; détection de modification de la source |
| WP-4.5 | Mesures par étape dans `pkg/diag` ; offre de type `bench` ; échelle R1 à R4 (`DEV-03`, `DEV-04`, `DEV-07`, `DEV-08`) |

### J4b — Stockage v1 · ≈ 6 à 9 jours
Bible chapitre 9.

| Lot | Contenu |
|---|---|
| WP-4.6 | `.part`, journal de 40 octets par chunk, commit groupé, reprise après coupure, finalisation et renommage |
| WP-4.7 | Dossier racine par transfert, collisions au niveau racine, doublons à la casse près, adoption de `os.Root` |
| WP-4.8 | Disque plein : pause propre, fichiers conservés (`STO-07`) |
| WP-4.9 | Échelle R5 et R6, `bench matrix`, choix des valeurs par défaut (flux, chunk) |
| WP-4.10 | Chaos : 1 000 itérations d'arrêt brutal / coupure / disque plein ; fuzzing de l'analyseur de trames, du journal et de `SafeRelPath` |
| WP-4.11 | Décision sur `StreamTar` d'après le benchmark de 100 000 petits fichiers (gardé ou retiré) |

**Critère de sortie de J4 :** le test de chaos passe ; un transfert complet est mesuré sur l'échelle de benchmark ; la gate G6 est fermée.

**Résultat (13/10/2026) :** J4 est terminé.
- **J4a** (PR #67 à #83) : protocole v1, un port, SHA-256 par chunk, digest, mesures par étape.
- **J4b** (PR #84 à #96) : `.part` et journal, dossier racine par transfert, disque plein, valeurs par défaut mesurées (4 × 2 Mio), petits fichiers rendus durables par lots.
- Le chaos de 1 000 itérations passe sous Windows et sous Linux, R1 à R6 sont mesurés entre le PC et le téléphone, et G6 est fermée.
- Réserves et suites dans [j4a-report.md](j4a-report.md) et [j4b-report.md](j4b-report.md).

---

### J5 — Appairage par PIN · ≈ 5 à 8 jours (+ revue externe à planifier)
Bible §6.2. Dépend de la gate G1. Lots : `Pairer.ByPIN` derrière l'interface, liaison au canal (`ekm`), confirmation de clé, 3 essais, vecteurs de test de la spécification, tests MITM sur l'appairage. **Critère de sortie :** appairage par PIN réussi ; revue cryptographique des chapitres 6 et 7 contractualisée ou datée (gate G4).

**Résultat (14/10/2026) :** J5 est terminé sur le plan technique (PR #98 à #111).
- G1 fermée : CPace `CPACE-RISTR255-SHA512` dans `pkg/pake`, vérifié contre le brouillon 21 et contre une autre implémentation.
- PIN lié à la session TLS : 3 essais, PIN factice, arrêt après 2 séries.
- Appairage et envoi ponctuel par PIN réussis entre le PC et le téléphone, dans les deux sens.
- **Reste la gate G4** (revue externe contractualisée ou datée), qui conditionne la publication ; dossier prêt.
- Détail dans [j5-report.md](j5-report.md).

### J6a — Cœur en-processus et découverte · ≈ 7 à 10 jours
Remplacer `*websocket.Conn` par une interface de réponse dans les gestionnaires ; `pkg/core` avec les 4 fonctions ; `xfer ctl` et `testkit` en appels directs ; bibliothèque `c-shared` issue du prototype ; mDNS (Go ou plateforme, selon le prototype) avec balise UDP de repli ; adaptation au réseau Android (`set_network_info` si G2A-09 l'exige). **Critère de sortie :** tous les tests passent par l'API en-processus ; le daemon et son WebSocket ne servent plus qu'à `devui`.

**Résultat (15/10/2026) :** J6a est terminé (PR #114 à #130).
- `pkg/core` : medXfer en-processus, sans socket de contrôle.
- La bibliothèque `c-shared` (5 fonctions) est vérifiée à travers la vraie frontière C sous Windows, Android et Linux.
- Tous les tests passent en-processus.
- Découverte mDNS sur demande, avec repli en diffusion et `set_network_info`.
- Le daemon n'existe plus qu'avec `devui`.
- Essai réel PC ↔ téléphone ↔ Zorin : 40 transferts de 64 Mo ; la mémoire du téléphone plafonne vers 50 à 67 Mo.
- Détail dans [j6a-report.md](j6a-report.md).

### Lot « Modèle de confiance » (avant J6b) · ≈ 4 à 6 jours
Ajouté le 18/10/2026 (#143). Premier contact par PIN ou QR seulement : la question de confiance (comparaison d'empreintes) disparaît. Sessions éphémères par défaut. Confiance bilatérale, vérifiée à chaque connexion. Schéma du cœur v2. **Critère de sortie :** aucun appareil inconnu admis sans PIN ni QR ; rien d'écrit dans `trusted.json` sans le oui des deux ; une entrée d'un seul côté ne donne aucun privilège. Plan : [medxfer-plan-confiance.md](medxfer-plan-confiance.md).

**Résultat (18/10/2026) :** le lot est terminé (PR #144 à #148, et celle du rapport). La question de confiance n'existe plus ; sessions éphémères ; confiance mutuelle vérifiée à chaque connexion ; schéma du cœur v2. Neuf essais réels entre le téléphone, Zorin et le PC Windows. Détail dans [report-confiance.md](report-confiance.md).

### Lot « Noms des appareils de confiance » (avant J6b) · ≈ 2 à 3 jours
Ajouté le 18/10/2026 (#150). Dans les scans, un appareil de confiance mutuelle apparaît sous son nom, reconnu par une étiquette tournante (HMAC d'une clé échangée à l'établissement de la confiance) et non plus par son adresse ; le nom ne circule jamais en clair. Vrais noms d'appareils (`xfer name`, modèle du téléphone sous Android), `xfer trust rename`. Plan : [medxfer-plan-noms.md](medxfer-plan-noms.md).

**Résultat (19/10/2026) :** le lot est terminé (PR #151 à #154, et celle du rapport). Les scans affichent « Nom (trusted) » pour un appareil de confiance mutuelle, reconnu par une étiquette tournante ; un oubli d'un seul côté coupe la reconnaissance des deux côtés. Noms d'appareils réels, plus de « localhost ». Essais réels PC Windows ↔ téléphone ↔ Zorin. Détail dans [report-noms.md](report-noms.md).

### Lot « Audit » (avant J6b) · ≈ 2 à 3 jours
Ajouté le 19/10/2026 (#156) après l'audit externe du 18 octobre. Retrait du point d'accès du cœur (la plateforme s'en charge ; schéma v3), corrections du canal sécurisé, de l'appairage, du cœur, de la frontière C et du moteur, chaque point vérifié par un test. Les constats sur Web Share deviennent des critères de sortie de J7 (#157). Plan : [medxfer-plan-audit.md](medxfer-plan-audit.md).

**Résultat (19/10/2026) :** le lot est terminé (PR #158 à #162, et celle du rapport). Les deux failles critiques ont disparu avec le point d'accès ; 47 constats corrigés, dont 45 par un test qui échouait avant (2 corrections préventives) ; 9 reportés à J6b, J7, J8 ou G4 ; un test instable trouvé et rendu déterministe (#161). Détail dans [report-audit.md](report-audit.md).

### J6b — Application Flutter MVP · ≈ 8 à 12 jours
Écrans : liste des appareils, appairage par QR (caméra) et par PIN, envoi (choix de fichiers/dossiers), réception (acceptation avec taille et expéditeur), progression, historique minimal, panneau développeur (`DEV-13`). Android : service de premier plan, destination des fichiers (décision issue de G2A-10), dossier de réception au choix de l'utilisateur (WP-B.10, ajouté le 25 octobre), évaluation du point d'accès `LocalOnlyHotspot` quand aucun réseau n'est disponible (`DISC-12`). Windows, Linux : empaquetage. **Critère de sortie :** les gates G2a et G7 évaluées ; scénario complet Android ↔ Windows/Linux au Wi-Fi réel. Plan : [medxfer-plan-j6b.md](medxfer-plan-j6b.md).

### J6c — Point d'accès à 5 GHz (sonde), point d'accès du PC, QR de bout en bout · ≈ 4 à 6 jours
Ajouté le 25 octobre (décision J17 du plan J6b). Le point d'accès de `LocalOnlyHotspot` reste sur la bande choisie par Android : 2,4 GHz sur le téléphone d'essai (sonde WP-B.7), loin de l'objectif de vitesse. Wi-Fi Direct (Android 10 et plus) laisse l'application demander 5 GHz. Questions de la sonde, sur le téléphone d'essai :
- le groupe se crée-t-il à 5 GHz, Wi-Fi du téléphone allumé ou coupé (une seule radio : `mIsDbs: false`) ?
- un PC et un autre téléphone le rejoignent-ils comme un Wi-Fi ordinaire (nom et mot de passe), sans Wi-Fi Direct de leur côté ?
- quel débit, comparé au point d'accès actuel ?

**Critère de sortie :** un rapport de sonde, et la décision d'intégrer en J8 ou non.

**Élargi le 28 octobre** (rapport J6b, réserves) : le point d'accès du PC, sous Windows et Linux, avec son QR (avancé de J8), pour l'appairage par QR de bout en bout ; l'essai d'un second téléphone qui rejoint le Galaxy A57 par QR (#169) ; la mesure des à-coups de l'interface sous Windows (réserve 4 de G2a). Durée revue : 4 à 6 jours. Plan : [medxfer-plan-j6c.md](medxfer-plan-j6c.md).

**Résultat (30/10/2026) :** le jalon est terminé (PR #208 à #231, et celle du rapport). Groupe Wi-Fi Direct à 5 GHz sondé : 53,4 MB/s, intégration en J8 (décision C7). Le PC crée son réseau sous Windows et Linux ; l'appairage par QR passe de bout en bout dans les trois sens prévus, et un PC rejoint le téléphone par ses réglages puis le PIN. Réserve 4 de G2a levée. Lecture du QR en 0,4 à 1 s (zxing-cpp, décision C8), téléphones 32 bits pris en charge (C6). Détail dans [j6c-report.md](j6c-report.md).

### Lot « Câble Ethernet entre deux PC » (après J6c) · ≈ 3 à 5 jours
Ajouté le 29 octobre, à la demande de l'utilisateur. Deux PC, sous Windows ou Linux et quelle que soit leur configuration, reliés par un câble Ethernet direct, se trouvent et transfèrent des fichiers, sans réglage manuel. Placé juste après le rapport J6c, avant J6d (décision du 29 octobre).

Ce qui change sur un câble direct :
- **pas de DHCP** : Windows prend une adresse link-local (`169.254.x.x`). Linux, selon NetworkManager, peut n'avoir **aucune adresse IPv4**, seulement son adresse IPv6 link-local (`fe80::…`) ;
- le cœur doit donc gérer les adresses link-local, IPv6 avec sa zone (`fe80::…%eth0`) comprise : découverte sur l'interface du câble, QR et PIN, connexions (`DISC-10`) ;
- Windows classe ce réseau « non identifié », profil **Public** : les règles du pare-feu (voir J8) doivent y valoir ;
- c'est potentiellement le lien le plus rapide entre deux PC : 1 Gbit/s, soit environ 110 MB/s.

D'abord une sonde, avec le PC Windows et Zorin reliés par un câble : adresses obtenues de chaque côté, découverte mutuelle, débit brut. **Critère de sortie :** Windows ↔ Linux, sans réglage, se voient, s'appairent et transfèrent 1 Go, avec le débit mesuré ; Windows ↔ Windows et Linux ↔ Linux si le matériel le permet. Plan : [medxfer-plan-cable.md](medxfer-plan-cable.md).

**Résultat (01/11/2026) :** le lot est terminé (PR #233 à #239, et celle du rapport). Sans réglage, un Linux reçoit son adresse de l'application (NetworkManager n'en donne aucune sur un câble direct). Un chemin par réseau, câble d'abord, l'utilisateur choisit. Le commit groupé en arrière-plan : 40 → 57,7 MB/s vers un disque dur. Windows ↔ Windows : 101 et 106 MB/s, 91 à 96 % du câble ; Windows ↔ Zorin : 55 et 70 MB/s, limités par le disque de Zorin. Détail dans [report-cable.md](report-cable.md).

### J6d — Se connecter au réseau par BLE, groupe Wi-Fi Direct à 5 GHz · ≈ 10 à 14 jours
Ajouté le 28 octobre, à l'idée de l'utilisateur. Deux appareils qui ne sont pas sur le même réseau se trouvent par **Bluetooth Low Energy** ; l'un crée le réseau (selon ce que J6c aura montré : qui peut le créer à 5 GHz), l'autre le **rejoint seul**. Plus de nom de réseau ni de mot de passe à taper dans les réglages, en particulier sur un PC, qui ne peut pas scanner de QR.

BLE ne fait que **mettre les appareils sur le même réseau**. La connexion medXfer suit ses règles habituelles (`PAIR-12`) :

| Cas | Ce que fait l'utilisateur |
|---|---|
| Même Wi-Fi | Il touche l'appareil (inchangé) |
| Appareil de confiance, autre réseau | Il touche l'appareil : BLE, réseau, session sans code (P3) |
| Appareil inconnu, autre réseau | Il touche l'appareil et tape le PIN affiché par l'autre : BLE, réseau, appairage |
| Téléphone avec caméra, ou appareil sans BLE | Le QR (inchangé : il porte le réseau et l'appairage) ; sans caméra ni BLE, réglages et PIN |

Sécurité :
- le mot de passe du réseau ne passe **jamais en clair** par BLE ;
- appareil inconnu : chiffré par la PAKE du PIN que l'utilisateur tape de toute façon (un seul PIN, un seul compteur d'essais pour le réseau et l'appairage) ;
- appareil de confiance : chiffré avec la clé de la paire (`DISC-11`), qui sert aussi à l'étiquette tournante de l'annonce BLE (ni nom, ni identifiant stable) ;
- l'appareil qui crée le réseau accepte la demande d'un inconnu (Accepter, Refuser) ;
- pas de nouvelle cryptographie : la conception passe par la revue G4.

Le code de pays de chaque appareil peut circuler pour **choisir** celui qui crée le réseau (celui qui a droit au 5 GHz), jamais pour l'imposer à l'autre : le système et le pilote appliquent la réglementation.

D'abord une sonde : rôles BLE (annonce et serveur, balayage et client) sur le Galaxy A57, le PC Windows (Intel) et Zorin ; portée ; délai entre la découverte et l'information reçue ; un message chiffré d'environ 200 octets. **Critère de sortie :** les quatre cas du tableau sur les vrais appareils, le QR toujours disponible en repli.

**Le groupe Wi-Fi Direct à 5 GHz, avancé de J8** (décision D1 du plan, 2 novembre) : quand le téléphone crée le réseau, c'est son groupe à 5 GHz (53 MB/s en J6c), derrière l'interface `Hotspot`, choisi par téléphone selon la mesure (décision C7). Plan : [medxfer-plan-j6d.md](medxfer-plan-j6d.md).

**Résultat (8/11/2026) :** le jalon est terminé (PR #248 à #262, et celle du rapport). Les quatre cas marchent sur les vrais appareils ; toucher un appareil trouvé par BLE ouvre la session en 2,4 à 6,7 s, le PC rejoignant seul le réseau ; 1 Gio à 53,7 MB/s par le groupe à 5 GHz du téléphone. Réserves : aucun second téléphone à 5 GHz pour rejoindre le groupe ; le toucher à la limite de portée. Détail dans [j6d-report.md](j6d-report.md).

### J7 — Web Share v2 · ≈ 5 à 7 jours
Bible chapitre 11 : listener séparé, jeton porteur sans cookie (fragment d'URL), HTTPS auto-signé, CSP (JavaScript externalisé), PIN de repli à 5 essais par session, retrait du bouton « 4 chiffres », collision gérée pour le dépôt par morceaux (`WEB-07`). Gate G5 (test utilisateur de l'avertissement de certificat).

**Intégration dans l'application** (décision D1 du plan, 10 novembre) : l'écran « Partager avec un navigateur », sur Android, Windows et Linux. Plan : [medxfer-plan-j7.md](medxfer-plan-j7.md).

**Résultat (15/11/2026) :** le jalon est terminé (PR #274 à #281, #286, et celle du rapport). Un navigateur sans medXfer envoie et reçoit en HTTPS, avec un PIN de 6 chiffres ou le QR ; l'hôte accepte chaque dépôt, jamais sur les données mobiles. 1 Gio à 53 MB/s vers Chrome sur le téléphone, 48 MB/s depuis Edge sur le PC, 26 MB/s depuis Chrome sur le téléphone. **G5 reportée à la bêta**, avec ses testeurs, et la décision D3 (mode HTTP) avec elle. Réserves : l'envoi depuis Chrome sur le téléphone, des finitions de l'écran. Détail dans [j7-report.md](j7-report.md).

### J8 — Refonte, lecteurs, mesure, optimisation, bêta publique · ≈ 18 à 26 jours (revu le 17/11/2026)
Plan : [medxfer-plan-j8.md](medxfer-plan-j8.md). Matrice d'appareils réels (§14.3), gate G3, optimisations ciblées d'après le rapport par étape (le point d'accès Wi-Fi Direct à 5 GHz, prévu ici, est avancé en J6d), benchmark nocturne en CI (`DEV-21`), suppression de `devui` si G7 est remplie, ingénierie de livraison (signature, paquets, `SECURITY.md`, documentation d'utilisation, premier `README`). **Critère de sortie :** objectif de 80 % d'iperf3 atteint ou plan écrit ; toutes les exigences ont leur test vert.

**Pare-feu Windows (constat de WP-6.5, 15/10/2026) :** sans règle entrante, un PC Windows trouve les autres mais reste invisible, sans message. L'installateur pose les règles de medXfer (UDP 5353 mDNS, UDP 19998 balise, TCP 18887, le port unique de medXfer : appairage et transferts, #133) sur les profils Privé et Public ; l'application vérifie au lancement qu'elles existent et sinon propose de les ajouter (élévation UAC), avec le message « Ce PC n'est pas visible par les autres appareils ». **Avancé le 2 novembre** (essai réel du 1er novembre : un second PC Windows n'acceptait medXfer que sur son câble, profil Public, son Wi-Fi étant Privé) : l'application lit au lancement, puis toutes les 15 s, les réseaux où le pare-feu la bloque, le dit en tête de la colonne « Connexion » et propose « Autoriser medXfer » (une élévation UAC remplace ses règles entrantes par une seule, tout profil). Reste pour J8 : l'installateur.

### Lot « Revue du cœur » (dans J8, avant la bêta) · ≈ 3 à 5 jours
Ajouté le 25/11/2026 après la revue intégrale du cœur Go du même jour (#297 à #314). Sur le modèle du lot « Audit » : chaque constat reproduit par un test qui échoue avant d'être corrigé. Sécurité et vie privée (#299, #307, #308, #309), sessions et confiance (#298, #303, #305, #306), événements et stockage (#297, #302), ligne de commande (#300, #301), puis le diagnostic (#304) **avant la mesure de WP-8.4**. Les pistes de vitesse (#310 à #312) restent à WP-8.4 et WP-8.5, après la mesure. Décisions R1 à R7 tranchées le 25/11/2026. Plan : [medxfer-plan-revue.md](medxfer-plan-revue.md).

### Lot « Préparation G4 » (dans J8, avant la bêta)
Décision R6 du plan de revue (25/11/2026) : les constats de #283 (suivi par BLE avec un défi répété, borne d'essais du PIN à la demande), juste après la « Revue du cœur » et avant la bêta, pour que les testeurs ne soient pas exposés au suivi par BLE. Il change le format des étiquettes BLE (version du protocole à trancher) et le dossier G4 ; toute retouche de `pkg/pake`, gelé jusqu'à G4, demande l'accord du développeur. Son plan est à écrire au début du lot.

### Lot « Audit du 29 novembre » (dans J8, avant la bêta)
Le 29 novembre 2026, le développeur apporte deux documents de recherche : un audit de sécurité et de fiabilité de tout le projet, et une revue cryptographique.
- **Le tri :** chaque constat est confirmé à la lecture, à reproduire, ou corrigé quand le document se trompe. Comme pour la revue du cœur, chaque correction part d'un test qui échoue.
- **Les lots :** par domaine, Go pour Claude, application et natif pour Gemini, avec une issue par lot.
- **L'ordre (décision A3) :** le lot des offres et des entiers d'abord, car un pair appairé peut faire planter le receveur, ou un émetteur 32 bits, avant même l'acceptation d'une offre. Puis G4-2, G4-3, et la vague 1.
- **Plan :** [medxfer-plan-audit-29-11.md](medxfer-plan-audit-29-11.md).

### J9 — macOS et iOS · à planifier quand la gate G8 est levée
Prototype G2b, Bonjour, permission « réseau local », comportement en arrière-plan sur iPhone, empaquetage et distribution. Pas de plan détaillé avant que l'environnement macOS existe.

**Android ↔ iPhone (noté le 29 octobre, recherches de l'utilisateur) :** iOS n'ouvre pas Wi-Fi Direct aux applications (Apple n'expose que son propre protocole, AWDL). Entre un téléphone Android et un iPhone, c'est donc le téléphone Android qui crée le réseau : `LocalOnlyHotspot`, ou le groupe Wi-Fi Direct, que les autres voient comme un Wi-Fi ordinaire (WP-C.0). L'iPhone le rejoint par `NEHotspotConfiguration`, et l'utilisateur doit l'approuver à chaque fois.

**Les connexions avec un iPhone (complété le 30 octobre, rapport J6c) :**

| Paire | Même Wi-Fi | Sans réseau commun : voie prévue | À sonder sur les vrais appareils |
|---|---|---|---|
| Android ↔ iPhone | mDNS (Bonjour côté iPhone) | Le téléphone Android crée le réseau, l'iPhone scanne son QR et le rejoint (`NEHotspotConfiguration`) | Wi-Fi Aware entre les deux (iOS 26) |
| iPhone ↔ iPhone | Bonjour | Le Wi-Fi pair-à-pair d'Apple, par le framework Network : ni réseau à créer, ni mot de passe | Wi-Fi Aware ; le partage de connexion d'un des deux |
| PC ↔ iPhone | mDNS, Bonjour | Le PC crée son réseau (J6c), l'iPhone scanne son QR et le rejoint (`NEHotspotConfiguration`) | Le partage de connexion de l'iPhone, rejoint par le PC, puis le PIN |

- **Wi-Fi Aware (iOS 26).** Apple ouvre aux applications Wi-Fi Aware, la norme pair-à-pair de la Wi-Fi Alliance, imposée par le règlement européen sur les marchés numériques (DMA) ; sa documentation ne la limite pas à l'Europe :
  - framework `WiFiAware`, iPhone 12 et suivants, droit `com.apple.developer.wifi-aware` ;
  - appairage par `DeviceDiscoveryUI` ou `AccessorySetupKit`, connexions par le framework Network, au premier plan comme en arrière-plan ;
  - Android l'offre depuis Android 8, sur les téléphones dont la puce le permet (`FEATURE_WIFI_AWARE`, à relever sur le Galaxy A57 : `adb shell pm list features`).

  La documentation d'Apple parle d'appareils Apple et d'accessoires certifiés Wi-Fi Aware. Elle ne dit pas qu'un iPhone s'appaire avec un téléphone Android qui n'en est pas un. Seule une sonde le dira ; d'ici là, la voie prévue reste le réseau du téléphone Android.
- **Le Wi-Fi pair-à-pair d'Apple (AWDL)** : un `NWListener` et un `NWBrowser` Bonjour, chacun avec `includePeerToPeer`, que le système n'active jamais seul. Sur le forum des développeurs d'Apple, un fil (décembre 2025 à avril 2026) rapporte qu'il échoue sous iOS 26 sur un iPhone 12 mini avec carte SIM, sans réseau commun, et marche sur un iPhone 16 Pro, sans réponse définitive d'Apple. À sonder, avec Wi-Fi Aware en comparaison.
- **`NEHotspotConfiguration`** : avec `joinOnce`, l'iPhone ne reste sur le réseau que tant que l'application est au premier plan (documentation d'Apple), et toute jonction demande l'accord de l'utilisateur. Un transfert en arrière-plan sur ce réseau est donc à concevoir avec le comportement en arrière-plan de J9.
- **Le PC n'a ni AWDL ni, en pratique, Wi-Fi Aware** : Windows n'offre pas d'API Wi-Fi Aware aux applications, à notre connaissance, et la prise en charge sous Linux dépend de rares pilotes. Entre un PC et un iPhone, l'un des deux crée donc un Wi-Fi ordinaire :
  - le PC, comme pour un téléphone Android. À vérifier : que Windows accepte l'iPhone comme les téléphones Android (WP-C.5), et qu'iOS reste sur un réseau sans Internet ;
  - ou l'iPhone, par son partage de connexion, que l'utilisateur active dans les réglages (aucune API ne le fait) et que l'opérateur doit permettre. À vérifier : la bande obtenue, et que l'application de l'iPhone accepte les connexions des appareils qui l'ont rejoint.
- **Un Mac** a aussi le Wi-Fi pair-à-pair d'Apple : Mac ↔ iPhone comme iPhone ↔ iPhone, à confirmer.

Toutes ces API sont celles du système (aucune dépendance livrée) et passent derrière les interfaces existantes (`Hotspot`, découverte), un adaptateur par moyen. Sources : documentation d'Apple ([WiFiAware](https://developer.apple.com/documentation/wifiaware), [Building peer-to-peer apps](https://developer.apple.com/documentation/wifiaware/building-peer-to-peer-apps), [`joinOnce`](https://developer.apple.com/documentation/networkextension/nehotspotconfiguration/joinonce)) ; [fil 808917](https://developer.apple.com/forums/thread/808917) du forum des développeurs d'Apple.

---

## 4. Calendrier indicatif (une personne, temps plein)

| Jalon | Durée | Cumul |
|---|---|---|
| J0 | 1 à 1,5 j | ≈ 1,5 j |
| J1 | ≈ 5,5 j | ≈ 7 j |
| J2 | 4 à 5 j | ≈ 12 j |
| P (créneau) | 5 à 8 j | ≈ 20 j |
| J3 | 10 à 14 j | ≈ 34 j |
| J4a + J4b | 12 à 18 j | ≈ 52 j |
| J5 | 5 à 8 j | ≈ 60 j |
| J6a + J6b | 15 à 22 j | ≈ 82 j |
| J6c | 4 à 6 j | ≈ 88 j |
| Câble Ethernet entre deux PC | 3 à 5 j | ≈ 92 j |
| J6d (avec le groupe à 5 GHz, avancé de J8) | 10 à 14 j | ≈ 106 j |
| J7 | 5 à 7 j | ≈ 113 j |
| J8 (avec la refonte, les lecteurs et la bêta : revu le 17 novembre) | 18 à 26 j | ≈ 139 j |

Soit environ **24 semaines** en fourchette basse, pour une première version sur Windows, Linux et Android. Ces chiffres sont des hypothèses et non des engagements ; les estimations de ce type dérapent souvent, un tampon de 30 à 50 % est raisonnable (**≈ 6 mois**). La seule vraie mesure sera la vitesse constatée en J1 ; on recalcule alors tout le tableau.
J9 s'ajoute ensuite et ne figure pas dans ce total.

---

## 5. Règles de travail

**Branches et fusion.** `main` est protégée : on y fusionne uniquement par PR dont la CI est verte. Une branche par lot, nommée `feat/j1-wp-1-2-safepath` ; une PR par lot, courte (idéalement moins de 600 lignes modifiées hors tests).
**Commits.** Un message qui commence par l'identifiant du lot : `[WP-1.2] Rejeter les chemins piégés dans SafeRelPath`.
**Modèle de PR.** Objectif ; exigences de la bible couvertes (identifiants) ; tests ajoutés ; mesure de performance si le chemin chaud est touché ; risques ; cases : CI verte, aucun secret journalisé, aucun nouveau `os.Remove` hors du périmètre autorisé.
**Définition de « terminé » d'un lot.** Code fusionné ; tests de l'exigence présents et verts sur les trois systèmes ; documentation (bible ou plan) mise à jour si la décision a changé ; issue fermée avec lien vers la PR.
**Règle de périmètre.** Pas de correction « en passant » : tout constat hors lot devient une issue.
**Règle du `main` vert.** Un `main` rouge arrête tout : on le répare avant tout autre travail. Un test instable n'est jamais simplement relancé : il reçoit une issue (étiquette `test-instable`) et une quarantaine (`t.Skip` citant l'issue), puis il est stabilisé (souvent avec `faultconn`, WP-2.5). Un échec qui révèle un vrai bug est corrigé, pas mis en quarantaine.
**Revue du plan.** À la fin de chaque jalon : une demi-journée pour relire ce document, recalculer les durées, écrire le plan détaillé du jalon suivant.

---

## 6. Par où commencer concrètement (aujourd'hui)

1. **Dans votre copie du dépôt** : `git checkout -b chore/j0-setup`.
2. **WP-0.1** : passer `go.mod` à `go 1.24`, lancer `go mod tidy`, `go build ./...`.
3. **WP-0.2** : déplacer le test de hotspot derrière l'étiquette `hardware`.
4. **WP-0.3** : ajouter `.github/workflows/ci.yml` (§3, J0), pousser, ouvrir une PR vers `main`, vérifier les trois systèmes.
5. **WP-0.4** : noter l'état de référence en issues.
6. **WP-1.1** (PR 0, `/status`) : à enchaîner immédiatement, c'est la seule modification urgente de sécurité qui tient en quelques lignes.
7. En attendant la CI ou à la fin de la journée : **étape S0 du prototype** (installer Visual Studio C++, MinGW-w64, Flutter, Android Studio + NDK, WSL2).

Quand le jalon J0 est terminé, relisez avec moi les durées et passons au plan détaillé du lot suivant.
