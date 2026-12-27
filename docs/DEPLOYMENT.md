# Déploiement de TheAgent

## Publier une version sur GitHub

Depuis le Mac de signature, poussez les changements validés sur `main` et gardez le dossier de travail propre. Le script [publish.py](../script/publish.py) prépare la version dans une copie temporaire. Il incrémente le numéro de build. Laissez les numéros de version du projet inchangés avant de le lancer.

Le Mac doit disposer de Xcode avec Swift 6, XcodeGen, Python 3.9 ou plus récent, ripgrep, Git et [GitHub CLI](https://cli.github.com/). Vérifiez que `gh` et Git ont accès au dépôt et à son wiki. Les certificats Developer ID Application et Installer de l’équipe doivent être utilisables dans le trousseau. Si plusieurs certificats correspondent, définissez `SIGNING_IDENTITY` et `INSTALLER_IDENTITY` dans la session locale.

Pour la notarisation, le script utilise en priorité les trois variables `NOTARY_KEY`, `NOTARY_KEY_ID` et `NOTARY_ISSUER`. À défaut, il lit `~/.config/theagent/notary.plist` (ou `$XDG_CONFIG_HOME/theagent/notary.plist`), puis utilise `NOTARY_PROFILE` si ce fichier est absent. Le fichier privé, de mode `0600`, contient les trois chaînes `keyPath` (chemin absolu du fichier `.p8`), `keyID` et `issuerID`. Conservez la clé et ce fichier en dehors du dépôt. [La procédure manuelle](../AGENTS.md) détaille les contrôles d’accès.

Remplacez `1.0.10` par la prochaine version.

```sh
./script/publish.py 1.0.10 --check
./script/publish.py 1.0.10 --publish
```

Sans option, le script se limite à `--check`. Il contrôle les prérequis et les accès sans soumission à Apple ni publication. Pour ajouter des notes publiques, passez `--notes .build/notes.md` avec un texte Markdown relu en français et en anglais. Le script ajoute automatiquement les liens de téléchargement, les vidéos et les guides. L’option `--build` accepte un numéro supérieur au précédent.

1. `--publish` exécute les tests de NetworkCheckKit puis ceux de TheAgent en français et en anglais. Il compile l’application et le service pour Intel et Apple Silicon.
2. Il signe le composant Jamf, attend l’acceptation d’Apple et y agrafe le ticket. Il utilise ce même composant pour créer, signer et notariser l’installateur graphique. Il contrôle les signatures, les tickets, Gatekeeper, les droits, les traductions et le contenu des deux paquets.
3. Il met à jour le projet, les deux README et les guides avec les liens et l’empreinte du paquet Jamf. Il pousse le commit et le tag ensemble, sans forcer. Il vérifie les quatre fichiers du brouillon GitHub avant de publier les deux paquets, `SHA256SUMS` et `LICENSE`.
4. Il télécharge à nouveau les fichiers depuis les liens publics, contrôle les paquets et synchronise les deux pages du wiki. Il ne lance aucune installation ni politique Jamf.

Pour contrôler les paquets avant publication, exécutez d’abord `--prepare`. Cette étape inclut les soumissions à Apple. Les fichiers se trouvent dans `.build/publish/v1.0.10/dist/`. Relancez avec `--publish` pour les publier. Pour revérifier une version publique dont le tag est présent localement, utilisez `./script/publish.py 1.0.10 --verify`.

### Reprendre après une interruption

Conservez le dossier privé `.build/publish/` et relancez la même commande depuis le même Mac. Le script réutilise les soumissions connues et contrôle les fichiers déjà déposés. Si Apple a pu recevoir un envoi sans renvoyer son identifiant, vérifiez l’historique de notarisation avant de poursuivre. En cas de divergence du wiki, des sources, d’un tag ou d’une empreinte, examinez les différences et préservez les fichiers publiés. Les journaux locaux peuvent contenir des chemins et des identités de signature.

Pour tester le script sans accès réseau ni signature, utilisez `python3 -m unittest discover -s script/tests`.

## Signature et notarisation manuelles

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

## Installateur graphique pour GitHub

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
