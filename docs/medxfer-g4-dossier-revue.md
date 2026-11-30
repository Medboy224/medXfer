# medXfer — Dossier pour la revue cryptographique externe (gate G4)

> Version du 30 novembre 2026, à la fin du lot « Préparation G4 » (#283), qui corrige les constats de la relecture de ce dossier et ceux d'une revue interne (§6.1).
> Première version le 13 octobre 2026, à la fin du jalon J5. Complétée le 2 novembre 2026 (jalon J6d) par le chemin par BLE (§3.7), relié depuis aux radios d'Android et de Windows.
> Destinataire : la personne ou le prestataire chargé de la revue externe de l'appairage par PIN. Une version anglaise peut être fournie dès que le prestataire est choisi.
> Périmètre de la revue (décision D8 du plan J5) :
> - `pkg/pake` ;
> - le chemin P2 dans `pkg/pairing` ;
> - la liaison au canal dans `pkg/securechan` ;
> - les chapitres 6 et 7 de la bible technique ;
> - le chemin par BLE (bible §6.6) : `pkg/pairing/ble.go`, et `Session.Key` dans `pkg/pake`.
>
> La revue conditionne la **publication**, pas la fusion du code.

## 1. Ce que fait le système

medXfer transfère des fichiers entre appareils d'un même réseau local. Avant le premier transfert, deux appareils s'appairent : cela ouvre une **session**. Ils ne gardent l'empreinte de la clé de l'autre que si les deux utilisateurs le demandent (confiance mutuelle, bible §6.5). Les connexions suivantes l'épinglent alors.

Chemins d'appairage (bible §6) :

| Chemin | Principe | Revue |
|---|---|---|
| P1, QR | Le QR porte l'empreinte du montreur et un secret de 128 bits. La caméra sert de canal authentifié. | Hors périmètre : pas de PAKE |
| **P2, PIN** | Le répondant affiche un PIN de 6 chiffres, que l'initiateur saisit. Un PAKE lié au canal TLS prouve la connaissance commune du PIN. Variante « PIN à la demande » : l'appareil choisi dans une liste affiche le PIN quand on le lui demande (§3.6). | **Objet de la revue** |
| P3, confiance mutuelle | Les deux appareils ont déjà la clé de l'autre, et chacun le déclare dans le canal. | Hors périmètre : pas de PAKE |
| **P2 et P3 par BLE** | Deux appareils qui ne sont pas sur le même réseau se trouvent par BLE. L'un crée un réseau, l'autre en reçoit le nom et le mot de passe, chiffrés sous une clé tirée du PIN (CPace sans TLS) ou de la clé de la paire. | **Objet de la revue** (§3.7) |

La **comparaison d'empreintes à l'œil**, qui existait aussi, est retirée (lot « Modèle de confiance », `PAIR-12`) : un premier contact passe toujours par P1 ou P2.

## 2. Modèle de menace

| Attaquant | Capacités | Ce qui doit tenir |
|---|---|---|
| A2, homme du milieu sur le LAN | Intercepte, relaie, modifie et injecte du trafic ; ouvre ses propres sessions TLS avec chaque côté | Il ne peut pas faire appairer les deux appareils honnêtes l'un avec l'autre à travers lui, même en relayant les messages tels quels. Sans le PIN, il ne peut s'appairer avec personne. |
| A3, devineur de PIN | Se connecte autant de fois qu'il veut au répondant | Un seul essai de PIN par connexion, aucun essai hors ligne, et un nombre d'essais borné (§3.5) |
| Observateur des journaux | Lit les journaux et le paquet de diagnostic | Aucun PIN, ISK, `ekm` ou partage n'y apparaît |
| A7, appareil à portée radio (BLE) | Écoute, se connecte, relaie et rejoue des messages BLE, hors du réseau local | Il n'obtient pas le mot de passe du réseau, ne s'appaire pas sans le PIN, et ne peut pas suivre un appareil d'un lieu à l'autre (§3.7) |

**Hors modèle :**
- un attaquant qui **connaît le PIN** : il s'appaire avec chaque côté en son propre nom, avec sa propre clé. C'est inhérent à tout PAKE ;
- un appareil compromis ;
- la sécurité du chemin P1.

## 3. Construction

### 3.1 Canal

- **TLS 1.3 uniquement**, authentification mutuelle :
  - certificats auto-signés, clé ECDSA P-256 par appareil ;
  - empreinte = SHA-256 du `SubjectPublicKeyInfo` ;
  - ALPN `medxfer/1` ;
  - tickets de session désactivés (`SessionTicketsDisabled`), donc pas de reprise de session.
- **Clé inconnue :** la connexion est acceptée en état `UNAUTH`, avec 4 Kio lus au plus et une durée de vie de 30 s. Seuls les messages `pair_*` y passent.
- **Liaison au canal :** `ekm = ExportKeyingMaterial("EXPORTER-medxfer-v1-pair", nil, 32)` (RFC 8446 §7.5), calculé par chaque côté sur sa propre session TLS. Code : `securechan.Conn.ChannelBinding`.

### 3.2 PAKE : CPace `CPACE-RISTR255-SHA512` (draft-irtf-cfrg-cpace-21)

Mode initiateur-répondant. A est l'initiateur, qui saisit le PIN ; B est le répondant, qui l'affiche.

| Entrée | Valeur dans medXfer |
|---|---|
| `PRS` | Le PIN en chiffres ASCII, après normalisation (espaces et tirets retirés), 6 à 8 chiffres |
| `CI` | `lv_cat("medXfer-pair-v1", fp_A, fp_B)` : empreintes de 32 octets lues dans la session TLS, initiateur en premier (brouillon §10.1). Le nom de la suite n'y entre pas (question 18). |
| `sid` | `ekm` (32 octets), propre à la session TLS |
| `ADa`, `ADb` | Vides |
| Groupe | ristretto255 (RFC 9496), via `github.com/gtank/ristretto255` v0.2.0, au-dessus de `filippo.io/edwards25519` v1.1.0 |

**Confirmation de clé** (brouillon §10.4) :
- `mac_key = SHA-512("CPaceMac" ‖ sid ‖ ISK)` ;
- `Ta = HMAC-SHA-512(mac_key, lv_cat(Ya, ADa))` et `Tb = HMAC-SHA-512(mac_key, lv_cat(Yb, ADb))` ;
- chaque tag est comparé en temps constant (`hmac.Equal`).

**Usage de l'ISK :** sur TLS, il ne sert qu'à la confirmation. Il n'est ni exporté ni utilisé pour chiffrer, car le transport reste la session TLS. Le PAKE n'apporte que l'authentification mutuelle des clés TLS par le PIN. Sur BLE (§3.7), où il n'y a pas de TLS, il sert aussi à tirer par HKDF les clés qui chiffrent le réseau et les empreintes : c'est son seul nouvel usage.

### 3.3 Messages (`pkg/pairing`)

Tous circulent dans la session TLS, en état `UNAUTH` :

1. A → B : `pair_pin {suite: "CPACE-RISTR255-SHA512", share: Ya}`
2. B → A : `pair_pin_reply {share: Yb, confirm: Tb}`
3. A → B : `pair_pin_confirm {confirm: Ta, device_name}`, envoyé **seulement si `Tb` est bon**
4. B → A : `pair_accept {device_name, …}`, sinon `pair_reject` avec un motif neutre

Ensuite :
- les deux côtés passent en état `AUTH` ;
- la session est ouverte ; rien n'est enregistré (`PAIR-08`). Une confiance durable passe par la demande de confiance (§3.6).

Les noms des appareils ne circulent qu'après la confirmation : A envoie le sien au message 3, B le sien au message 4.

**Ordre des confirmations (décision D3) :** le répondant confirme le premier. Un initiateur malveillant obtient donc `Tb`, qui lui permet de tester **un** PIN, celui dont il a dérivé `Ya`. La connaissance de `Ya = ya·g'` ne vaut que pour un seul générateur `g'`. C'est la propriété de CPace : une connexion, un essai.

### 3.4 Gestion du PIN (`pairing.PIN`)

- **Tirage :** `crypto/rand.Int(10^n)`, uniforme, sans biais modulo (`PAIR-01`).
- **Validité :** 120 s, pour un seul appairage réussi (`PAIR-02`).
- **Comptage des essais :** un essai est **réservé avant la réponse** du répondant et compte dès l'envoi de `pair_pin_reply`, que l'initiateur confirme ensuite ou non. Des connexions simultanées ne peuvent pas obtenir plus de 3 essais sur un même PIN.
- **Destruction :** après 3 essais ratés, le PIN est détruit et un nouveau est affiché.
- **Délai :** après une série de 3 PIN détruits d'affilée, un délai de 30 s s'applique, doublé à chaque série et plafonné à 10 min. Un appairage réussi le remet à zéro (`PAIR-04`, D5).
- **Arrêt :** après **2 séries** de 3 PIN détruits d'affilée, le PIN est verrouillé et l'attente du répondant s'arrête (`ErrTooManyPINs`), y compris pour un QR offert en même temps. L'utilisateur doit relancer l'appairage (#105).
- **Borne des essais :** une attente admet au plus 18 essais commencés. Ils sont comptés dès `begin`, ce qui fait tenir la borne même quand plusieurs connexions essaient à la fois.
- **Ordre du refus :** sur un essai refusé, `pair_reject` part avant la fin de l'essai. La destruction du PIN, le tirage du suivant et son affichage ne retardent donc pas la réponse, et un PIN factice répond dans le même temps (#283).
- **Aucun essai disponible** (PIN épuisé, délai en cours, PIN déjà utilisé, PIN expiré) : le répondant **joue l'échange sur un PIN factice** tiré au hasard. L'initiateur reçoit `pair_pin_reply` puis `pair_reject`, exactement comme pour un mauvais PIN (`PAIR-07`).
- **Refus immédiats, sans essai compté :** une suite inconnue, ou un PIN qui n'est pas offert sur cette écoute. Ils ne révèlent rien du PIN.

### 3.5 Borne sur la devinette en ligne

Chaque essai porte sur un PIN tiré à neuf, avec une probabilité de succès de 10⁻⁶ pour 6 chiffres.

Une attente du répondant (un `xfer pair --pin`, un `xfer send --pin`, ou un « Show a PIN ») admet au plus 2 séries × 3 PIN × 3 essais = **18 essais**, soit une probabilité de succès de **1,8 × 10⁻⁵ au plus**. Au-delà, l'attaquant a besoin que l'utilisateur relance l'appairage, ce que les messages d'arrêt découragent de faire sans réfléchir.

### 3.6 PIN à la demande et confiance mutuelle (lot « Modèle de confiance »)

Ces ajouts n'apportent **aucune cryptographie** : ce sont des messages dans un canal TLS déjà établi, avant ou après le PAKE inchangé.

- **PIN à la demande** (`PAIR-11`) : A envoie `pair_pin_wanted` ; B affiche un PIN et répond `pair_pin_ready` ; l'échange P2 suit sur la **même** connexion, à partir de `pair_pin`. Tant que le PIN est valable, chaque nouvelle demande reçoit le même PIN, avec ses essais et ses délais. Après les 2 séries de PIN détruits, aucune demande ne fait plus tirer de PIN tant que l'utilisateur ne relance pas.
  - **La borne tient d'un PIN à l'autre** (#283) : quand un PIN expire ou est refusé, ses essais, ses séries et son délai passent au suivant. Avant, chaque PIN neuf repartait de zéro : 8 essais, 2 minutes d'attente, et ainsi de suite, soit environ 240 essais par heure. Seuls un appairage réussi ou un nouvel affichage par l'utilisateur remettent le compte à zéro.
  - **Demandes sans réponse** (décision G3) : après 3 PIN tirés à la demande puis refusés ou laissés expirer sans aucun essai, plus aucun PIN n'est tiré à la demande, par TLS comme par BLE, jusqu'à ce que l'utilisateur en affiche un.
  - **Pendant un transfert** (décision G2) : une demande est refusée sans rien afficher. Le demandeur reçoit le refus neutre d'un PIN indisponible, qui ne dit pas qu'un transfert a lieu.
  - **Attentes de saisie :** 2 connexions au plus attendent à la fois que le PIN soit tapé. Chacune garde une place de la porte d'admission (`LIM-01`) jusqu'à 2 minutes.
- **Confiance mutuelle** (`PAIR-09`, `PAIR-10`) : dans une session authentifiée par P1, P2 ou P3, `trust_offer` → `trust_accept` (ou `trust_decline`) → `trust_commit`. Chaque côté n'écrit la clé de l'autre qu'après son propre oui : l'offrant à l'envoi du commit, l'autre à sa réception. Un `trust_accept` ou un `trust_commit` non sollicité est ignoré. Le chemin P3 exige en plus que chaque côté déclare, à chaque session, avoir l'autre dans sa liste (`trusts_you`).

### 3.7 Chemin par BLE (jalon J6d, bible §6.6)

Deux appareils qui ne sont pas sur le même réseau se trouvent par BLE. L'un crée un réseau Wi-Fi (un groupe Wi-Fi Direct, un point d'accès local) ; l'autre en reçoit par BLE le nom et le mot de passe, chiffrés, et le rejoint. La session s'ouvre ensuite en TLS, sur ce réseau. Il n'y a **pas de TLS sous BLE** : c'est la différence avec le reste du dossier.

La spécification complète est au §6.6 de la bible : format, tableau des messages, déroulement, exigences `BLE-01` à `BLE-12`. Sont résumés ici les choix cryptographiques.

**Primitives.** Rien de nouveau : CPace tel que ci-dessus, HMAC-SHA-256, HKDF-SHA-256 (`crypto/hkdf`) et AES-256-GCM (`crypto/cipher`), de la bibliothèque standard de Go. Notations :
- `I` : l'initiateur, client GATT, celui qui touche l'autre appareil ;
- `R` : le répondant, serveur GATT ;
- `K_AB` : la clé de reconnaissance de 32 octets de la paire, échangée dans `trust_commit` (question 10) ;
- `c_I`, `c_R`, `n_I`, `n_R` : 16 octets aléatoires, neufs à chaque échange.

**Reconnaissance.** L'annonce ne porte que l'UUID du service : un PC Windows ne peut rien y mettre d'autre (sonde WP-D.0).
- I envoie un défi `c_I`.
- R répond par 16 étiquettes `HMAC-SHA-256(K_tag, fp_R ‖ c_I ‖ c_R)[:8]`, une par appareil de confiance (`K_tag = HKDF(K_AB, "medXfer-ble-v2 tag")`), complétées par des octets aléatoires, dans un ordre aléatoire. Il y joint le suffixe du nom générique, tiré à chaque lancement, et son propre défi `c_R`, neuf à chaque réponse.
- `c_R` entre dans les étiquettes depuis la version 2 des messages (#283) : avec `c_I` seul, choisi par celui qui interroge, le même défi envoyé deux fois faisait revenir les mêmes étiquettes, et un appareil se suivait d'un lieu à l'autre. La version 1 est refusée.

**Appareil de confiance mutuelle** (P3 par BLE) :
- `K_i2r ‖ K_r2i = HKDF-SHA-256(K_AB, sel = c_I ‖ c_R, "medXfer-ble-v2 trusted" ‖ fp_I ‖ fp_R, 64)` ;
- I envoie `HMAC-SHA-256(K_tag, fp_I ‖ c_R)[:8]`, qui ne fait que désigner la paire, et sa demande chiffrée sous `K_i2r` ;
- R répond, chiffré sous `K_r2i`, par le réseau.

Le déchiffrement authentifie chaque côté, sur un défi qu'il a lui-même tiré.

**Appareil inconnu** (P2 par BLE) : CPace en mode initiateur-répondant, avec :
- `PRS` : le PIN ;
- `CI` : `lv_cat("medXfer-ble-pair-v2", suite, suffixe de I)`, **sans les empreintes**. La suite est celle du message `pin` ; le suffixe est celui que R montre avec la demande. Un relais qui change l'un ou l'autre casse la confirmation (#283). Les AD restent vides : l'API de `pkg/pake` ne les expose pas ;
- `sid` : `n_I ‖ n_R`, échangés juste avant (brouillon §10.9) ;
- AD vides ;
- même confirmation (§3.2), et R confirme le premier.

Puis `K_i2r ‖ K_r2i = HKDF-SHA-256(ISK, sel vide, "medXfer-ble-v2 pin", 64)`. Avec `Ta`, I envoie chiffrés son empreinte et sa demande ; R répond, chiffrés, par son empreinte et le réseau.

**Chiffrement.** AES-256-GCM. Le nonce est le compteur des messages chiffrés sous cette clé, à partir de 0, et ne circule pas ; l'AD est `version ‖ type`. Chaque clé est neuve à chaque échange et ne sert que dans un sens, pour un ou deux messages.

**Sur le Wi-Fi.** Celui qui rejoint le réseau épingle l'empreinte du créateur, comme le QR (P1). Sur le chemin du PIN, il envoie `pair_ble`. Le créateur n'accepte que l'empreinte que BLE vient d'authentifier, une fois, dans les 2 minutes. **Un seul PIN** sert au réseau et à l'appairage, avec **un seul compteur d'essais**, partagé avec le PIN sur TLS : la borne du §3.5 ne change pas.

**Pourquoi les empreintes ne sont pas dans le CI.** Le brouillon préfère les identités dans le CI (§10.1). Mais elles devraient alors circuler en clair avant l'échange, et une empreinte ne change jamais : n'importe qui à portée radio pourrait suivre un appareil d'un lieu à l'autre en demandant un PIN. Elles circulent donc chiffrées, juste après la confirmation, sous une clé que seul un côté qui avait le PIN peut tirer de l'ISK.

## 4. Correspondance avec le brouillon 21

| Brouillon | Code |
|---|---|
| A.1.1 `prepend_len` (LEB128), A.1.3 `lv_cat` | `pkg/pake/cpace.go` : `prependLen`, `lvCat`, `LVCat` |
| A.2 `generator_string`, avec un bourrage de zéros pour `s_in_bytes = 128` | `generatorString` |
| §8.3 `calculate_generator` : `element_derivation(SHA-512(gen_str))` | `calculateGenerator`, puis `SetUniformBytes` (RFC 9496 §4.3.4), dans `group.go` |
| §8.3 tirage du scalaire : 32 octets, bits au-delà du 252ᵉ mis à zéro, scalaire nul refusé | `sampleScalar` (`group.go`) |
| §7.2 `scalar_mult_vfy`, refus si `K = G.I` ; part de longueur ≠ 32 refusée | `scalarMultVfy`, `cpace.Finish` |
| A.3.4 `transcript_ir`, §7.2 `ISK = H(lv_cat(DSI‖"_ISK", sid, K) ‖ transcript)` | `cpace.Finish` (le message de A d'abord), `iskOf` |
| §10.4 confirmation | `cpace.Finish` (`mac_key`), `tag`, `Session.Verify` |
| A.3.1, A.3.2, A.3.4, A.3.6, §10.6 : fonctions qui ne servent qu'aux vecteurs (`lexLarger`, `oCat`, `transcriptIR`, `transcriptOC`, `sidOutput`) | `pkg/pake/draft_test.go`, hors du code de production |

**Écarts connus avec le brouillon :** aucun.
- Le `sid` vient du protocole englobant (exporteur TLS) au lieu d'être tiré par l'un des côtés. Le brouillon le permet ; le `sid` est ici unique par session TLS.
- Les AD sont vides. Les identités passent par le CI.

**Seul fichier dépendant de la bibliothèque de groupe :** `pkg/pake/group.go` (décision D9). Toute la logique du protocole est écrite dans `cpace.go`, sans arithmétique de corps ni de groupe (`PAIR-06`, reformulée à la gate G1).

**Modifications de `pkg/pake` depuis la version relue par l'audit du 18 octobre (question 11) :**
- **J6d :** la méthode `Session.Key(info, n)`, soit `HKDF-SHA-256(ISK, sel vide, info, n)` (`crypto/hkdf`), pour le chemin par BLE (§3.7) ;
- **lot « Préparation G4 »** (décision G4 de son plan) : les fonctions des seuls vecteurs de test passent dans `draft_test.go`, et la doc d'`Exchange` dit qu'il ne sert qu'à un échange, sans appels simultanés (question 11).

Aucun calcul ne change :
- les vecteurs B.3 et la comparaison croisée passent sans changement ;
- les symboles de `pkg/pake` liés dans `xfer` sont les mêmes avant et après (`go tool nm`).

## 5. Tests

| Fichier | Vérifie |
|---|---|
| `pkg/pake/pake_test.go` : `TestDraftAppendixA` | Annexe A : fonctions de chaîne et transcriptions |
| `pkg/pake/pake_test.go` : `TestDraftAppendixB3`, `TestDraftScalarMultVfy` | Annexe B.3 **octet pour octet** : générateur, Ya, Yb, K, ISK (IR et OC), `sid_output` ; entrées invalides de B.3.11. Vecteurs extraits automatiquement du texte du brouillon (`vectors_b3_test.go`). |
| `pkg/pake/xcheck_test.go` | **Comparaison avec une autre implémentation**, `the-sarge/cpace` v0.1.3, calculée une seule fois sur 32 entrées aléatoires (longueurs variées, AD vides) : générateur, parts, K, ISK, **Ta et Tb** identiques. Plus les tags des entrées B.3, que le brouillon ne donne pas. Aucune dépendance (D7). |
| `pkg/pake/pake_test.go` : `TestConfirmation`, `TestBadShares`, `TestErrorsHoldNoSecret`, `FuzzFinish` | Mauvais PIN, autre `ekm`, autres identités, même rôle deux fois, parts altérées ou trop courtes, erreurs sans secret, fuzzing des parts : environ 1 million d'exécutions de `FuzzFinish` en 60 s le 30 novembre 2026, sans défaut trouvé |
| `pkg/securechan/channelbinding_test.go` | Même `ekm` aux deux bouts ; deux connexions, deux valeurs ; à travers un relais, deux valeurs différentes |
| `pkg/pairing/pin_test.go` | Appairage complet ; mauvais PIN ; destruction après 3 échecs (4ᵉ essai refusé, même avec l'ancien PIN exact) ; PIN épuisé indiscernable d'un mauvais PIN ; essai abandonné compté ; **relais MITM** (refusé des deux côtés, essai compté) ; suite inconnue ; expiration ; délai doublé et plafonné ; essais réservés ; tirage et saisie |
| `pkg/pairing/ondemand_bound_test.go` (#283) | La borne de 18 essais tient d'un PIN à la demande à l'autre, quelles que soient les expirations ; pause après 3 demandes sans réponse, et un essai, même faux, compte comme une réponse ; un arrêt tient après un refus ; 2 attentes de saisie au plus |
| `pkg/pairing/pin_test.go` : `TestRefusalGoesBeforeTheNextPIN` (#283) | Le refus part avant l'affichage du PIN suivant |
| `pkg/pairing/pin_fuzz_test.go` : `FuzzRespondPIN` | Suite, part et trame de confirmation quelconques : jamais de panique, jamais d'appairage. Environ 88 000 exécutions en 90 s le 30 novembre 2026, sans défaut trouvé. |
| `pkg/api/pin_demand_test.go` (#283) | Pendant un transfert, une demande de PIN n'affiche rien ; les attentes de saisie plafonnées ; une seule étape à la fois sur une connexion BLE (détecteur de courses) |
| `pkg/api/pin_test.go`, `pkg/api/pin_secrets_test.go` | Appairage entre deux daemons ; échec sans détail ; **ni PIN ni blob de taille de clé** dans le journal et les événements, après un essai faux puis un bon (vérifié par mutation) |
| `cmd/xfer/pair_test.go`, `cmd/xfer/oneshot_test.go` | Ligne de commande et envoi ponctuel par PIN |

**Essai réel du 13 octobre 2026**, entre un PC Windows et un téléphone Android (Termux), en Wi-Fi :
- appairage dans les deux sens ;
- 3 PIN faux, puis un nouveau PIN, l'ancien PIN exact étant refusé ;
- envoi ponctuel par PIN dans les deux sens, fichiers identiques au SHA-256 près.

**Chemin par BLE (§3.7)**, `pkg/pairing/ble_test.go` et `pkg/pake/pake_test.go` :

| Test | Vérifie |
|---|---|
| `TestKey` | Les deux côtés tirent la même clé de l'ISK ; une autre pour un autre usage, une autre exécution, un mauvais PIN |
| `TestBLETrusted`, `TestBLETrustOneSided` | Reconnaissance et demande entre appareils de confiance mutuelle ; refus quand un côté a oublié l'autre (`PAIR-09`) |
| `TestBLEHelloTags` | Toujours 16 étiquettes, neuves à chaque défi, avec 0, 1 ou 17 appareils de confiance ; un inconnu n'y reconnaît rien |
| `TestBLEReplay` | Une demande enregistrée refusée dans un autre échange, et après la minute du défi |
| `TestBLEPIN`, `TestBLEWrongPIN`, `TestBLEDecoy` | Appairage par le PIN, PIN consommé ; 3 mauvais PIN détruisent le PIN ; PIN expiré joué sur un PIN factice, indiscernable |
| `TestBLEAndTLSShareAttempts` | **Un seul compteur** : 2 mauvais PIN sur TLS et 1 par BLE détruisent le PIN |
| `TestBLERelayChangesNonce`, `TestBLETampered` | Un relais qui change un nonce casse la confirmation ; un message modifié, coupé, allongé ou d'un autre type est refusé |
| `TestBLESameChallengeGivesNewTags`, `TestBLESuffixChangedByARelay`, `TestBLETrustedOnce` (#283) | Le même défi envoyé deux fois ne donne aucune étiquette commune ; un relais qui change le suffixe de la demande casse la confirmation ; une seule demande par échange de confiance |
| `TestBLENothingStableInClear` | Aucune empreinte, aucun nom ni mot de passe de réseau en clair dans les messages |
| `TestBLEOnePINRequest`, `TestBLEStalePINRequest`, `TestBLERefusalFreesTheRequest` | Une seule demande de PIN à la fois ; « Refuser », qui libère la place ; une connexion perdue ne garde pas l'écran |
| `TestBLEAckBeforeAnyExchange`, `TestTrustCommitWithABadKeyWritesNothing` (#283) | Un accusé de réception avant tout échange est refusé ; un `trust_commit` dont la clé n'a pas 32 octets n'enregistre rien |
| `FuzzBLEReceive` | Messages quelconques, dans n'importe quel ordre : jamais de panique, jamais de demande authentifiée. Environ 1,6 million d'exécutions en 60 s le 30 novembre 2026, sans défaut trouvé. |
| `pkg/api/ble_test.go` : `TestBLEByPINThenPairBLE`, `TestPairBLEWithoutBLEIsRefused`, `TestBLEPINRefused` | Le chemin du PIN entre deux daemons, jusqu'à la session par `pair_ble` ; rien d'écrit (`PAIR-08`) ; **ni le mot de passe du réseau ni le PIN dans le journal**, même écrits par une ligne maladroite ; `pair_ble` sans BLE refusé ; « Refuser » arrête la demande. |

**Essais réels du lot « Préparation G4 »**, sur les appareils du développeur :
- **29 novembre 2026, chemin par BLE en version 2** :
  - deux appareils de confiance, un téléphone Android et un PC Windows, se reconnaissent par leurs étiquettes, puis ouvrent une session sur le réseau créé ;
  - deux téléphones sans confiance s'appairent par un PIN échangé par BLE ;
  - un mauvais PIN est refusé.
- **30 novembre 2026, PIN à la demande** (un PC Windows ; un téléphone Android et la ligne de commande dans Termux) :
  - appairage par un PIN tiré à la demande ;
  - 3 demandes refusées, puis une 4ᵉ refusée sans rien afficher ; afficher un PIN lève la pause ;
  - une demande pendant un transfert n'affiche rien, et le transfert continue.

**Reproduire :** `go test ./pkg/pake ./pkg/pairing ./pkg/securechan ./pkg/api` ; `go test -run XXX -fuzz FuzzRespondPIN ./pkg/pairing` ; `go test -run XXX -fuzz FuzzBLEReceive ./pkg/pairing` ; `go test -run XXX -fuzz FuzzFinish ./pkg/pake`.

## 6. Limites connues et questions pour la revue

1. **Fenêtre d'appairage bornée.** Chaque PIN tiré à nouveau repousse la fin de l'attente, mais l'attente s'arrête après 2 séries de PIN détruits (#105, §3.4). Depuis #283, la borne tient aussi d'un PIN à la demande au suivant (§3.6) : avant, un PIN tiré après une expiration repartait de zéro. **Ce plafond de 18 essais par attente vous paraît-il suffisant ?**
2. **Ordre des confirmations.** Le répondant confirme le premier (§3.3). **Confirmez-vous qu'il ne donne rien de plus qu'un essai en ligne par connexion ?**
3. **PIN factice.** Sans essai disponible, le calcul est le même (CPace complet sur un PIN aléatoire). Seules quelques différences de temps restent possibles, liées à l'état interne : un verrou et l'accès au PIN. Deux différences plus grandes sont corrigées depuis #283 : sur TLS, le refus part avant la fin de l'essai, qui peut tirer et afficher un autre PIN (§3.4) ; sur BLE, la confirmation est vérifiée même sur un PIN factice. **Une différence de temps mesurable révélerait-elle encore l'état du compteur ?**
4. **Effacement des secrets.** Le scalaire, l'ISK et `mac_key` ne sont pas effacés explicitement : Go ne le garantit pas, à cause du ramasse-miettes et des copies. **Est-ce acceptable pour des secrets éphémères de ce type ?**
5. **Noms d'appareils.** Ils ne sont pas authentifiés au-delà de la clé. Ce sont des libellés, que l'appareil distant pourrait fixer à n'importe quelle valeur, y compris le nom d'un autre appareil. Seule l'empreinte affichée identifie l'appareil.
6. **Limitation des connexions non authentifiées (LIM-01)** : 16 simultanées, 5 nouvelles par minute et par IP. Question ouverte côté produit : issue #93. Depuis #283, 2 connexions au plus attendent à la fois la saisie d'un PIN à la demande (§3.6) : sans ce plafond, 16 d'entre elles, gardées chacune jusqu'à 2 minutes, bloquaient tout appairage.
7. **Brouillon, pas encore RFC.** Le brouillon 21 attend l'éditeur RFC. Une révision des vecteurs à la publication serait vérifiée par les mêmes tests.
8. **Bibliothèque de groupe.** `gtank/ristretto255` est épinglée dans `go.sum`. Sa revue est hors périmètre, mais **un avis sur ce choix est bienvenu**.
9. **PIN à la demande** (§3.6). N'importe quel appareil du réseau peut faire afficher un PIN sur un appareil qui écoute. Il n'obtient pas d'essai de plus (même PIN tant qu'il est valable, borne du §3.5), mais il peut le faire apparaître à l'écran sans y avoir été invité. Depuis #283, trois limites s'y ajoutent (§3.6) : rien ne s'affiche pendant un transfert ; après 3 demandes sans réponse, plus aucun PIN n'est tiré jusqu'à un geste de l'utilisateur ; 2 attentes de saisie au plus. **Ce comportement, inspiré de l'association par saisie de code du Bluetooth, vous paraît-il acceptable ?**
10. **Étiquettes de reconnaissance** (bible `DISC-11`). Une fois la confiance mutuelle établie, chaque appareil annonce `HMAC-SHA-256(K_AB, label ‖ fp ‖ période de 10 min)[:8]`, avec une clé de 32 octets échangée dans `trust_commit`, donc dans un canal déjà authentifié. HMAC vient de la bibliothèque standard de Go. Le but : qu'un appareil de confiance reconnaisse l'autre dans la découverte, sans qu'un tiers puisse relier deux annonces. Comme en BLE (question 16), une annonce porte toujours 16 étiquettes : les places libres sont prises par `HMAC-SHA-256(K_pad, période ‖ i)[:8]`, et l'ensemble est trié. `K_pad = HKDF-SHA-256(secret local de l'appareil, info "medXfer-pad-v2")`. Le secret local fait 32 octets aléatoires, ne quitte jamais l'appareil, et change avec une nouvelle identité (bible `ID-07`). `K_pad` est donc secrète, et la même d'un lancement à l'autre : un redémarrage dans la période ne distingue pas les vraies étiquettes, qui restent, de celles qui changeraient. La période précédente et la suivante sont acceptées. Avant #394, `K_pad` était tirée de la clé privée ECDSA de l'appareil, ce que la revue interne (§6.1) déconseillait ; elle vient maintenant du secret local (décision A4 du plan de l'audit du 29 novembre). **8 octets et 10 minutes vous paraissent-ils suffisants contre le suivi ?**
11. **Remarques de l'audit externe du 18 octobre 2026** (#156), sur `pkg/pake`. Le paquet est resté gelé jusqu'au lot « Préparation G4 », qui les traite ainsi (§4) :
    - **Le champ `finished` de `cpace` n'est pas protégé par un verrou.** La doc d'`Exchange` dit maintenant qu'un échange ne sert qu'une fois, sans appels simultanés. Dans `pkg/pairing`, chaque échange vit dans une seule fonction. Seul celui de l'initiateur par BLE est gardé d'une étape à l'autre, dans un `BLEClient` dont le démon fait passer les étapes une à une, sous un verrou par connexion (#283).
    - **`Session` garde l'ISK (champ `isk`).** `Session.Key` en tire les clés du chemin par BLE (§3.7), après la confirmation : l'ISK doit donc rester. Il n'est ni exporté ni journalisé.
    - **Les fonctions des seuls vecteurs de test** (`lexLarger`, `oCat`, `transcriptIR`, `transcriptOC`, `sidOutput`) sont dans `draft_test.go`. Le lieur de Go les écartait déjà de `xfer` (§4) ; elles sortent maintenant du code de production, que la revue lit.

    **Reste-t-il un point à corriger avant la publication ?**
12. **CPace sans TLS, empreintes hors du CI** (§3.7). Le CI ne porte qu'une étiquette, le `sid` est fait des deux nonces, et les empreintes passent ensuite chiffrées sous une clé tirée de l'ISK. **Cela donne-t-il la même garantie que des empreintes dans le CI, contre un homme du milieu et contre un partage de clé avec un tiers ?**
13. **Clés tirées de l'ISK.** `mac_key = SHA-512("CPaceMac" ‖ sid ‖ ISK)` pour la confirmation, et `HKDF-SHA-256(ISK, "medXfer-ble-v2 pin")` pour le chiffrement. **Cette séparation des clés vous paraît-elle suffisante ?**
14. **Chemin de confiance sans confidentialité persistante.** Les clés sont tirées de `K_AB`, statique, et des deux défis. Qui obtiendrait `K_AB` plus tard lirait le mot de passe d'un réseau enregistré, déjà arrêté et jamais réutilisé.
    - **Le mot de passe est neuf à chaque réseau, vérifié dans le code :**
      - sous Windows et Linux, `drawNetwork` (`app/lib/platform/hotspot.dart`) tire à chaque démarrage 12 caractères sur un alphabet de 32, soit 60 bits, par `Random.secure()` ;
      - le groupe Wi-Fi Direct d'Android fait de même, par `SecureRandom` (`WifiDirectGroup.kt`).
    - **Le point d'accès local d'Android** (`LocalOnlyHotspot`) a un mot de passe choisi par Android, que medXfer ne contrôle pas.

    **Faut-il ajouter un échange X25519 (`crypto/ecdh`, bibliothèque standard) ?**
15. **AES-GCM à nonce compté et implicite**, sous des clés neuves à chaque échange, un sens par clé. Depuis #283, le démon fait passer les étapes d'une connexion BLE une à une, sous un verrou par connexion : deux étapes lancées en même temps par l'application ne peuvent plus sceller deux messages sous la même clé et le même nonce. **Une objection ?**
16. **Suivi par BLE.** Un inconnu voit l'UUID tant que l'application cherche ou attend un appareil, et le suffixe tiré à chaque lancement : il peut relier les annonces d'un appareil pendant un lancement, pas au-delà. Les étiquettes sont toujours 16, tronquées à 8 octets, et ne servent qu'à désigner une clé. Depuis la version 2 des messages (#283), elles dépendent aussi du défi du répondant. Avant, le même défi envoyé deux fois faisait revenir les mêmes étiquettes, et un appareil qui avait au moins un appareil de confiance se suivait d'un lieu à l'autre. **Ce niveau vous paraît-il acceptable ?**
17. **Demande de PIN par radio.** La question 9 s'étend à toute personne à portée Bluetooth, hors du réseau. L'appareil montre la demande avec le suffixe du demandeur et un bouton « Refuser », une demande à la fois. Depuis #283 :
    - « Refuser » libère la place de la demande ;
    - après 3 demandes sans réponse, par BLE comme par le réseau, plus aucun PIN n'est tiré jusqu'à un geste de l'utilisateur (§3.6).

    **Ces limites vous paraissent-elles suffisantes ?**
18. **La suite hors du CI sur TLS.** Sur TLS, le nom de la suite, porté par `pair_pin`, n'entre pas dans le CI (§3.2).
    - Avec une seule suite, il n'y a rien à rétrograder : une suite inconnue est refusée.
    - Avant d'en ajouter une seconde, il faudra la lier. Cela change le CI, donc le protocole d'appairage : ce sera une nouvelle version (`medXfer-pair-v2`).
    - Sur BLE, la suite est déjà dans le CI (§3.7).

    **Une objection à reporter ce lien à la seconde suite ?**
19. **Relais par BLE.** Deux radios reliées par un tunnel peuvent faire croire à un appareil que l'autre est à portée Bluetooth.
    - L'attaquant n'obtient aucun secret : sans le PIN ni `K_AB`, il ne déchiffre et ne modifie rien.
    - La session TLS qui suit authentifie les deux clés de bout en bout.
    - Il ne fait qu'étendre la portée d'un appairage que les deux utilisateurs mènent eux-mêmes.

    C'est une limite connue, sans parade prévue.

### 6.1 Avis d'une revue interne (29 novembre 2026)

Une revue cryptographique interne au projet a répondu aux 17 premières questions le 29 novembre 2026, sur le code de `main` à cette date. **Elle ne remplace pas la revue externe** (gate G4). Ses avis sont donnés ici pour que la revue externe sache ce qui a déjà été examiné, et ce qui en a été fait.

| Question | Avis de la revue interne | Suite donnée |
|---|---|---|
| 1 | Suffisant, à condition que la borne tienne d'un PIN à la demande au suivant | Corrigé (#283) |
| 2 | Confirmé : un essai par connexion | — |
| 3 | Le temps de réponse révélait l'état du compteur, jamais le PIN | Corrigé sur TLS et sur BLE (#283) |
| 4 | Acceptable pour des secrets éphémères | — |
| 5 | Correct ; enlever aussi les caractères de contrôle des noms qu'affiche la ligne de commande | Fait (lot D de l'audit, #389) : un nom de la découverte n'est retenu que s'il a la forme d'une étiquette DNS, et le nom du pair est nettoyé là où `pkg/pairing` le lit (bible `DISC-07`) |
| 6 | Saturation possible par des connexions qui attendent la saisie d'un PIN | Attentes plafonnées à 2 (#283) |
| 7 | Acceptable | — |
| 8 | Acceptable ; à remplacer si une implémentation maintenue apparaît | — |
| 9 | Acceptable, avec un refus pendant un transfert et une pause après les refus | Fait (#283) |
| 10 | 8 octets et 10 minutes suffisent ; préférer à `K_pad` un secret local à part | Fait (A4, #394) : `K_pad` est tiré du secret local (`ID-07`) |
| 11 | Appliquer la décision G4 | Fait (§4, question 11) |
| 12 | Mêmes garanties contre un homme du milieu et un partage de clé ; reste le relais par BLE | Limite connue (question 19) |
| 13 | Séparation suffisante | — |
| 14 | Risque limité si le mot de passe est neuf à chaque réseau ; X25519 non bloquant | Vérifié (question 14) |
| 15 | Pas d'objection, si deux étapes ne peuvent pas sceller sous le même nonce | Corrigé (#283) |
| 16 | Suivi possible avec la version 1 ; acceptable avec la version 2 | Corrigé (#283) |
| 17 | Une limite de plus est nécessaire, et « Refuser » doit libérer la place | Fait (#283) |

## 7. Références

- [draft-irtf-cfrg-cpace-21](https://datatracker.ietf.org/doc/draft-irtf-cfrg-cpace/)
- [RFC 9496](https://www.rfc-editor.org/rfc/rfc9496) (ristretto255) ; [RFC 8446 §7.5](https://www.rfc-editor.org/rfc/rfc8446#section-7.5) (exporteurs TLS) ; [RFC 5869](https://www.rfc-editor.org/rfc/rfc5869) (HKDF, chemin par BLE)
- Plan du jalon J6d, avec la sonde BLE : [medxfer-plan-j6d.md](medxfer-plan-j6d.md)
- Bible technique, chapitres 6 (appairage) et 7 (canal) : [medxfer-bible-technique-v8.md](medxfer-bible-technique-v8.md)
- Veille de la gate G1 : [medxfer-g1-pake.md](medxfer-g1-pake.md)
- Plan du jalon J5 : [medxfer-plan-j5.md](medxfer-plan-j5.md)
