# medXfer — Plan du lot « Audit du 29 novembre » (dans J8, avant la bêta)

> **Source :** deux documents de recherche apportés par le développeur le 29 novembre 2026, sur `main` au commit `2bb0ecc` :
> - un audit de sécurité et de fiabilité : constats `C-`, `H-`, `M-`, `D-` ;
> - une revue cryptographique : constats `CR-`.
>
> Ils ne sont pas dans le dépôt. Ce plan reprend leurs constats et les trie.
>
> **Règle :** comme pour la revue du cœur (`medxfer-plan-revue.md`), **un constat n'est qu'une hypothèse tant qu'un test ne le reproduit pas**. Chaque correction part d'un test qui échoue sur l'ancien code.
> **Objectif :** corriger avant la bêta ce qui permet à un pair, un invité Web Share ou un logiciel local de faire planter medXfer, de lire ce qu'il ne doit pas, ou de contourner une exigence de la bible. Le reste est trié, avec un lot et une priorité.

## 1. Décisions

Tranchées par le développeur le 29 novembre 2026.

| # | Question | Décision |
|---|---|---|
| A1 | La PR #363 (G4-1) avant fusion ? | Fusionnée telle quelle. CR-02, CR-09 et CR-10 vont dans G4-2 (§4). |
| A2 | Comment suivre l'audit ? | Ce plan, et une issue par lot, avec l'étiquette de l'agent du domaine (`docs/medxfer-travail-a-deux-agents.md` §2). |
| A3 | Dans quel ordre ? | Le lot O (offres et entiers) passe avant G4-2 ; puis G4-2, G4-3, et les autres lots de la vague 1 (§3). |
| A4 | Un secret local propre à l'appareil (CR-05, CR-14) ? | D'abord reproduire CR-05 par un test (lot S) ; la décision vient ensuite, avec le résultat. **Prise le 30 novembre, CR-05 reproduit :** un secret local de 32 octets (bible `ID-07`), dont sont tirées la clé de reprise et celle de la racine (lot S). `K_pad` (CR-14) en sera tiré dans une PR à part. |

## 2. Tri des constats

**Statuts :**
- ✅ confirmé à la lecture du code le 29 novembre, aux lignes citées ; le test qui échoue s'écrit au début du lot ;
- 🔎 à reproduire, non vérifié ;
- ✏️ le document se trompe sur un point, corrigé ici ;
- ↪ déjà suivi ailleurs.

### 2.1 Critiques et élevés

| Constat | Ce que dit le code | Statut | Lot |
|---|---|---|---|
| **C-2** Mémoire allouée avant l'acceptation d'une offre | `takeOffer` appelle `spaceFor` avant de montrer l'offre (`pkg/api/transfers.go:338`). `CheckSpace` → `left` → `newRun` alloue 33 octets par chunk et par élément (`pkg/transfer/receiver.go:504-506`). `Validate` borne chaque élément à 2²⁴ chunks, pas leur somme : environ 5,5 Go pour dix éléments. Il faut un pair appairé. | ✅ | O |
| **C-3** Offre paginée sans borne avant `Validate` | `AddPage` ne vérifie ni la longueur des chemins ni la taille du manifeste (`pkg/protocol/offer.go:325-339`) ; `Validate` n'arrive qu'après la dernière page (`pkg/session/offer.go:50`). Il faut un pair appairé. | ✅ | O |
| **H-1** Panique d'un émetteur 32 bits sur un `item` ≥ 2³¹ | `int(item) >= len(s.paths)` est faux pour un `int` négatif (`pkg/transfer/sender.go:295`, `:331`). L'indexation panique ensuite dans une goroutine de service, et `pkg/transfer` n'a aucun `recover`. Un receveur appairé fait tomber l'application du TECNO. | ✅ | O |
| **H-2 / CR-04** Nombre de chunks tronqué en `uint32` | `Chunks` (`pkg/protocol/offer.go:55-60`) : 2⁵⁰ octets donnent 0 chunk et passent `Validate`. ✏️ Ce n'est pas un contournement d'intégrité : l'émetteur fixe lui-même l'empreinte. C'est une taille annoncée qui ne correspond pas au fichier reçu. Le débordement de `CheckSpace` est 🔎. | ✅ | O |
| **C-1** Pare-feu Windows : `cmd.exe` et `netsh` sans chemin, en administrateur | `lpFile = L"cmd.exe"` et `netsh` sans chemin (`app/windows/runner/firewall.cpp:163-170`). ✏️ `ProgramPath` n'a pas de tampon fixe : il l'agrandit (`:14-24`). Le détournement par un faux `cmd.exe` placé à côté de l'exécutable reste à prouver sous Windows ; ne plus passer par `cmd.exe` le règle de toute façon. | ✅ en partie | P |
| **H-13** Lecteur d'événements arrêté par un nom de fichier | `first.contains('"core_stopped"')` sur le JSON brut (`app/lib/core/ffi_core.dart:155`, `:160`) : un fichier nommé `core_stopped` arrête le lecteur, et l'interface ne reçoit plus rien. Un pair appairé ou un invité Web Share suffit. | ✅ | F1 |
| **H-16 / CR-03** Sauvegarde Android des clés | `allowBackup` absent (`app/android/app/src/main/AndroidManifest.xml:46`). `identity.key` et `trusted.json` sont dans `filesDir` (`MainActivity.kt:76`), que la sauvegarde automatique prend : une restauration redonne l'ancienne identité, contre `ID-06`. | ✅ | N1 |
| **H-17** Localisation refusée sans boîte de dialogue sous Android 12 et 12L | Seul `ACCESS_FINE_LOCATION` est déclaré (`AndroidManifest.xml:19`). D'après la documentation Android, à partir de la cible 31, une demande de la seule localisation précise est ignorée. Aucun appareil d'essai n'est en API 31-32. | ✅ manifeste, 🔎 sur un appareil | N1 |
| **H-7 / CR-06** Message d'une session remplacée appliqué à la nouvelle | `handleSessionMessage(msg)` ne reçoit pas la session d'origine (`pkg/api/server.go:726`) et agit sur `s.activeSession` (`:740`, `:760`) ; reproduit : le `disconnect` de l'ancienne session fermait la nouvelle | ✅ reproduit (lot A) | A |
| **H-4** Blocage de `serveConn` après une écriture ratée | `for range ready {}` ne rend pas les tampons à `free` (`pkg/transfer/sender.go:232-233`) ; la goroutine de préparation reste bloquée sur `<-free` (`:209`) | ✅ | T |
| **H-8** Arrêt du Web Share bloqué par un envoi lent | `up.mu` est tenu pendant `io.Copy` du corps (`pkg/webshare/uploads.go:331-350`), sans délai de lecture du corps (`session.go:188-190`) ; `end()` appelle `dropUploads()` avant d'arrêter le serveur (`session.go:262`) | ✅ | W |
| **H-11** Tous les `.part` ouverts à l'acceptation d'un envoi Web Share | `Answer` ouvre un fichier par élément, jusqu'à 1 000 (`pkg/webshare/uploads.go:230-237`, `:27`) | ✅ | W |
| **H-12** `fetchPeer` lit sans limite | `io.ReadAll(conn)` pendant 1,5 s (`cmd/xfer/main.go:1668`) ; reproduit : 128 Mio lus, un port de 70000 accepté | ✅ reproduit (lot D) | D |
| **H-21** CI : script tiers exécuté en `root`, actions épinglées par étiquette | `wget llvm.sh` puis `sudo bash` (`.github/workflows/ci.yml`, job `package-linux`) ; actions en `@v7` ; `flutter pub get` sans `--enforce-lockfile`. Corrigé (lot C) : le dépôt apt de LLVM, sa clé vérifiée par son empreinte ; les actions épinglées par commit, Dependabot proposant leurs nouvelles versions chaque semaine (décision du 1er décembre) ; le verrouillage imposé dans la CI et les trois scripts de paquet | ✅ | C |
| **CR-07** `/dl/{key}` ne vérifie pas l'adresse épinglée | `handleDownload` n'appelle pas `allowIP` (`pkg/webshare/items.go:124-139`). `WEB-09` décrit cette option comme désactivée par défaut. | ✅ | W |
| **H-3 / CR-05** Journal de reprise forgé par l'émetteur | `SafeRelPath` n'écarte pas les noms `.part`, `.part.state`, `.medxfer-*` (`pkg/engine/safepath.go:40-56`). `ResumeKey` ne dépend que de ce que l'émetteur connaît. Le scénario complet (suppression d'un `.part` d'un autre logiciel, contre `STO-09`) est à reproduire. | ✅ reproduit (lot S) | S |
| **H-5** Minuteur des lots non attendu par `Run` | course entre goroutines ; reproduite sur une annulation pendant la vidange du lot | ✅ reproduit (lot T) | T |
| **H-6** Commit en arrière-plan non attendu par `Discard` et les lots | `Discard` n'appelle pas `Settle` (`pkg/store/store.go:735-745`) ; la course est reproduite : avec fsync pour les lots, sans fsync (le banc) pour `Discard` | ✅ reproduit (lot S) | S |
| **H-9** Web Share : fichier dit envoyé alors que `complete()` a échoué | reproduit, comme l'échec de l'acceptation automatique qui laissait la session occupée | ✅ reproduit (lot W) | W |
| **H-10** Web Share : corps lent sur `/api/unlock`, table `s.links` sans borne | délai de lecture du corps absent (`session.go:188-190`). ✏️ Le corps lent et la table sans borne sont reproduits et corrigés (lot W) ; les connexions TLS établies, reproduites (24 restaient ouvertes d'une même adresse), sont bornées à 16 par adresse et 128 en tout (décision du 1er décembre, #398) | ✅ reproduit (lot W, #398) | W |
| **H-14** `media_kit` : le lecteur peut ouvrir le réseau depuis un fichier reçu | il faut le montrer par un fichier d'essai | 🔎 | F1 |
| **H-15** Événement de fin perdu sur un transfert rapide | `_active` n'est posé qu'après `respond_offer` (`app/lib/transfer/transfers.dart:374-378`) ; la perte reste à reproduire sur `FakeCore` | 🔎 | F1 |
| **H-18, H-19** Android : PDF et images géants, exceptions BLE et stockage, ressources de `onDestroy` | ✏️ Corrigés (lot N2 : #424, #434, #437 et N2-3b) ; vérifiés par `MediaBoundsTest.kt`, `BleStateTest.kt`, `AndroidNetworkStateTest.kt` et `AndroidSafetyTest.kt` | N2 |
| **H-20** Windows C++ : ordre de destruction, `fire_and_forget`, `WifiJoin` | | 🔎 | V |

### 2.2 Le chemin BLE, le PIN et la cryptographie

| Constat | Statut | Lot |
|---|---|---|
| **CR-01, CR-11** Étiquettes sur le seul `c_I`, garde de `Trusted`, suffixe et suite dans le `CI`, `Verify` sur un leurre | ↪ corrigés par la PR #363 (G4-1) | — |
| **CR-09 / M-1** `RefusePIN` ne libère pas le créneau : un autre inconnu attend jusqu'à 2 min (`RefusePIN`, `pkg/pairing/ble.go`) | ✅ | G4-2 |
| **CR-10 / M-2** `BLEClient.Ack` sans garde sur `c.r2i` (`BLEClient.Ack`, `pkg/pairing/ble.go`). ✏️ La panique est rattrapée par `Core.Call` (`pkg/core/core.go:158-163`, B5) : une erreur, pas un plantage. | ✅ | G4-2 |
| **CR-02 / M-3** `BLEClient` n'est pas fait pour deux appels simultanés (`pkg/pairing/ble.go:789`), et le démon relâche son verrou avant de s'en servir (`pkg/api/ble.go:462-468`). ✏️ Il faudrait que l'application lance deux étapes en même temps sur une connexion : ce n'est pas déclenchable par un pair. | ✅ | G4-2 |
| **CR-08** Les compteurs du PIN à la demande repartent de zéro | ↪ #283, constat 2 | G4-2 |
| **CR-12 / M-4** La porte d'admission saturée par des `pair_pin_wanted` en attente 2 min ; pas de pause après « Refuser » sur le réseau | 🔎 | G4-2 |
| **CR-16** `trust_commit` avec une `TagKey` d'une autre longueur, enregistré sans clé | 🔎 | G4-2 |
| **CR-17** Points de l'audit #156 dans `pkg/pake` ; suite absente du `CI` sur TLS | ↪ #283 (3d, 3g) | G4-3 |
| **CR-14** `K_pad` tiré de la clé privée ECDSA (question 10 du dossier) | ✅ tiré du secret local (décision A4, #394) | G4-3 |
| **Question 14 du dossier** Mot de passe du réseau créé, tiré à neuf | ✅ : `drawNetwork`, 12 caractères sur 32, soit 60 bits, `Random.secure()`, à chaque démarrage (`app/lib/platform/hotspot.dart:319-327`) | G4-3 |
| **CR-13 / M-6** Masquage des secrets : `s=` du QR, `passphrase`, éviction à 256 ; journaux Flutter. Les trois défauts du masqueur sont reproduits et corrigés (lot X) ; aucun journal du cœur ni de l'application ne cite aujourd'hui ces secrets en clair : la fuite elle-même est préventive. Les journaux Flutter vont en F2 : l'alias d'un appareil de confiance n'y est plus écrit (reproduit, lot F2) | ✅ reproduit (lot X) | X |
| **CR-15** Web Share en TLS 1.2 sans liste de suites ; reproduit : un client CBC seul était servi (lot W) | ✅ | W |
| **CR-18 / M-14** Découverte : un nom d'instance usurpé éclipse un appareil de confiance. Reproduit, comme la table des balises sans borne et une sonde par balise entendue ; chaque adresse d'un même réseau est maintenant une entrée (décision du 30 novembre). Dans la bibliothèque mDNS, la table des noms reçus pendant une recherche reste sans borne : risque accepté et signalé en amont (décision du 1er décembre, #404) | ✅ reproduit (lot D) | D |

### 2.3 Moyens et mineurs

Tous sont 🔎, sauf les trois qui suivent, confirmés à la lecture :
- **M-10 :** `MarkRoot` renomme avec `root.Rename`, qui remplace le dossier cible (`pkg/store/rootdir.go:124`). ✏️ Non reproduit (lot S) : `Root.Rename` de Go refuse un dossier existant (`EEXIST`), comme `os.Rename` ;
- **M-12 :** un composant de 255 octets passe `SafeRelPath` (`safepath.go:18`), puis `.part.state` lui ajoute 11 octets (`store.go:33`) ;
- **M-13 :** le repli de `rename_linux.go` ne reconnaît que `EINVAL` et `ENOSYS`, pas `EOPNOTSUPP` (`:25`).

| Constats | Lot |
|---|---|
| M-8, M-9, M-11 : moteur de transfert. Reproduits dans le lot T ; pour M-9, la connexion acceptée pendant l'arrêt, l'attente de `hashAhead` et de `reportProgress` restant préventive | T |
| M-10, M-12, M-13 : stockage | S |
| M-5 (noms d'appareils dans la ligne de commande), M-7 (`xfer node`), M-14 (découverte). ✏️ M-5 et M-14 sont reproduits et corrigés (lot D, première PR) : `pkg/pairing` ne nettoyait pas les noms qu'il lit, et un nom d'instance pouvait porter une séquence d'échappement ou « (trusted) ». M-7 est reproduit et corrigé (seconde PR) : `xfer node` répondait « déjà appairé » à n'importe qui, vérifiait `ID-05` avant le QR ou le PIN, et ne fermait pas le PIN remplacé par `pair --pin`. La même PR règle #387 (un appareil par adresse dans les listes), vu à l'essai réel de la première | D |
| M-15 : API, banc réseau, `xfer share`. ✏️ Les six points de `pkg/api` sont reproduits et corrigés (lot A). Le banc réseau et `xfer share` aussi (#401) : une mesure à la fois par session, la mesure bornée en durée, le client sur le réseau de la session (préventif) ; Ctrl+C pendant la question de `xfer share`, et ses demandes qui n'attendent plus l'hôte | A |
| M-16 : BLE natif (`Ble.kt` sous Android : jetons asynchrones réinitialisés sur échec, `#434`) | V (Windows), N2 (Android) |
| M-17 : service de premier plan | N1 |
| M-18 à M-20 : Android et Linux (`#437` et N2-3b : réseau, `onDestroy`, `OneShotSlot`, `ClipData`, `QrScanActivity`, `mpv_relay.c` sous `pthread_once` ; vérifiés par `AndroidNetworkStateTest.kt`, `AndroidSafetyTest.kt` et CI `package-linux`) | N2 |
| M-21 à M-25 : Flutter (DHCP, `pair_link`, `ffi_core`, processus, lecteurs) ; M-23 va en F1 avec H-13, même fichier. ✏️ Lot F2, première PR : M-21 reproduit (un refus gardait l'adresse, un RELEASE ou une demande à un autre serveur libérait l'adresse d'un autre, aucun bail n'expirait) ; l'erreur de socket, non reproduite. M-22 reproduit : un lien expiré faisait rejoindre son réseau, gardé après l'échec de l'appairage ; le BLE restait en pause pour de bon, une réponse refusée par la radio échappait, l'étape restait à `connecting`. Seconde PR (#436) : M-24 reproduit sous Linux sans NetworkManager (une `ProcessException` sortait de `LinuxHotspot`, sans message à l'écran) ; `xdg-open` absent, confirmé à la lecture ; le `--` devant un nom, non reproduit (chemins absolus, noms de `nmcli` connus). M-25 reproduit dans `TwoEngines` (l'ouverture lente d'un fichier prenait le moteur du suivant) ; les minuteurs de `MediaKitAdapter`, préventifs (libmpv ne se simule pas). M-6, chemins Unix à espaces : reproduit dans le masque des rapports | F1, F2 |
| M-26 : scripts (`check-prod-binary.sh` sans `libmedxfer`, `test-fresh-linux.sh`, paquets). ✏️ Reproduits et corrigés (lot C) : le paquet Linux de la CI donnait ses fichiers à l'utilisateur 1001 ; un import interdit dans `libmedxfer` passait le contrôle ; un nom d'archive était exécuté dans le conteneur ; le mot de passe de la clé Android passait en argument | C |
| D-1 : test Flutter instable sous charge (`ble_link_test.dart:516`) | F1 : le reproduire ; s'il l'est, issue `test-instable` (règle 6) |
| D-2 : deux alertes `staticcheck`. ✏️ Elles sont déjà listées dans la PR #359, et le code mort de #314 attend le jalon de dette | ↪ |
| §6 des documents : mineurs et dette | dette, après la bêta |

**Autres erreurs des documents :**
- les chemins Kotlin sont `kotlin/dev/medxfer/app/`, pas `kotlin/com/medxfer/app/` ;
- `ID-06` dit qu'« une réinstallation crée une nouvelle identité ». H-16 la contredit bien, mais par la restauration d'une sauvegarde, et non parce que « la clé ne quitterait jamais l'appareil », formulation que la bible n'emploie pas.

## 3. Les lots

Une issue par lot, de #368 à #381. Chaque lot commence par les tests qui échouent, puis vérifie ses 🔎, et les dit « non reproduit » s'il le faut. Chaque PR reste sous 600 lignes, hors tests.

| Vague | Lot | Agent | Constats | Revue de sécurité |
|---|---|---|---|---|
| **1, avant G4-2** | **O — Offres et entiers** (#368) | Claude | C-2, C-3, H-1, H-2 | conseillée (protocole réseau) |
| 1 | G4-2, G4-3 | Claude | §4 | obligatoire |
| 1 | **S — Stockage** (#369) | Claude | H-3 (A4), H-6, M-10, M-12, M-13 | obligatoire (`pkg/store`, `safepath`) |
| 1 | **T — Moteur de transfert** (#370) | Claude | H-4, H-5, M-8, M-9, M-11 | — |
| 1 | **W — Web Share** (#371) | Claude | H-8, H-9, H-10, H-11, CR-07, CR-15 | obligatoire |
| 1 | **A — API et sessions** (#372) | Claude | H-7, M-15 | — |
| 1 | **P — Pare-feu Windows** (#376) | Gemini | C-1 | — |
| 1 | **F1 — Application : frontière et lecteurs** (#377) | Gemini | H-13, H-14, H-15, M-23, D-1 | — |
| 1 | **N1 — Android : manifeste et service** (#378) | Gemini | H-16, H-17, M-17 | — |
| 2 | **D — Découverte et ligne de commande** (#373) | Claude | H-12, M-5, M-7, M-14 | — |
| 2 | **X — Secrets** (#374) | Claude (Go), Gemini (journaux Flutter) | CR-13, M-6 | — |
| 2 | **C — CI et scripts** (#375) | Claude | H-21, M-26 | — |
| 2 | **V — Windows C++** (#379) | Gemini | H-20, M-16 | — |
| 2 | **N2 — Android : stabilité** (#380) | Gemini | H-18, H-19, M-16, M-18 à M-20 | — |
| 3 | **F2 — Application : connexion** (#381) | Claude (repris le 3 décembre) | M-21, M-22, M-24, M-25 | — |

**Les fichiers de deux lots ouverts en même temps restent disjoints.** Les lots O et T touchent tous deux `pkg/transfer` : T attend la fusion de O.

**Décisions à prendre au début des lots :**
- **S :** A4, le secret local : prise le 30 novembre (§1) ;
- **N1 :** `allowBackup="false"`, ou bien une exclusion de `identity.key` et `trusted.json` par `dataExtractionRules`.

## 4. Ce qui s'ajoute au lot « Préparation G4 » (#283)

- **G4-2 :**
  - CR-09 : le créneau libéré après « Refuser », en cohérence avec la décision G3 ;
  - CR-10 : la garde dans `Ack` ;
  - CR-02 : un verrou par connexion BLE dans le démon ;
  - CR-12 : les attentes `AwaitPerson` plafonnées, et une pause après `pin_refuse`, qui prolonge la décision G3 sur le réseau ;
  - CR-16, à reproduire d'abord.
- **G4-3, le dossier :**
  - la question 14, maintenant vérifiée ;
  - les avis de la revue cryptographique interne sur les 17 questions, présentés comme internes : ils ne remplacent pas la revue externe ;
  - l'attaque par relais BLE comme limite connue ;
  - la suite absente du `CI` sur TLS, à lier avant une seconde suite ;
  - CR-14, selon A4.

Le plan du lot G4 (`medxfer-plan-g4-preparation.md`) est mis à jour dans la PR de G4-2.

## 5. Hors périmètre

- **Les essais réels radio et matériel :** chaque lot écrit son protocole pour le développeur (règle 8).
- **`pkg/pake` :** il reste gelé, sauf ce que G4-3 prévoit (décision G4).
- **Les optimisations et le polissage visuel :** hors du lot.
