# Déploiement de TheAgent

## Installer et mettre à jour TheAgent

Pour une première installation, utilisez le PKG graphique ou le PKG Jamf Pro. Les Mac équipés d’une version antérieure à la 1.0.11 doivent aussi passer par un PKG pour recevoir la première version avec Sparkle.

À partir de la 1.0.11, ouvrez **Données et confidentialité → Mises à jour de TheAgent**. Cliquez sur **Rechercher des mises à jour…** pour lancer une recherche ponctuelle. La recherche quotidienne est désactivée par défaut. Si vous l’activez, vous pouvez aussi choisir d’installer les mises à jour en quittant TheAgent. macOS peut demander l’accord d’un administrateur.

Sparkle 2.11.1 consulte le [flux signé sur GitHub](https://github.com/bouchecousue/theagent/releases/latest/download/appcast.xml). Le flux indique le numéro de build et l’adresse du ZIP de la version proposée. TheAgent vérifie les signatures du flux et du ZIP avant l’extraction. Cette recherche ne transmet aucun diagnostic à GitHub.

Pour réserver les mises à jour à Jamf Pro, déployez le profil distinct [TheAgent-Disable-Updates.mobileconfig](../deploy/mdm/TheAgent-Disable-Updates.mobileconfig). Il impose la valeur booléenne `true` à `DisableAppUpdates` dans le domaine `fr.bouchecousue.theagent`. Il bloque les recherches manuelles et automatiques et l’installation depuis TheAgent. Le déploiement par PKG reste disponible. La présence de Jamf Pro seule laisse les mises à jour intégrées accessibles.

## Publier une version sur GitHub

### Préparer le Mac de signature

Depuis le Mac de signature, poussez les changements validés sur `main` et gardez le dossier de travail propre. Le script [publish.py](../script/publish.py) prépare la version dans une copie temporaire. Il incrémente le numéro de build. Laissez les numéros de version du projet inchangés avant de le lancer.

Le Mac doit disposer de Xcode avec Swift 6, XcodeGen, Python 3.9 ou plus récent, ripgrep, Git et [GitHub CLI](https://cli.github.com/). Vérifiez que `gh` et Git ont accès au dépôt et à son wiki. Les certificats Developer ID Application et Installer de l’équipe doivent être utilisables dans le trousseau. Si plusieurs certificats correspondent, définissez `SIGNING_IDENTITY` et `INSTALLER_IDENTITY` dans la session locale.

Pour la notarisation, le script utilise en priorité les trois variables `NOTARY_KEY`, `NOTARY_KEY_ID` et `NOTARY_ISSUER`. À défaut, il lit `~/.config/theagent/notary.plist` (ou `$XDG_CONFIG_HOME/theagent/notary.plist`), puis utilise `NOTARY_PROFILE` si ce fichier est absent. Le fichier privé, de mode `0600`, contient les trois chaînes `keyPath` (chemin absolu du fichier `.p8`), `keyID` et `issuerID`. Conservez la clé et ce fichier en dehors du dépôt.

Le script télécharge au besoin les outils Sparkle 2.11.1. Avant de les utiliser, il compare l’empreinte SHA-256 de l’archive à la valeur prévue pour cette version. Les exécutables sont dans `.build/sparkle/2.11.1/bin/`.

**Conservez la même clé Sparkle d’une version à l’autre.** Le compte dédié `fr.bouchecousue.theagent.sparkle` du Trousseau contient la clé privée qui signe les mises à jour. La clé publique correspondante est enregistrée sous `SUPublicEDKey` dans [Support/Info.plist](../Support/Info.plist). Les copies déjà installées s’appuient sur cette clé publique. Gardez une sauvegarde protégée de la clé privée hors du dépôt. Ne l’affichez jamais dans un terminal ou un journal.

### Choisir la commande

Remplacez `1.0.13` par la version à préparer, sans préfixe `v`. Chaque commande correspond à une opération distincte.

| Commande | Effet |
| --- | --- |
| `./script/publish.py 1.0.13 --check` | Contrôle les prérequis et les accès. C’est le mode par défaut, sans soumission à Apple ni publication. |
| `./script/publish.py 1.0.13 --prepare` | Teste, compile, signe et soumet les trois fichiers à Apple. Prépare les six fichiers dans `.build/publish/v1.0.13/dist/` sans publier sur GitHub. |
| `./script/publish.py 1.0.13 --publish` | Prépare la version ou reprend les fichiers déjà validés, puis publie sur GitHub et met à jour le wiki. |
| `./script/publish.py 1.0.13 --verify` | Télécharge et contrôle les fichiers publics de la version à partir du tag local `v1.0.13`. |

Pour ajouter des notes publiques, passez `--notes .build/notes.md` avec un texte Markdown relu en français et en anglais. Le script ajoute les liens de téléchargement, les vidéos et les guides. L’option `--build` accepte un numéro supérieur au précédent. La commande `--verify` utilise uniquement la version publiée et son tag.

### Préparer les six fichiers

La préparation exécute les tests de NetworkCheckKit puis ceux de TheAgent en français et en anglais. Elle compile l’application et le service pour Intel et Apple Silicon. Depuis la 1.0.11, **trois soumissions à Apple** doivent obtenir le statut `Accepted`.

1. Le script signe le composant Jamf, le soumet à Apple et y agrafe le ticket.
2. Il intègre ce même composant à l’installateur graphique, signe le paquet, le soumet et y agrafe son propre ticket.
3. Il soumet un ZIP de l’application signée. Après acceptation, il extrait l’archive soumise et agrafe le ticket à **TheAgent.app**. Une fois le ticket et Gatekeeper contrôlés, il crée le ZIP final avec cette application.

Le script [release_sparkle.py](../script/release_sparkle.py) signe le ZIP final, inscrit sa signature dans le flux puis signe le flux lui-même. Toute modification du ZIP ou du XML après signature invaliderait les contrôles.

| Fichier public | Usage |
| --- | --- |
| `TheAgent-1.0.13.pkg` | Installateur graphique |
| `TheAgent-1.0.13-Jamf.pkg` | Composant destiné à Jamf Pro |
| `TheAgent-1.0.13.zip` | Application avec son ticket Apple, distribuée par Sparkle |
| `appcast.xml` | Flux signé pointant vers le ZIP de cette version |
| `SHA256SUMS` | Empreintes finales des deux PKG, du ZIP et du flux |
| `LICENSE` | Licence du dépôt |

Pour contrôler vous-même les quatre empreintes après `--prepare`, lancez cette commande depuis la racine du dépôt.

```sh
(cd .build/publish/v1.0.13/dist && shasum -a 256 -c SHA256SUMS)
```

### Contrôler la publication et le fonctionnement sur Mac

Le mode `--publish` met à jour le projet, les deux README et les guides Jamf Pro. Il pousse le commit et le tag ensemble, sans forcer. Il contrôle les six fichiers du brouillon avant publication. Il les télécharge ensuite depuis les liens publics et vérifie que [l’adresse utilisée par TheAgent](https://github.com/bouchecousue/theagent/releases/latest/download/appcast.xml) renvoie le même flux que celui de la version publiée. Il synchronise ensuite les deux guides du wiki.

Le contrôle des fichiers couvre les empreintes, les signatures, les tickets Apple, Gatekeeper, les droits et les traductions. Pour les versions 1.0.8 à 1.0.10, `--verify` attend les deux PKG, `SHA256SUMS` et `LICENSE`. À partir de la 1.0.11, il vérifie aussi les signatures Sparkle du flux et de l’archive avec la clé publique du tag, la version, le build, l’adresse et la taille du ZIP. Il compare le contenu de l’application dans les PKG et le ZIP en tenant compte du ticket ajouté à l’application.

La publication ne déclenche aucune installation ni règle Jamf. Pour vérifier le parcours de mise à jour sur un Mac pilote équipé d’une version antérieure compatible Sparkle, terminez les captures en cours et lancez la recherche manuelle. Vérifiez la version proposée, installez-la, puis confirmez la version et le build de l’application relancée. Sur un Mac soumis au profil de blocage, vérifiez que le message de gestion par l’organisation remplace les options et que la recherche manuelle est indisponible dans le menu.

### Reprendre après une interruption

1. Conservez tout le dossier privé `.build/publish/v1.0.13/`, notamment les reçus Apple, le ZIP soumis et les fichiers préparés. Les journaux peuvent contenir des chemins et des identités de signature.
2. Si un envoi est incertain, consultez l’historique Apple. Si le script n’a pas reçu d’identifiant, retrouvez la soumission dans l’historique avant de poursuivre. En cas de doute, suspendez la reprise pour éviter un double envoi. Ne supprimez pas l’état local pour provoquer une nouvelle soumission.
3. Si la clé Sparkle est inaccessible, vérifiez le Trousseau et le compte dédié sur le Mac de signature. Si nécessaire, restaurez **la clé d’origine** depuis sa sauvegarde protégée dans le même compte. Vérifiez sa correspondance avec `SUPublicEDKey` avant de reprendre. Si elle reste introuvable, suspendez la publication. Ne régénérez pas la clé et ne remplacez pas la clé publique pour contourner l’erreur.
4. Relancez la même commande sur le même Mac. Le script réutilise les soumissions connues et contrôle les fichiers déjà déposés. En cas de divergence des sources, du wiki, d’un tag ou d’une empreinte, examinez les différences et préservez les fichiers publiés.

Pour tester les scripts sans accès réseau ni signature, utilisez `python3 -m unittest discover -s script/tests`.

## Procédure historique de signature et notarisation avant la 1.0.11

Les étapes suivantes décrivent la distribution des deux PKG de la 1.0.8. Les versions avec Sparkle nécessitent aussi le ZIP final signé et le flux signé. Utilisez pour elles la [procédure de publication](#publier-une-version-sur-github). Les vérifications manuelles d’accès à Apple pour la 1.0.8 figurent dans [AGENTS.md](../AGENTS.md).

### Application et composant Jamf de la 1.0.8

Définir `SIGNING_IDENTITY` avec le nom du certificat Developer ID Application présent dans le trousseau avant de lancer `script/release.sh`. Le profil MDM et les contrôles de signature du service local dépendent de l’identifiant d’équipe du projet.

Le script `script/release.sh` archive l’application et son daemon avec le certificat Developer ID Application de l’équipe `KG594VW54K`, vérifie les deux signatures et crée une archive ZIP de distribution.

Pour lancer aussi la notarisation, enregistrer une fois les identifiants Apple dans le trousseau avec `xcrun notarytool store-credentials`, puis exécuter le script avec `NOTARY_PROFILE` défini. Aucun mot de passe ni aucune clé API ne doit être placé dans le dépôt ou dans les arguments du script.

Une clé API App Store Connect déjà stockée hors du dépôt peut aussi être
utilisée avec `NOTARY_KEY`, `NOTARY_KEY_ID` et `NOTARY_ISSUER`. Le chemin de la
clé reste une variable d’environnement locale ; son contenu ne doit jamais
être copié dans le projet.

Le paquet de distribution Jamf est signé avec le certificat Developer ID Installer
de l’équipe, puis notarisé et agrafé. Il installe TheAgent dans `/Applications`.
Le helper est volontairement embarqué dans l’application :

```text
TheAgent.app/Contents/MacOS/TheAgentTopologyDaemon
TheAgent.app/Contents/Library/LaunchDaemons/fr.bouchecousue.theagent.topologyd.plist
```

Il ne doit donc pas être recherché dans `/Library/PrivilegedHelperTools`.

Le script `script/package_jamf.sh` prépare le paquet Jamf dès que les deux
prérequis sont disponibles. Le paquet embarque également un `postinstall`
qui, lorsqu’une session graphique est déjà ouverte, lance TheAgent en mode
réduit (`--background`) : l’icône de barre des menus est disponible, sans
ouvrir la fenêtre principale ni prendre le focus. Si aucun utilisateur n’est
connecté au moment de l’installation, l’installation réussit sans lancer
l’application ; une policy Jamf au prochain login peut alors la démarrer. Le
postinstall désenregistre puis réenregistre aussi le helper avec la nouvelle
application afin qu’une mise à jour ne conserve pas l’ancien exécutable chargé.

```bash
INSTALLER_IDENTITY='Developer ID Installer: NOM (KG594VW54K)' \
NOTARY_PROFILE=theagent-notary \
./script/package_jamf.sh
```

Le script sélectionne la dernière archive `.xcarchive`, vérifie la signature
de l’application et du helper, crée un `.pkg` installé dans `/Applications`,
le soumet à `notarytool`, agrafe le ticket et vérifie la signature finale. Il
s’arrête volontairement si le certificat Installer ou l’authentification
`notarytool` manque.

### Installateur graphique de la 1.0.8

Après la création du paquet Jamf, définir `RELEASE_STAMP` avec le nom
du dossier qui le contient et passer son chemin au script suivant.

```bash
INSTALLER_IDENTITY='Developer ID Installer: NOM (KG594VW54K)' \
NOTARY_PROFILE=theagent-notary \
./script/package_installer.sh ".build/releases/${RELEASE_STAMP}/TheAgent-1.0.8.pkg"
```

Le script produit `TheAgent-1.0.8-Installer.pkg` à côté du composant d’origine.
Il utilise son numéro de version, réutilise l’icône du projet et ajoute deux
écrans en français et en anglais, avec un fond clair et un fond sombre.
Il conserve le composant, son identifiant et son script de fin d’installation.
La signature et la notarisation du paquet graphique sont distinctes de celles
du composant. Le script accepte les mêmes variables de clé API que
`package_jamf.sh`.

Pour la release, publier le paquet **graphique** sous le nom
`TheAgent-1.0.8.pkg` dans les fichiers joints. Utiliser le SHA-256 du paquet
graphique après agrafage du ticket Apple. Publier une copie du composant d’origine
sous le nom `TheAgent-1.0.8-Jamf.pkg`. Vérifier séparément les deux empreintes
après agrafage et les consigner dans `SHA256SUMS`.

## Vérifier l’identification Wi-Fi

Depuis la 1.0.6, seule la cible TheAgent reçoit le droit
`com.apple.security.personal-information.location`. Le service Ethernet
n’en a pas besoin. Les scripts de création de l’archive et du paquet vérifient
la signature de l’application et les deux descriptions de localisation.

Pour contrôler une copie déjà installée, exécuter
`./script/check_location_entitlement.sh /Applications/TheAgent.app`.
Une signature valide et une notarisation réussie ne garantissent pas la présence
de ce droit. Sans lui, macOS peut bloquer le dialogue avant sa présentation.

Sur un Mac pilote connecté en Wi-Fi, ouvrir TheAgent depuis Applications.
Dans Données et confidentialité, demander la localisation si elle n’a pas
encore été accordée. Après un refus, utiliser le raccourci vers le service de
localisation dans Réglages Système. Au retour, vérifier le statut et le nom du
réseau dans la vue d’ensemble. Cette vérification est distincte de la découverte
Ethernet. Une autorisation donnée à une copie de test ayant un autre identifiant
ne s’applique pas à la version installée.

## Profil MDM

Le fichier `deploy/mdm/TheAgent-Managed-Login-Items.mobileconfig` contient uniquement le payload `com.apple.servicemanagement`. Sa règle exige à la fois le label exact `fr.bouchecousue.theagent.topologyd` et le Team ID `KG594VW54K`.

Le profil :

- approuve l’élément d’arrière-plan correspondant ;
- ne déploie pas TheAgent ;
- n’accorde pas à lui seul les autorisations Réseau local ou Localisation ;
- doit être installé par un MDM approuvé sur le canal appareil ;
- ne contient volontairement aucun payload `com.apple.system-extension-policy`.

Ordre recommandé :

1. déployer le profil Managed Login Items et vérifier son inventaire ;
2. déployer l’application signée et notarisée dans `/Applications` ;
3. TheAgent est lancé automatiquement en mode réduit par le `postinstall` si
   une session est ouverte. Pour l’ouvrir, choisir **Ouvrir TheAgent** dans
   son icône de barre des menus. Un lancement manuel depuis `/Applications`
   ouvre directement l’interface principale. Au démarrage de la surveillance,
   l’application enregistre automatiquement le helper via `SMAppService` ; si
   le MDM ne l’a pas encore approuvé, elle affiche l’état « Approbation
   requise » et le bouton vers les réglages système ;
4. vérifier que l’état du helper est « Activée » et exécuter une recherche
   LLDP/CDP sur Ethernet.

Une System Extension ne sera ajoutée que si une future version remplace réellement ce daemon par une Network/System Extension.

## Jamf Pro

Utilisez le [guide français](Jamf-Pro.md) ou le [guide anglais](Jamf-Pro-EN.md) pour télécharger le paquet notarisé disponible, déployer le profil sur un groupe pilote et vérifier la collecte dans la session de la personne.

Le `postinstall` lance TheAgent uniquement si une session graphique est ouverte. Pour un démarrage à chaque ouverture de session, prévoyez une règle de connexion distincte.
