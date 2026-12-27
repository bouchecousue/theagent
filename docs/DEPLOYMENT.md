# Déploiement de TheAgent

## Signature et notarisation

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
./script/package_installer.sh ".build/releases/${RELEASE_STAMP}/TheAgent-1.0.6.pkg"
```

Le script produit `TheAgent-1.0.6-Installer.pkg` à côté du composant d’origine.
Il utilise son numéro de version, réutilise l’icône du projet et ajoute deux
écrans en français et en anglais, avec un fond clair et un fond sombre.
Il conserve le composant, son identifiant et son script de fin d’installation.
La signature et la notarisation du paquet graphique sont distinctes de celles
du composant. Le script accepte les mêmes variables de clé API que
`package_jamf.sh`.

Pour la release, publier le paquet **graphique** sous le nom
`TheAgent-1.0.6.pkg` dans les fichiers joints. Utiliser le SHA-256 du paquet
graphique après agrafage du ticket Apple. Conserver le composant d’origine
dans le répertoire de compilation pour Jamf.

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

1. Importer `TheAgent-Managed-Login-Items.mobileconfig` dans **Computers →
   Configuration Profiles → Upload** et le limiter à un groupe pilote.
2. Importer le `.pkg` produit par `script/package_jamf.sh` dans **Computers →
   Packages** et le publier sur le point de distribution.
3. Créer une policy **TheAgent — Installation**, avec l’action `Install`, la
   fréquence `Once per computer` et le même groupe pilote.
4. Vérifier l’installation du profil avant de généraliser la policy. Les
   permissions Réseau local et Localisation restent des demandes macOS au
   premier lancement ; elles ne sont pas accordées par le profil helper.

Le `postinstall` ne remplace pas une policy de connexion : il ne peut lancer
TheAgent que si un utilisateur dispose déjà d’une session graphique au moment
où le paquet est installé.
