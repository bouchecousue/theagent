# Déployer TheAgent avec Jamf Pro

**Français** · [English](Jamf-Pro-EN.md)

Ce guide concerne **TheAgent 1.0.10, build 11**, sur les Mac Intel et Apple Silicon sous macOS 14 ou version ultérieure. Commencez par un petit groupe de Mac inscrits à Jamf Pro, avec un poste en Wi-Fi et, si possible, un poste relié en Ethernet.

**Le test décisif** consiste à retrouver dans TheAgent les mesures prises avant et après un clic sur « Mon Internet va mal ». Même si la règle Jamf signale une installation réussie, vérifiez le démarrage des mesures dans la session de la personne.

## 1. Télécharger et contrôler les fichiers

- [TheAgent-1.0.10-Jamf.pkg](https://github.com/bouchecousue/theagent/releases/download/v1.0.10/TheAgent-1.0.10-Jamf.pkg) installe l’application dans `/Applications`. L’autre paquet de la [version 1.0.10](https://github.com/bouchecousue/theagent/releases/tag/v1.0.10) est l’installateur graphique.
- [TheAgent-Managed-Login-Items.mobileconfig](https://raw.githubusercontent.com/bouchecousue/theagent/v1.0.10/deploy/mdm/TheAgent-Managed-Login-Items.mobileconfig) approuve le service de découverte Ethernet LLDP/CDP. Ce service aide à identifier le commutateur et le port auxquels le Mac est raccordé.
- [TheAgent-Disable-Updates.mobileconfig](https://raw.githubusercontent.com/bouchecousue/theagent/v1.0.10/deploy/mdm/TheAgent-Disable-Updates.mobileconfig) est facultatif. Déployez ce profil séparé si vous voulez réserver les mises à jour à Jamf Pro.

Sparkle utilise le flux [appcast.xml](https://github.com/bouchecousue/theagent/releases/latest/download/appcast.xml) et une archive de l’application ([TheAgent-1.0.10.zip](https://github.com/bouchecousue/theagent/releases/download/v1.0.10/TheAgent-1.0.10.zip) pour cette version). Dans Jamf Pro, utilisez le même paquet Jamf avec ou sans le profil de blocage. Le ZIP et le flux servent uniquement aux mises à jour intégrées.

Dans le dossier des téléchargements, vérifiez les fichiers avant import. Exécutez la dernière commande seulement si vous utilisez le profil facultatif.

```sh
pkg=TheAgent-1.0.10-Jamf.pkg
shasum -a 256 "$pkg"
pkgutil --check-signature "$pkg"
spctl --assess --type install --verbose=4 "$pkg"
plutil -lint TheAgent-Managed-Login-Items.mobileconfig
plutil -lint TheAgent-Disable-Updates.mobileconfig
```

L’empreinte SHA-256 du paquet Jamf doit être `059c9aabc927b61f2956c75978b6c0b0f13673a38ae0ecfd28ac57e937636a77`. Vérifiez la signature **Developer ID Installer** de l’équipe `KG594VW54K`, l’acceptation par Gatekeeper et la syntaxe de chaque profil. En cas d’écart, suspendez l’import.

## 2. Déployer les profils sur le groupe pilote

Dans Jamf Pro, ouvrez **Computers → Configuration Profiles → Upload**. Importez chaque fichier `.mobileconfig` retenu séparément. Choisissez le niveau ordinateur et l’installation automatique, limitez **Scope** au groupe pilote et enregistrez.

Les profils sont au format XML non signé. [Jamf documente les précautions à prendre à l’import](https://learn.jamf.com/r/en-US/jamf-pro-documentation-current/Uploading_a_Configuration_Profile_macOS). Contrôlez les réglages après import et attendez la confirmation de l’installation de chaque profil sur les Mac pilotes **avant de déployer le paquet**.

### Confier les mises à jour à Jamf Pro

À partir de la version 1.0.11, TheAgent respecte la [préférence gérée](https://developer.apple.com/documentation/devicemanagement/managedpreferences) du profil `fr.bouchecousue.theagent.mdm.disableupdates`. Vérifiez que `com.apple.ManagedClient.preferences` impose `DisableAppUpdates` dans le domaine `fr.bouchecousue.theagent`, avec la valeur **booléenne** `true` sous `Forced`.

La présence de Jamf Pro ne désactive rien à elle seule. Quand cette valeur est imposée, TheAgent bloque les recherches automatiques et manuelles, y compris depuis le menu, et l’installation de mises à jour depuis l’application. Jamf Pro peut toujours installer une nouvelle version par paquet.

### Approuver le service Ethernet

| Élément à contrôler | Valeur |
| --- | --- |
| Identifiant du profil fourni | `fr.bouchecousue.theagent.mdm` |
| Type de données utiles | `com.apple.servicemanagement` |
| Règle | `RuleType = Label` |
| Service | `RuleValue = fr.bouchecousue.theagent.topologyd` |
| Équipe de signature | `TeamIdentifier = KG594VW54K` |

Conservez le nom exact du service et la [contrainte de signature Apple](https://developer.apple.com/documentation/devicemanagement/servicemanagementmanagedloginitems/rule) dans **la même règle**. Si vous signez votre propre version, adaptez également les vérifications de signature de l’application et du service.

Le profil n’installe pas l’application. Il ne donne accès ni au réseau local ni à la localisation et ne programme aucun lancement à l’ouverture de session.

## 3. Installer le paquet

1. Si le point de distribution principal est dans le cloud, utilisez **Settings → Computer management → Packages → New** et ajoutez le paquet Jamf. Pour un point de distribution local, utilisez la méthode de transfert de votre infrastructure. Vérifiez que le fichier est disponible sur le point desservant les Mac pilotes. [Importer un paquet dans Jamf Pro](https://learn.jamf.com/r/en-US/jamf-pro-documentation-current/Uploading_a_Package_to_Jamf_Pro).
2. Dans **Computers → Policies → New**, créez une règle nommée **TheAgent 1.0.10 — Pilote**. Choisissez **Recurring Check-in** et la fréquence **Once per computer**.
3. Dans **Packages**, ajoutez le paquet et choisissez **Install**. Dans **Maintenance**, cochez **Update Inventory**. Limitez **Scope** aux Mac pilotes ayant reçu les profils prévus, puis enregistrez. [Déployer un paquet avec Jamf Pro](https://learn.jamf.com/r/en-US/jamf-pro-documentation-current/Package_Deployment).

En cas de mise à jour, demandez aux personnes de terminer les captures en cours. Le [script de fin d’installation](https://github.com/bouchecousue/theagent/blob/v1.0.10/Support/PackageScripts/postinstall) ferme la copie active de TheAgent pour l’utilisateur connecté, tente de réenregistrer le service et relance l’application dans la barre des menus. Si aucune session graphique n’est ouverte, le script se termine sans lancer TheAgent. Demandez à la personne de l’ouvrir à sa prochaine connexion. Le paquet peut s’installer avec succès même si le lancement échoue.

## 4. Vérifier le résultat sur le Mac

Contrôlez le reçu, la version de l’application et sa signature. Pour ce paquet, attendez-vous à lire `1.0.10` puis `11` en sortie des deux commandes `plutil`.

```sh
app=/Applications/TheAgent.app
pkgutil --pkg-info fr.bouchecousue.theagent.pkg
plutil -extract CFBundleShortVersionString raw -o - "$app/Contents/Info.plist"
plutil -extract CFBundleVersion raw -o - "$app/Contents/Info.plist"
codesign --verify --deep --strict --verbose=2 "$app"
```

Demandez ensuite à la personne de suivre ces étapes.

1. Choisir **Ouvrir TheAgent** dans la barre des menus, ou lancer l’application depuis **Applications**. Terminer l’accueil, même si certaines demandes sont reportées avec **Pas maintenant**. Laisser l’application active pour que les mesures continuent. La fenêtre principale peut être fermée.
2. Dans **Données et confidentialité**, vérifier les autorisations. L’accès au réseau local est demandé à partir de macOS 15. La localisation permet à macOS de communiquer le nom du Wi-Fi et l’adresse du point d’accès. En Wi-Fi, contrôler le nom du réseau dans **Vue d’ensemble**.
3. Attendre deux relevés dans **Chronologie**, espacés d’environ 30 secondes. Cliquer sur **Mon Internet va mal**, puis laisser la capture se terminer au bout d’environ deux minutes. Dans **Incidents**, ouvrir la fiche et vérifier les heures des mesures avant et après le clic. La conclusion porte sur la fin de la capture. La connexion peut déjà avoir retrouvé son état habituel.
4. Si la découverte Ethernet est utilisée, vérifier **Données et confidentialité → Découverte Ethernet LLDP/CDP → Helper privilégié**. L’état attendu est **Activée**. Sur un Mac dont la connexion active est Ethernet, lancer **Rechercher LLDP/CDP**. Une écoute sans annonce peut simplement signifier que le commutateur n’en a diffusé aucune pendant les huit secondes d’écoute.
5. Si les mises à jour sont réservées à Jamf Pro, ouvrir **Données et confidentialité → Mises à jour de TheAgent**. Vérifier la mention « Votre organisation gère les mises à jour de TheAgent sur ce Mac. » et confirmer que **Rechercher des mises à jour…** est indisponible dans le menu.

**Aide intégrée** — Dans TheAgent, ouvrez **Aide → Aide de TheAgent** ou cliquez sur **?** dans le panneau de la barre des menus. Les rubriques **Premiers pas**, **Une visio se fige** et **Dépannage** sont consultables hors ligne. L’application et l’aide suivent la langue de macOS, en français ou en anglais.

L’historique reste sur le Mac jusqu’à 90 jours. Les sondes utilisent des services externes, dont la liste figure dans **Données et confidentialité**. Le partage d’un incident avec le support reste à l’initiative de la personne.

## 5. Dépanner ou revenir en arrière

| Symptôme | Premier contrôle |
| --- | --- |
| Paquet installé, aucune icône | Ouvrir TheAgent depuis Applications. Tester également une nouvelle session. Si un démarrage à chaque connexion est souhaité, configurer et tester une règle de connexion distincte. |
| Icône visible, chronologie vide | Ouvrir la fenêtre principale et terminer l’accueil. Vérifier que de nouveaux relevés apparaissent. |
| « Approbation requise » | Vérifier le profil installé, le nom du service et l’équipe de signature. Cliquer sur **Actualiser l’état**. Les [outils de diagnostic Apple](https://support.apple.com/fr-fr/guide/deployment/depdca572563/web) permettent de contrôler les éléments d’arrière-plan avec `sfltool dumpbtm`. |
| « Helper indisponible pour cette copie » | Contrôler la signature de la copie dans Applications. Le service est intégré dans `TheAgent.app/Contents/MacOS/TheAgentTopologyDaemon`. |

**Pour étendre le déploiement**, élargissez d’abord le périmètre des profils retenus puis celui de la règle, par groupes successifs. Reprenez les contrôles sur chaque groupe. À la version suivante, créez une règle dédiée pour que les Mac ayant déjà exécuté la précédente reçoivent la mise à jour.

**Pour rétablir les mises à jour intégrées**, retirez un Mac pilote du périmètre du seul profil de blocage. Attendez la confirmation du retrait, quittez puis relancez TheAgent. Vérifiez que les options de mise à jour réapparaissent et testez une recherche manuelle avant de généraliser. Le profil Ethernet reste en place.

**Pour arrêter le déploiement**, désactivez la règle d’installation et toute règle de lancement. Cela conserve les installations existantes. Pour retirer l’application sur un Mac pilote, quittez TheAgent et exécutez la commande suivante avant de retirer l’application.

```sh
/Applications/TheAgent.app/Contents/MacOS/TheAgent --unregister-helper
```

Contrôlez la sortie JSON et le code de retour. Si le désenregistrement échoue, conservez l’application pour diagnostiquer le service. Après succès, retirez l’application, puis excluez le Mac du périmètre de chaque profil TheAgent. Traitez séparément la conservation de l’historique local. Si vous revenez à une version précédente, validez d’abord sa compatibilité avec les données existantes sur un Mac pilote.
