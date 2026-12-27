# TheAgent pour Mac

**Français** · [English](README.en.md)　|　[Voir la vidéo en 42 secondes](https://youtu.be/Qlpx91kOHbI) · [Télécharger pour Mac](https://github.com/bouchecousue/theagent/releases/latest) · [Déployer avec Jamf Pro](https://github.com/bouchecousue/theagent/wiki/Jamf-Pro)

Votre visio se fige. Quand le support vous rappelle, tout remarche. **TheAgent garde sur votre Mac les mesures prises autour de la coupure** pour que vous puissiez voir ce qui s’est passé, même après le retour à la normale.

[![Menu de TheAgent avec des mesures de démonstration. Le signal Wi-Fi est faible, le routeur répond en 110 ms et le bouton « Mon Internet va mal » permet de signaler la coupure.](docs/images/TheAgent-fr.png)](https://youtu.be/Qlpx91kOHbI)

Chez BoucheCousue, on pense que **tout le monde devrait pouvoir comprendre pourquoi sa connexion ralentit**, à la maison comme au bureau. On partage donc TheAgent gratuitement, avec son code source. Vous pouvez l’utiliser, l’adapter à vos besoins et partager vos améliorations sous [GPLv3](LICENSE).

## Au prochain problème de connexion

1. **Avant la coupure**, ouvrez TheAgent dans Applications et terminez l’accueil. Laissez l’icône dans la barre des menus. Le Mac vérifie sa connexion environ toutes les 30 secondes.
2. **Quand ça bloque**, cliquez sur l’icône puis sur **Mon Internet va mal**. TheAgent regroupe les mesures disponibles des cinq minutes précédentes et poursuit la capture pendant environ deux minutes.
3. **Une fois la connexion revenue**, ouvrez **Incidents**. Regardez les mesures à l’heure de la coupure. La connexion peut déjà être revenue à la normale en fin de capture. Cliquez sur **Partager…** pour relire le résumé, le copier dans un message ou l’enregistrer en fichier texte. Le résumé omet le nom du Wi-Fi et les adresses IP et MAC. TheAgent n’envoie rien automatiquement.

Dans la vidéo, le signal Wi-Fi est faible et même le routeur répond lentement. Rapprochez-vous de la borne, puis comparez les temps de réponse dans **Chronologie**. Si vous avez oublié de cliquer, regardez aussi cette vue. Des mesures peuvent y être disponibles.

TheAgent vérifie la liaison Wi-Fi ou Ethernet, le routeur, la résolution des noms de domaine (DNS) et l’accès à Internet (HTTPS). Il propose une [cause probable](docs/DIAGNOSTIC.md). Une coupure très brève peut passer entre deux relevés.

## Installer et obtenir de l’aide

- **macOS 14 ou version ultérieure**, sur Mac Intel ou Apple Silicon. Dans la [dernière version](https://github.com/bouchecousue/theagent/releases/latest), téléchargez le paquet [TheAgent-1.0.12.pkg](https://github.com/bouchecousue/theagent/releases/download/v1.0.12/TheAgent-1.0.12.pkg) et ouvrez-le. Le paquet [TheAgent-1.0.12-Jamf.pkg](https://github.com/bouchecousue/theagent/releases/download/v1.0.12/TheAgent-1.0.12-Jamf.pkg) est destiné aux déploiements administrés.
- **Langue** — TheAgent suit les préférences de macOS en français et en anglais. Pour choisir une autre langue pour TheAgent, allez dans Réglages Système → Général → Langue et région → Applications, puis relancez l’application.
- **[Aide hors ligne](docs/Aide.md) à partir de la 1.0.8** — Cliquez sur **?** dans la barre des menus de TheAgent ou sur **Aide → Aide de TheAgent**. Recherchez « visio », « Wi-Fi » ou « partage » pour trouver la marche à suivre.

## Mettre TheAgent à jour

Sur un Mac personnel, utilisez le paquet `.pkg` pour la première installation ou pour mettre à jour une ancienne version qui ne propose pas encore cette fonction.

Dans **Données et confidentialité → Mises à jour de TheAgent**, cliquez sur **Rechercher des mises à jour…**. La recherche quotidienne est désactivée par défaut. Si vous l’activez, vous pouvez aussi autoriser l’installation automatique quand vous quittez TheAgent. macOS peut demander l’accord d’un administrateur.

TheAgent utilise Sparkle pour rechercher les mises à jour sur GitHub en HTTPS, sans transmettre vos diagnostics. Le flux de mises à jour et les archives téléchargées sont signés.

## Ce qui reste sur le Mac

L’historique est conservé localement jusqu’à 90 jours. Après 48 heures, TheAgent garde un relevé par tranche de 15 minutes en dehors des incidents. **Données et confidentialité** permet de le supprimer.

Le **résumé texte (.txt)** suit la langue de l’application, en français ou en anglais. Les **exports JSON** d’un incident ou de tout l’historique sont toujours en anglais, même pour les anciens incidents. Les noms des réseaux et des appareils ainsi que les données brutes restent inchangés. Le fichier JSON peut contenir des adresses IP et MAC ou des identifiants d’équipements. Relisez-le avant de l’envoyer par un canal privé.

L’accès au réseau local sert notamment à tester le routeur. macOS demande l’autorisation de localisation pour révéler le nom du Wi-Fi et l’adresse de la borne. TheAgent n’enregistre pas votre position.

Les tests DNS et HTTPS utilisent Cloudflare. Pour identifier l’opérateur, TheAgent interroge Team Cymru à partir de l’adresse IP publique et peut consulter RIPE Database. L’identification du constructeur s’effectue hors ligne avec les [registres publics de l’IEEE](docs/IEEE-OUI.md).

## Pour les équipes informatiques

Le [guide Jamf Pro](https://github.com/bouchecousue/theagent/wiki/Jamf-Pro) couvre le profil de gestion, le paquet, le groupe pilote, les vérifications dans la session et le retrait. Il est aussi [disponible dans le dépôt](docs/Jamf-Pro.md). Le [profil fourni](deploy/mdm/TheAgent-Managed-Login-Items.mobileconfig) approuve le service de découverte Ethernet LLDP/CDP. Les autorisations de réseau local et de localisation restent distinctes.

Pour gérer les mises à jour exclusivement avec Jamf Pro, imposez la préférence booléenne `DisableAppUpdates` à `true` dans le domaine `fr.bouchecousue.theagent`. TheAgent désactive alors les recherches manuelles et automatiques et indique que votre organisation gère les mises à jour.

## Compiler et contribuer

Utilisez Xcode avec Swift 6 et [XcodeGen](https://github.com/yonaskolb/XcodeGen). Le module NetworkCheckKit est fourni dans `Packages/`. Quittez la copie active de TheAgent avant de tester une compilation locale. Le script de lancement ferme les autres instances du même nom.

```sh
git clone https://github.com/bouchecousue/theagent.git
cd theagent
./script/build_and_run.sh
```

Pour exécuter les tests depuis le dossier du projet, quittez d’abord l’application.

```sh
xcodebuild -project TheAgent.xcodeproj -scheme TheAgent -destination 'platform=macOS' \
  CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= CODE_SIGN_STYLE=Manual test
```

La découverte Ethernet requiert une [signature adaptée](docs/DEPLOYMENT.md). Consultez aussi [l’architecture](docs/PRODUCT_V1.md). Pour [signaler un problème](https://github.com/bouchecousue/theagent/issues), indiquez les versions de macOS et de TheAgent, les étapes et le résultat observé. Gardez les exports réseau et les captures identifiantes hors des discussions publiques.

Pour les responsables du projet, le [guide de publication](docs/DEPLOYMENT.md) explique comment tester, signer, notariser et publier les deux paquets avec [publish.py](script/publish.py).

## Licence

© 2026 BoucheCousue. Le code de TheAgent et du module NetworkCheckKit fourni est distribué sous [GNU General Public License, version 3 uniquement](LICENSE) (`GPL-3.0-only`), sans garantie. Les [données IEEE](docs/IEEE-OUI.md) sont documentées séparément.
