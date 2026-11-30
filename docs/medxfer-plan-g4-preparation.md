# medXfer — Plan du lot « Préparation G4 » (dans J8, avant la bêta)

> **Issue :** #283, les constats de la relecture du périmètre du dossier G4 (`docs/medxfer-g4-dossier-revue.md`).
> **Pourquoi avant la bêta :** décision R6 du plan de la revue (25 novembre 2026). Les testeurs ne doivent pas être exposés au suivi par BLE, et le dossier envoyé au prestataire doit décrire le code corrigé.
> **Objectif :** corriger les deux constats moyens et les constats mineurs de #283. Chaque correction part d'un test qui échoue sur l'ancien code. Le dossier G4 et la bible §6 suivent le code.
>
> **Critère de sortie :**
> - le même défi BLE envoyé deux fois ne donne aucune étiquette commune ;
> - le PIN à la demande admet au plus 18 essais faux entre deux appairages réussis ou deux relances par l'utilisateur, quelles que soient les expirations ;
> - chaque constat mineur est corrigé avec son test, ou décrit dans le dossier avec sa raison ;
> - le dossier G4 est daté, ses questions sont à jour, ses fuzzers ont été relancés.

## 1. Les constats, vérifiés dans le code le 28 novembre

| # | Constat de #283 | Où | Vérifié |
|---|---|---|---|
| 1 | L'étiquette BLE est `HMAC(K_tag, fp_R ‖ c_I)`, et seul l'initiateur choisit `c_I`. Le même défi fait revenir les mêmes étiquettes : un appareil qui a au moins un appareil de confiance se suit d'un lieu à l'autre. | `pkg/pairing/ble.go:149` (`bleTag`), `:579` (`hello`) | lecture du code ; preuve de #283 par un test jetable |
| 2 | Les compteurs du PIN (`failed`, `destroyed`, `delay`) vivent dans chaque `PIN`. `PINOnDemand.Get` en crée un neuf dès que le précédent a expiré : 8 essais, 120 s d'attente, et le compte repart de zéro. | `pkg/pairing/pin.go:56`, `ondemand.go:77-87` | lecture du code ; preuve de #283 (40 essais sans arrêt) |
| 3a | PIN factice sur BLE : `pinConfirm` saute `Verify` quand l'essai est factice | `ble.go:697` | lecture du code |
| 3b | PIN factice sur TLS : `end()` (nouveau tirage, appel à l'écran) passe avant `pair_reject` | `exchange.go` | à reproduire |
| 3c | Le suffixe affiché avec la demande de PIN par BLE n'est pas authentifié | `ble.go`, `blePINParams` | lecture du code |
| 3d | Le nom de la suite n'entre pas dans le CI | `exchange.go:333`, `ble.go:683` | lecture du code |
| 3e | Un second appel à `BLEClient.Trusted` rescelle sous la même clé, nonce 0 | `ble.go:871-885` | lecture du code |
| 3f | Demandes de PIN par radio sans limite (question 17) | `ble.go:632` (`pinWanted`) | lecture du code |
| 3g | Audit #156 (question 11) : `transcriptOC`, `oCat`, `lexLarger`, `sidOutput` compilés dans le binaire ; un `Exchange` sert à une seule goroutine, sans que ce soit écrit | `pkg/pake/cpace.go:55-103` | lecture du code |
| 3h | Le dossier, au §2, cite un « §4.4 » qui n'existe pas | dossier, §2, ligne A3 | lecture |

**Le natif ne change pas :** le cœur Go fabrique et lit tous les messages BLE, le natif Android et Windows ne fait que les porter (`ble.go:27`).

**`pkg/pake` ne change pas pour 3c et 3d :** son API n'expose pas les AD (`pake.Params` n'a que `Password`, `CI`, `SID`, `Role`). Les suffixes et la suite iront donc dans le `CI` du chemin par BLE, qui est public et sans donnée stable : un suffixe est tiré à chaque lancement. Un relais qui change un suffixe change alors le générateur, et la confirmation échoue.

## 2. Décisions

Tranchées par le développeur le 28 novembre 2026, toutes comme proposées.

| # | Question | Proposition | Raison |
|---|---|---|---|
| G1 | Version des messages BLE | ✅ **`BLEVersion` 2, sans accepter la 1.** Un appareil en version 1 voit un message mal formé, et rien ne se passe. | La version 1 permet le suivi. Avant la bêta, seuls les appareils du développeur l'ont. |
| G2 | Une demande de PIN pendant un transfert (question du développeur, lot R-2a ; question 9 du dossier) | ✅ **Refusée sans rien afficher**, avec le même refus neutre que lorsqu'aucun PIN ne peut être tiré. | Un PIN tapé pendant un transfert est déjà refusé (`busy`, `PAIR-13`). L'afficher interrompt l'écran pour rien. Le refus neutre ne dit pas qu'un transfert est en cours (`TestBusyIsToldOnlyToAnAuthorizedDevice`). |
| G3 | Les demandes de PIN par radio (question 17) | ✅ **Après 3 demandes refusées ou abandonnées d'affilée, les suivantes sont refusées sans rien afficher, jusqu'à un geste de l'utilisateur.** Le geste est celui qui existe déjà : afficher un PIN, ce qui fait un `Reset` du PIN à la demande (`pkg/api/pin.go:85`). | Sans limite, toute personne à portée radio fait apparaître des demandes à volonté. Le message de l'application qui explique la pause est à faire côté interface (Gemini), dans un second temps. |
| G4 | `pkg/pake`, gelé jusqu'à G4 (constat 3g) | ✅ **Oui, dans la dernière PR du lot**, avec le dossier : les fonctions des vecteurs de test vont dans les fichiers de test, et la doc dit qu'un `Exchange` sert à une seule goroutine. Le calcul ne change pas : les vecteurs B.3 et la comparaison croisée le prouvent. | Le code relu sera celui du dossier envoyé, avec moins de code mort à relire. |

**Ce qui n'est pas une décision**, car c'est la correction proposée par #283 :
- **Constat 1 :** la nouvelle étiquette vaut `HMAC(K_tag, fp_R ‖ c_I ‖ c_R)`. L'initiateur peut toujours la vérifier, puisque `c_R` est dans la même réponse. L'étiquette de l'initiateur (`fp_I ‖ c_R`) ne change pas. Elle ne part qu'après la reconnaissance du répondant, sur un défi `c_I` neuf, et un faux répondant ne l'obtient donc pas.
- **Constat 2 :**
  - les compteurs passent dans `PINOnDemand`, à travers les PIN successifs ;
  - les essais faux s'additionnent jusqu'à 18, soit `MaxSeries` × 3 PIN × 3 essais. Au-delà, `ErrTooManyPINs` ;
  - seuls un appairage réussi ou `Reset` les remettent à zéro ;
  - les séries et les délais continuent d'un PIN à l'autre.

## 3. Les PR

Chaque PR touche `pkg/pairing`, et a donc sa revue de sécurité (`/security-review`).

| PR | Contenu | Tests qui échouent sur l'ancien code |
|---|---|---|
| **G4-1 : BLE, version 2** | Constat 1 ; 3c et 3d pour le chemin BLE (`CI = lv_cat("medXfer-ble-pair-v2", suite, suffixe de I)`, le suffixe que R montre avec la demande ; celui de R n'est pas lié, car le chemin du PIN peut s'ouvrir sans `hello`, `pkg/api/ble.go:371`) ; 3e, une garde sur `Trusted` ; 3a, `Verify` toujours calculé ; G1. Bible §6.6, dossier §3.7. | même défi deux fois, aucune étiquette commune (3 en commun avec 3 appareils de confiance sur l'ancien code) ; un relais qui change un suffixe casse la confirmation ; second appel à `Trusted` refusé ; message en version 1 refusé |
| **G4-2 : le PIN à la demande** | Constat 2 ; 3b, le refus avant `end()` ; G2 ; G3. Plus, venus de l'audit du 29 novembre : CR-09 (« Refuser » libère la place BLE), CR-10 (garde de `Ack`), CR-02 (un verrou par connexion BLE dans le démon), CR-12 (attentes de saisie plafonnées, et la pause de G3 aussi sur le réseau), CR-16 (`trust_commit` à clé fausse). Bible `PAIR-04`, `PAIR-07`, `PAIR-11`, `BLE-07` ; dossier §3.4 à §3.6. | 8 essais, expiration, et ainsi de suite : arrêt à 18 (40 essais sans arrêt sur l'ancien code) ; ordre du refus et de l'appel à l'écran ; demande pendant un transfert sans PIN affiché ; 4ᵉ demande par radio après 3 refus, sans rien afficher |
| **G4-3 : `pkg/pake` et le dossier** | 3g (G4) ; 3d pour le chemin TLS : écrit dans le dossier comme limite connue, à lier avant une seconde suite (changer le `CI` sur TLS changerait le protocole d'appairage) ; 3h ; fuzzers relancés (`FuzzRespondPIN`, `FuzzBLEReceive`, `FuzzFinish`) ; dossier daté, questions 1, 3, 9, 11, 16 et 17 mises à jour. Plus, venus de l'audit du 29 novembre : la question 14 vérifiée ; les avis de la revue interne, présentés comme internes (§6.1 du dossier) ; le relais par BLE comme limite connue (question 19) ; CR-14 en attente de la décision A4 (question 10). | vecteurs B.3 et comparaison croisée toujours verts (rien ne doit changer) |

Chaque PR reste sous 600 lignes hors tests, vérifié par `scripts/pr-size.sh`.

## 4. Essais réels

- **BLE (G4-1), entre l'A57 et le PC, puis l'A57 et le TECNO :**
  - reconnaissance d'un appareil de confiance ;
  - PIN par BLE, puis session sur le Wi-Fi créé ;
  - l'application doit être recompilée, puisque le cœur change ;
  - le développeur fait les gestes (Bluetooth, écrans), l'agent fait les relevés.
- **PIN à la demande (G4-2), par la ligne de commande :**
  - `xfer node` sur le TECNO, un autre appareil qui demande des PIN et en tape de faux ;
  - le compteur tient à travers les expirations ;
  - une demande pendant un transfert n'affiche rien.

## 5. Hors périmètre

- **Le `CI` du chemin TLS :** il ne change pas, car ce serait une nouvelle version du protocole d'appairage (constat 3d, dossier).
- **Les réponses du relecteur externe :** un lot suivra son rapport.
- **Question 14 du dossier** (le renouvellement du mot de passe du réseau sous Windows) : non vérifiée dans #283. Le plan de l'audit du 29 novembre l'a ajoutée à G4-3, qui l'a vérifiée dans le code.
- **Le message de l'application** sur la pause des demandes par radio (G3) : côté interface, après G4-2.

## 6. Risques

| Risque | Parade |
|---|---|
| Un appareil resté en version 1 ne trouve plus les autres par BLE | Recompiler l'application sur l'A57, le TECNO et le PC avant l'essai réel de G4-1 |
| La borne commune bloque un utilisateur honnête qui a raté trois PIN puis laissé expirer le quatrième | 18 essais faux restent beaucoup pour un humain ; afficher un PIN (`Reset`) remet le compte à zéro, comme aujourd'hui après l'arrêt |
| Le refus pendant un transfert (G2) est pris pour une panne | Le refus est le même que « aucun PIN disponible », que l'interface sait déjà dire |
