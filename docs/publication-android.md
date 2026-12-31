# Publication Android et compatibilité Play Store (`com.exansial.medxfer`)

Ce guide résume les règles verrouillées par `#462` (clôture de la décision provisoire J3 du plan J6b) pour garantir que les APK bêta distribués sur GitHub et WhatsApp (`v0.9.0-beta`) se mettent à jour sans désinstallation lorsque l'application passe sur Google Play (compte entreprise Exansial).

## 1. Identifiants de paquets

| Variante | `applicationId` | Clé de signature | Usage |
|---|---|---|---|
| **Release (bêta & Play Store)** | `com.exansial.medxfer` | Clé de publication définitive (hors dépôt) | GitHub Releases, WhatsApp, Google Play |
| **Debug / Profile** | `com.exansial.medxfer.debug` | Clé de débogage Android | Essais quotidiens côte à côte sans toucher le release |

Le `namespace` Android et les `MethodChannel` internes restent `dev.medxfer.app` : ils sont invisibles pour Android et Google Play.

## 2. Clé de publication définitive (une seule fois, par le développeur)

- Créer la clé **hors du dépôt** (par exemple `%USERPROFILE%\.medxfer\exansial-medxfer-release.jks`, PKCS12, RSA 3072 bits, validité 10 000 jours) avec un mot de passe fort géré dans un gestionnaire de mots de passe.
- Faire **au moins deux sauvegardes hors ligne chiffrées** : si cette clé est perdue avant l'import Play App Signing, aucune mise à jour ne pourra s'installer sur les APK déjà distribués.
- Renseigner `app\android\key.properties` (exclu de Git via `.gitignore`) avec `storeFile`, `storePassword`, `keyAlias` et `keyPassword`. **Ne jamais commiter, afficher ni partager** le `.jks` ou `key.properties`.

## 3. Fabrication des paquets signés

Depuis la racine du dépôt (PowerShell) :

```powershell
$env:GOCACHE = 'M:\medxfer-g2a-tmp\go-build'
scripts\package-android.ps1          # APK universel + split arm64 / arm (GitHub & WhatsApp)
scripts\package-android.ps1 -Bundle  # ajoute le bundle .aab pour Google Play
```

Le script :
1. compile et copie `libmedxfer.so` (`android-arm64`, `android-arm`) avec la version de `app/pubspec.yaml` ;
2. génère l'APK **universel** (`arm64-v8a` + `armeabi-v7a`, recommandé pour le partage WhatsApp / Web Share entre téléphones 64 bits et 32 bits) ;
3. génère les APK **split** avec `-Pforce-version-code-ignoring-abi=true`, évitant le décalage automatique `1000 × ABI` qui bloquerait une mise à jour ultérieure par un `.aab` ;
4. vérifie avec `apksigner` que la signature n'est **pas** la clé de débogage et avec `aapt2` que chaque APK porte bien `com.exansial.medxfer` et le `versionCode` exact de `pubspec.yaml`.

## 4. Bascule vers Google Play App Signing (`pepk.jar`)

Lors du premier envoi de l'application sur le compte entreprise Google Play Console (Exansial), **avant** de téléverser le premier `.aab` :

1. Dans **Google Play Console → Intégrité de l'application → Signature d'application par Google Play**, choisir **« Exporter et importer une clé depuis un keystore Java »** (*ne pas* laisser Google générer une nouvelle clé).
2. Télécharger l'outil officiel `pepk.jar` fourni par la console et chiffrer la clé de publication définitive (sans jamais exposer le mot de passe en clair dans un dépôt ou un journal) :
   ```powershell
   java -jar pepk.jar `
     --keystore="CHEMIN\exansial-medxfer-release.jks" `
     --alias="ALIAS_RELEASE" `
     --output="private_key.pepk" `
     --rsa-aes-encryption `
     --encryption-key-path="encryption_public_key.pem"
   ```
3. Importer `private_key.pepk` dans la console, puis supprimer le fichier temporaire `private_key.pepk`.
4. Téléverser `medxfer-<version>-android.aab` avec un `versionCode` strictement supérieur à celui de la bêta (`+11`, `+12`, …). Les utilisateurs des APK GitHub/WhatsApp recevront la mise à jour Play Store sans perdre leur identité ni leurs appareils de confiance.
