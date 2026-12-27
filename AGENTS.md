# TheAgent pour macOS

## Préparer et publier une version

Depuis le Mac de signature, utiliser [script/publish.py](script/publish.py).
Partir d’une branche `main` propre. Les contrôles et la préparation acceptent
des commits locaux en avance sur GitHub. Les pousser avant publication.
Laisser le script choisir
le prochain numéro de build et mettre à jour le projet. Remplacer `1.0.13`
par le numéro demandé, sans préfixe `v`.

| Action | Commande |
| --- | --- |
| Vérifier les prérequis | `./script/publish.py 1.0.13 --check` |
| Préparer sans publier | `./script/publish.py 1.0.13 --prepare` |
| Publier sur demande | `./script/publish.py 1.0.13 --publish` |
| Contrôler une version publique | `./script/publish.py 1.0.13 --verify` |

Sans option, seul le contrôle préalable est exécuté. Le script télécharge
les outils Sparkle 2.11.1 si nécessaire, vérifie l’empreinte SHA-256 prévue
et utilise `.build/sparkle/2.11.1/bin/`.

Le paquet est assemblé directement depuis l’archive Xcode. Conserver la
signature explicite des deux services XPC, d’Autoupdate et d’Updater.app
dans `script/release.sh`. Ensuite seulement, signer le framework et l’app.
Vérifier Developer ID et l’horodatage des quatre exécutables avant tout
envoi à Apple. La vérification globale de l’app peut réussir alors que
des utilitaires imbriqués ont encore une signature ad hoc.

**Conserver la même clé de signature Sparkle.** La clé privée reste dans
le Trousseau du Mac de signature, sous le compte dédié
`fr.bouchecousue.theagent.sparkle`. Seule la clé publique `SUPublicEDKey`
figure dans [Support/Info.plist](Support/Info.plist). Si la clé manque ou
ne correspond plus, arrêter la publication et rétablir l’accès à la clé
d’origine. Ne jamais en générer une nouvelle pour reprendre une version.

Depuis la 1.0.11, `--prepare` teste et prépare la version sans publier sur
GitHub. La préparation comprend **trois soumissions à Apple**. Le script
notarise le composant Jamf, puis l’installateur graphique qui l’embarque,
puis une archive ZIP de l’application. Il agrafe le ticket à l’application
extraite, recrée le ZIP final et signe ce ZIP et le flux avec Sparkle.

Réserver `--publish` aux versions dont la publication est demandée. Ce mode
inclut la préparation ou reprend celle qui est déjà validée. Il pousse le
commit et le tag, contrôle le brouillon, publie la version puis vérifie les
téléchargements et le [flux public](https://github.com/bouchecousue/theagent/releases/latest/download/appcast.xml)
avant de synchroniser les deux guides Jamf Pro du wiki. Les six fichiers
attendus sont `TheAgent-<version>.pkg`, `TheAgent-<version>-Jamf.pkg`,
`TheAgent-<version>.zip`, `appcast.xml`, `SHA256SUMS` et `LICENSE`.
Utiliser `--verify` avec le tag local pour contrôler une version publique.

GitHub peut conserver brièvement la redirection vers le flux précédent.
Le contrôle de `latest` réessaie pendant plusieurs minutes avec l’URL exacte
de l’application. Ne pas ajouter de paramètre à l’URL pour valider la version.
Si le délai est dépassé, reprendre la même commande de publication sans
remplacer les fichiers ni recréer le tag.

En cas d’interruption, conserver tout `.build/publish/` et reprendre sur le
même Mac. Si un envoi est incertain, vérifier l’historique Apple avant de
relancer la même commande. Garder les journaux, les références Apple,
les clés privées et leur configuration hors du dépôt. Voir
[Déploiement](docs/DEPLOYMENT.md) pour la reprise et le test sur Mac pilote.

## Procédure historique de notarisation manuelle avant la 1.0.11

Cette procédure décrit les deux PKG de la 1.0.8. Pour toute version avec
Sparkle, utiliser `publish.py` ci-dessus afin de produire également le ZIP
de mise à jour et le flux signés.

Pour la 1.0.8, Apple a accepté deux soumissions avec une **clé d’équipe
App Store Connect**. Soumettre d’abord le composant Jamf, puis l’installateur
graphique qui l’embarque. Utiliser Xcode, XcodeGen et ripgrep (`rg`).

### 1. Vérifier l’accès à Apple avant de compiler

Le dépôt est public. Garder la clé privée `.p8` hors du dépôt et ne jamais
afficher son contenu. Les outils Apple peuvent afficher les chemins, les
identités et les références de soumission. Réserver les sorties brutes à une
session privée et ne publier que les résultats expurgés.

**Retirer `NOTARY_PROFILE` de la session pour utiliser la clé.** Les trois
scripts privilégient le profil du trousseau, même s’il est introuvable.
Si le contrôle Apple réussit, inutile de recréer le profil.

Exécuter les blocs dans une même session zsh privée depuis la racine du
dépôt. Fournir les trois variables via l’environnement ou utiliser un
fichier de configuration local facultatif, réservé à son propriétaire
(`0600`). Ce fichier contient seulement le chemin absolu de la clé, son
Key ID et l’Issuer ID. Ne pas le versionner.

```zsh
set +x
set -euo pipefail
unset NOTARY_PROFILE
cfg="${XDG_CONFIG_HOME:-$HOME/.config}/theagent/notary.plist"
if [[ -z "${NOTARY_KEY:-}${NOTARY_KEY_ID:-}${NOTARY_ISSUER:-}" && -r "$cfg" ]]; then
  NOTARY_KEY=$(plutil -extract keyPath raw -o - "$cfg")
  NOTARY_KEY_ID=$(plutil -extract keyID raw -o - "$cfg")
  NOTARY_ISSUER=$(plutil -extract issuerID raw -o - "$cfg")
fi
: "${NOTARY_KEY:?Chemin du fichier .p8 requis}"
: "${NOTARY_KEY_ID:?Key ID requis}"
: "${NOTARY_ISSUER:?Issuer ID requis}"
[[ -f "$NOTARY_KEY" && -r "$NOTARY_KEY" ]]
export NOTARY_KEY NOTARY_KEY_ID NOTARY_ISSUER
auth=(--key "$NOTARY_KEY" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER")
xcrun notarytool history "${auth[@]}" --output-format json >/dev/null
```

Le Key ID identifie la clé et l’Issuer ID identifie l’émetteur dans
[App Store Connect](https://developer.apple.com/documentation/appstoreconnectapi/generating-tokens-for-api-requests).
Le Team ID de signature est distinct. En cas d’échec, vérifier ces références
et la disponibilité du fichier local avant toute nouvelle soumission.

### 2. Signer et soumettre les deux paquets

Avec `security find-identity -v`, relever les noms exacts des certificats de
l’équipe du projet. Affecter **Developer ID Application** à `SIGNING_IDENTITY`
et **Developer ID Installer** à `INSTALLER_IDENTITY`.
Contrôler la version et le numéro de build dans `project.yml`.
Pour distribuer uniquement les PKG, isoler la création de l’archive dans un
sous-shell afin d’éviter la soumission supplémentaire du ZIP.

```zsh
: "${SIGNING_IDENTITY:?Developer ID Application requis}"
: "${INSTALLER_IDENTITY:?Developer ID Installer requis}"
export SIGNING_IDENTITY INSTALLER_IDENTITY
(
  unset NOTARY_KEY NOTARY_KEY_ID NOTARY_ISSUER
  ./script/release.sh
)
```

Définir `RELEASE_STAMP` avec le nom du dossier horodaté créé par cette
exécution sous `.build/releases/`. Pour une reprise, utiliser le dossier
d’origine et suivre la procédure de reprise dès que les chemins sont définis.

```zsh
: "${RELEASE_STAMP:?Dossier horodaté de cette archive requis}"
export RELEASE_STAMP
dir="$PWD/.build/releases/$RELEASE_STAMP"
export APP_PATH="$dir/TheAgent.xcarchive/Products/Applications/TheAgent.app"
unset PACKAGE_VERSION
info="$APP_PATH/Contents/Info.plist"
version=$(plutil -extract CFBundleShortVersionString raw -o - "$info")
build=$(plutil -extract CFBundleVersion raw -o - "$info")
[[ "$version" == "$(awk '$1 == "MARKETING_VERSION:" {print $2; exit}' project.yml)" ]]
[[ "$build" == "$(awk '$1 == "CURRENT_PROJECT_VERSION:" {print $2; exit}' project.yml)" ]]
jamf="$dir/TheAgent-$version.pkg"
graphique="$dir/TheAgent-$version-Installer.pkg"
[[ ! -e "$jamf" && ! -e "$graphique" ]]
./script/package_jamf.sh
./script/package_installer.sh "$jamf"
```

**Reprise sur un paquet Jamf existant**, comme pour la 1.0.8

1. Vérifier la version dans le fichier `PackageInfo` du paquet décompressé
   avec `pkgutil --expand` et la signature avec `pkgutil --check-signature "$jamf"`.
   Ne pas relancer `package_jamf.sh` sur ce fichier.
2. Si Apple a fourni un identifiant, consulter `xcrun notarytool info "$id" "${auth[@]}"`.
   Si nécessaire, attendre avec `xcrun notarytool wait "$id" "${auth[@]}"`.
   En cas de refus, lire `xcrun notarytool log "$id" "${auth[@]}"` en privé.
3. Seulement si l’envoi n’a pas eu lieu, exécuter
   `xcrun notarytool submit "$jamf" "${auth[@]}" --wait`.
4. Après `Accepted`, ajouter le ticket manquant avec `xcrun stapler staple "$jamf"`.
   Valider ce paquet comme ci-dessous avant de lancer `./script/package_installer.sh "$jamf"`.

### 3. Contrôler les fichiers distribués

Exiger `Accepted` pour **chaque** soumission. Les scripts agrafent les
tickets. Refaire les contrôles sur les deux fichiers finaux, puis sur les
copies téléchargées depuis GitHub après publication.

```zsh
for pkg in "$jamf" "$graphique"; do
  pkgutil --check-signature "$pkg"
  xcrun stapler validate "$pkg"
  spctl --assess --type install --verbose=4 "$pkg"
done
```

| Fichier après agrafage | Nom dans la release GitHub |
| --- | --- |
| `TheAgent-<version>.pkg` | `TheAgent-<version>-Jamf.pkg` |
| `TheAgent-<version>-Installer.pkg` | `TheAgent-<version>.pkg` |

Copier les deux fichiers dans un dossier de distribution séparé. Y lancer
`shasum -a 256 *.pkg > SHA256SUMS` **après** renommage. Joindre `LICENSE`
et `SHA256SUMS`, reporter l’empreinte du paquet Jamf dans les guides français
et anglais du dépôt et du wiki, puis vérifier les téléchargements avec
`shasum -a 256 -c SHA256SUMS`. Voir [Déploiement](docs/DEPLOYMENT.md).
