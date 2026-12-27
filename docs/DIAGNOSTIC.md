# Comprendre le diagnostic de TheAgent 1.0.7

Les cartes décrivent la dernière mesure. Sous la note globale, la ligne des
points retirés détaille ce qui a réellement compté. Une carte peut signaler un
pic alors que la note reste élevée. La mention « Mesure à confirmer » indique
que le pic a eu un effet limité.

## Passerelle

Le Mac envoie trois requêtes ICMP à sa passerelle IPv4, espacées de 250 ms.
Il conserve la médiane des durées observées, le nombre de requêtes et de
réponses ainsi que la dispersion des temps de réponse. Dans l’application,
« gigue » désigne la médiane des écarts absolus au temps médian de la série.
Il faut deux réponses chronométrées pour la calculer. Une ancienne mesure
sans série ICMP garde sa valeur d’origine, sans estimation des pertes.

| Niveau de la carte | Wi-Fi, en ms | Ethernet, en ms | Retrait maximal |
|---|---:|---:|---:|
| Excellent | < 10 | < 2 | 0 |
| Correct | 10 à < 20 | 2 à < 5 | 0 |
| Acceptable | 20 à < 50 | 5 à < 10 | 5 |
| Dégradé | 50 à < 100 | 10 à < 30 | 18 |
| Critique | ≥ 100 | ≥ 30 | 32 |

Le type de connexion détermine les seuils, même si macOS masque le SSID.
Pour les autres interfaces, les seuils historiques restent 10, 20 et 80 ms.

Une réponse absente sur trois fait passer la carte au moins en dégradé,
deux en critique. Les seuils de gigue retenus sont 15 et 30 ms en Wi-Fi,
3 et 10 ms en Ethernet. Ce sont des choix de diagnostic à ajuster avec
l’expérience du parc. Seule la plus forte pénalité confirmée de ces trois
indicateurs compte. En Wi-Fi, le moteur conserve aussi la plus forte
pénalité entre la radio et la passerelle afin de compter la liaison une fois.

## Pics, répétitions et coupures

Une lenteur, une perte partielle ou une gigue élevée retire au maximum
5 points à la première occurrence. Le moteur applique 18 ou 32 points
lorsque le même indicateur franchit le même seuil dans la mesure courante
et dans au moins une des deux précédentes sur la même connexion, sur
120 secondes au maximum. Une perte ponctuelle ne confirme pas une lenteur
précédente. La pénalité disparaît dès le retour à la normale.

Le DNS et HTTPS IPv4 utilisent cette même confirmation. Leurs seuils
respectifs restent 125, 250 et 1 000 ms et 90, 180 et 600 ms, pour des
retraits de 5, 18 et 32 points. HTTPS mesure une requête complète. IPv6
reste informatif. Le calcul du score radio conserve ses poids de 45 % pour
le signal, 35 % pour le rapport signal/bruit et 20 % pour le débit négocié.

Un échec complet de sonde entraîne immédiatement un retrait de 32 points.
Si les trois pings restent sans réponse alors que HTTPS fonctionne, le
diagnostic signale la possibilité d’un filtrage ICMP. L’absence de chemin
réseau retire 45 points et la pression thermique importante 5 points.
Une sonde indisponible ne vaut aucune pénalité. Si au moins deux sondes sont
indisponibles sans autre dégradation manifeste, la note est masquée.

## Référence locale et conclusion

La passerelle dispose d’une référence après 10 mesures valides, calculée sur
120 valeurs au maximum. Le moteur écarte les séries avec pertes de cette
référence. Il tient compte du type de liaison, du SSID et de la passerelle,
du VPN et du proxy. Un changement de borne sur le même réseau nommé
conserve la référence. Si aucun identifiant de réseau fiable n’est disponible,
l’apprentissage se limite à une série continue avec le même contexte local
et la même adresse matérielle d’interface, sans interruption de plus de 120 s.

Une réponse Wi-Fi d’au moins 20 ms qui atteint le double de la référence et
la dépasse d’au moins 10 ms est signalée. Une passerelle habituellement
lente conserve ses seuils absolus. Une réponse acceptable et proche de
l’habitude peut corroborer un problème Internet si HTTPS échoue ou reste lent.

Une composante dégradée ou critique exclut la conclusion « Aucune anomalie ».
Le moteur distingue une variation à confirmer, une cause probable étayée
et une dégradation sans cause établie. Les anciens incidents contradictoires
portent la mention « Ancien diagnostic à nuancer ». Leur contenu d’origine
reste conservé dans l’archive et les exports.
