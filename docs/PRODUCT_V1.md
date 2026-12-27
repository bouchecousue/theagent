# TheAgent 1.0.8 — fonctionnement sur le Mac

## Promesse

TheAgent ne collectionne pas des métriques pour elles-mêmes. Il répond à une
question : **où le problème apparaît-il probablement depuis ce Mac ?**

Les quatre niveaux visibles sont :

1. Wi‑Fi ou Ethernet sur le Mac
2. réseau local et passerelle
3. résolution DNS
4. sortie Internet HTTPS.

Une conclusion cite toujours les mesures utilisées. La confiance affichée est
explicitement **heuristique** tant que les règles n’ont pas été calibrées sur un
corpus d’incidents contrôlés.

## Architecture locale

```text
MenuBarExtra + fenêtre SwiftUI
              │
         AppModel @MainActor
              │
       ProbeCoordinator             daemon signé
     ┌────────┼──────────────┐         LLDP/CDP
 NetworkPath  CoreWLAN  route/getifaddrs   │ XPC borné
     │        passerelle · DNS · HTTPS · ARP/OUI
     └──────────────┬──────────────────────┘
            LocalDiagnosticEngine
                    │
        LocalHistoryStore actor (JSON atomique)
```

`NetworkCheckKit` est copié et versionné dans `Packages/`. La V1 réutilise son
inspection Network.framework et sa sonde DNS testée, mais pas ses écrans,
partages, tests de débit ou endpoints applicatifs BoucheCousue.

## Budget et confidentialité

- collecte toutes les 30 secondes
- trois pings ICMP vers la passerelle IPv4, espacés de 250 ms, avec calcul de la médiane
- une résolution DNS de `cloudflare.com`
- une requête légère vers `https://1.1.1.1/cdn-cgi/trace`
- identification de l’opérateur par requête DNS auprès de Team Cymru à partir de l’IP publique, avec consultation éventuelle de RIPE Database pour les réseaux du RIPE NCC
- 90 jours : résolution complète pendant 48 h, puis un point par tranche de 15 minutes
- les mesures d’incident conservent leur résolution d’origine dans la fenêtre de 90 jours
- stockage Application Support protégé et export uniquement sur action
- écoute LLDP/CDP passive dans un daemon privilégié signé, limitée à 8 secondes,
  16 trames, 512 octets par trame et aux seuls protocoles de découverte sur
  une interface Ethernet physique validée
- aucune clé ou télémétrie distante.

Le refus d’une permission Wi‑Fi rend seulement cette preuve indisponible. Il ne
transforme ni le diagnostic en succès, ni le reste de l’application en panne.

## Langue et aide

Les ressources `fr.lproj` et `en.lproj` suivent les préférences macOS. Le menu Aide et le bouton **?** ouvrent la même fenêtre. Les sept rubriques, dont la recherche, fonctionnent sans connexion. Elles sont aussi consultables [en français](Aide.md) et [en anglais](Help.md).

## Contrôles de validation

- build et tests Swift 6 stricts
- lancement d’un vrai bundle `.app`
- navigation clavier, VoiceOver et modes clair/sombre vérifiés
- tests réels Wi‑Fi, Ethernet, VPN, proxy, veille/réveil et réseau absent
- scénarios contrôlés : signal faible, passerelle silencieuse, DNS cassé,
  HTTPS indisponible, Internet lent avec LAN normal
- audit du bundle, signature Developer ID, notarisation et test sur un compte
  macOS propre avant toute distribution.

## Étape suivante : Connected

Les connecteurs futurs devront rester derrière un protocole séparé et en lecture
seule par défaut. Ils enrichiront une preuve locale avec l’AP, le port, la radio
ou le WAN observé par UniFi/Meraki, sans devenir nécessaires au fonctionnement
de TheAgent Local.
