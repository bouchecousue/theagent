# Aide de TheAgent

**Français** · [English](Help.md) · [Voir la vidéo](https://youtu.be/Qlpx91kOHbI)

## Premiers pas

TheAgent vérifie régulièrement la connexion de votre Mac. Si une visio se fige, vous pouvez retrouver les mesures prises à ce moment-là, même quand tout remarche.

### 1. Ouvrez TheAgent

Lancez TheAgent depuis Applications. Si son icône apparaît déjà dans la barre des menus, cliquez dessus et choisissez « Ouvrir TheAgent ».

### 2. Terminez l’accueil

macOS peut vous demander l’accès au réseau local, puis à la localisation pour identifier le Wi-Fi. Vous pouvez choisir « Pas maintenant » et revenir sur votre décision dans « Données et confidentialité ».

### 3. Laissez l’application ouverte

Après l’accueil, TheAgent effectue une mesure environ toutes les 30 secondes. Vous pouvez fermer la fenêtre et garder le menu actif. Quitter l’application arrête les mesures.

## Une visio se fige

Signalez le problème dès qu’il se produit. TheAgent conserve des mesures réseau, sans enregistrer le son ni l’image de votre appel.

### Au moment de la coupure

Dans la barre des menus, cliquez sur l’icône de TheAgent puis sur « Mon Internet va mal ». L’application regroupe les mesures disponibles des 5 minutes précédentes et poursuit la capture pendant environ 2 minutes. Vous pouvez aussi choisir « Terminer la capture d’incident » plus tôt.

### Quand l’appel reprend

Ouvrez « Incidents » et sélectionnez l’heure du signalement. Regardez les mesures proches de la coupure. La conclusion correspond à la fin de la capture, quand la connexion a peut-être déjà retrouvé son état habituel.

### Si le Wi-Fi est en cause

Si le signal est faible et que le routeur répond lentement à plusieurs reprises, rapprochez-vous de la borne ou essayez un câble Ethernet. Cliquez sur « Actualiser » puis comparez les mesures dans « Chronologie ».

## Lire le diagnostic

La vue d’ensemble décrit la dernière mesure depuis ce Mac. Lisez la cause proposée et les observations qui l’appuient avant de modifier un réglage.

### Comment lire la note sur 100 ?

Plus la note est élevée, meilleurs sont les résultats observés. « Mesure à confirmer » indique qu’une variation doit être vérifiée. Patientez jusqu’au prochain relevé ou utilisez « Actualiser ». Un tiret peut indiquer que les données ne suffisent pas.

### Wi-Fi et réseau local

Le signal Wi-Fi donne une indication sur la liaison radio. Le temps de réponse de la passerelle mesure l’aller-retour entre le Mac et le routeur, en millisecondes. Une forte variation par rapport aux valeurs habituelles mérite une nouvelle mesure.

### DNS et Internet

Le DNS traduit un nom de site en adresse IP. Le test HTTPS contacte une destination sur Internet. Si le routeur répond vite et que seul le DNS échoue, indiquez ce résultat au support.

### Et si tout paraît normal ?

Une coupure brève peut survenir entre deux mesures. Le service de visio peut aussi rencontrer un problème que les sondes ne voient pas. Notez le service utilisé et l’heure de la coupure.

## Retrouver et partager

L’interface et le résumé texte (.txt) suivent la langue choisie dans macOS. Les exports JSON sont toujours en anglais, même pour les anciens incidents. TheAgent n’envoie rien automatiquement.

### Retrouver un ralentissement

Dans « Chronologie », repérez le réseau et l’heure du problème. Comparez les mesures avant et après. Même si vous avez oublié de signaler la coupure, des relevés peuvent être disponibles.

### Transmettre un résumé au support

Dans « Incidents », sélectionnez le signalement. Attendez la fin de la capture ou terminez-la, puis cliquez sur « Partager… ». Relisez le texte et choisissez « Copier le résumé » pour le coller dans votre message, ou « Enregistrer… » pour créer un fichier texte (.txt).

### Si le support demande les mesures détaillées

« Exporter le JSON… » enregistre uniquement cet incident et ses mesures. Dans « Données et confidentialité », « Exporter… » inclut tout l’historique. Les deux exports conservent les noms des réseaux et des appareils ainsi que les données brutes. Ils peuvent contenir des adresses IP et MAC ou des identifiants d’équipements. Utilisez un canal privé.

## Données et accès

L’historique reste sur votre Mac. Vous pouvez vérifier les autorisations et les destinations des tests dans « Données et confidentialité ».

### Pourquoi ces autorisations ?

L’accès au réseau local sert à tester le routeur et à reconnaître les équipements proches. macOS exige la localisation pour révéler le nom du réseau Wi-Fi et l’adresse de la borne. TheAgent n’enregistre pas votre position.

### Quels services sont contactés ?

Les tests DNS et HTTPS utilisent Cloudflare. Pour identifier l’opérateur, TheAgent interroge Team Cymru à partir de l’adresse IP publique et peut consulter RIPE Database. La recherche du constructeur d’une adresse MAC se fait sur le Mac. Pour rechercher une mise à jour, TheAgent contacte GitHub en HTTPS sans envoyer vos diagnostics.

### Conserver ou supprimer les mesures

L’historique remonte jusqu’à 90 jours. Après 48 heures, TheAgent garde un relevé par tranche de 15 minutes en dehors des incidents. « Supprimer l’historique… » efface les mesures et incidents locaux après confirmation. Les fichiers déjà exportés restent séparés.

## Dépannage

Commencez par vérifier l’heure de la dernière mesure. Une information manquante peut dépendre de l’autorisation donnée ou du réseau utilisé.

### Aucune mesure n’apparaît

Ouvrez la fenêtre principale et terminez l’accueil. Vérifiez la connexion Wi-Fi ou le câble, puis cliquez sur « Actualiser ». Dans « Données et confidentialité », vérifiez aussi l’accès au réseau local.

### Le nom du Wi-Fi reste masqué

Vérifiez que le Mac utilise le Wi-Fi. Dans « Données et confidentialité », demandez la localisation. En cas de refus antérieur, ouvrez les réglages de localisation de macOS, autorisez TheAgent si vous le souhaitez puis revenez dans l’application.

### La passerelle ne répond pas, mais Internet fonctionne

Certains routeurs ignorent les requêtes de test appelées pings. Si le test HTTPS réussit, demandez au support si ce filtrage est prévu.

### Aucun équipement Ethernet détecté

La découverte LLDP/CDP nécessite une connexion Ethernet, un service d’arrière-plan autorisé et un équipement qui annonce sa présence. Vérifiez l’état du service dans « Données et confidentialité ». Sur un Mac géré, contactez votre équipe informatique.

## Langue et ressources

TheAgent est un logiciel libre de BoucheCousue. Cette aide reste disponible hors ligne. Les liens ci-dessous nécessitent une connexion Internet.

### Changer de langue

TheAgent suit les préférences de langue de macOS et propose le français et l’anglais. Pour modifier la langue de cette application uniquement, ouvrez Réglages Système → Général → Langue et région → Applications. Choisissez TheAgent, puis quittez et relancez l’application.

### Mettre TheAgent à jour

Dans « Données et confidentialité », cliquez sur « Rechercher des mises à jour… ». La recherche quotidienne est désactivée par défaut. Si vous l’activez, vous pouvez aussi choisir d’installer les mises à jour en quittant TheAgent. macOS peut demander l’accord d’un administrateur. Si votre organisation gère les mises à jour, un message remplace ces options.

### Signaler un problème dans l’application

Sur GitHub, indiquez les versions de macOS et de TheAgent, les étapes et le résultat observé. Gardez les exports réseau et les captures contenant des données personnelles hors des discussions publiques.

- [Consulter le projet sur GitHub](../README.md)
- [Télécharger la dernière version](https://github.com/bouchecousue/theagent/releases/latest)
- [Déployer avec Jamf Pro](Jamf-Pro.md)
