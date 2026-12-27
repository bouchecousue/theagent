# Identifier un équipement à partir de son adresse MAC

TheAgent cherche sur le Mac à quelle organisation l’IEEE a attribué le préfixe
d’une adresse MAC. Cette recherche fonctionne hors ligne. Elle ne transmet
aucune adresse MAC à l’IEEE ni à un autre service.

L’organisation enregistrée peut être le fabricant de la carte réseau.
Le résultat ne suffit donc pas à identifier le modèle de l’équipement.
TheAgent ignore les adresses multicast, les adresses administrées localement
et l’adresse entièrement nulle. Il essaie d’abord le préfixe le plus précis,
sur 36 bits, puis sur 28 et enfin sur 24 bits.

## Origine des données

[Le fichier embarqué](../Resources/IEEEOUI.tsv) provient des trois registres
publics de l’[IEEE Registration Authority](https://standards.ieee.org/products-programs/regauth/).

| Registre | Préfixe | Fichier source |
| --- | --- | --- |
| MA-L | 24 bits | [oui.csv](https://standards-oui.ieee.org/oui/oui.csv) |
| MA-M | 28 bits | [mam.csv](https://standards-oui.ieee.org/oui28/mam.csv) |
| MA-S | 36 bits | [oui36.csv](https://standards-oui.ieee.org/oui36/oui36.csv) |

L’en-tête du TSV donne la date de génération en UTC, les URL et les empreintes
SHA-256 des fichiers d’origine. Chaque ligne conserve la longueur du préfixe,
sa valeur hexadécimale et le nom de l’organisation, séparés par des tabulations.
Les adresses postales sont écartées. Si plusieurs organisations partagent un
préfixe historique, leurs noms figurent sur une seule ligne, séparés par ` / `.

La licence MIT couvre le code de TheAgent. Pour les données, la
[notice de redistribution du paquet Debian ieee-data](https://sources.debian.org/src/ieee-data/20240722/debian/copyright/)
rapporte que l’IEEE ne revendique pas de droit d’auteur sur sa liste publique
OUI et n’en restreint pas la redistribution. L’IEEE recommande de récupérer les
données directement à la source et de les actualiser régulièrement.

## Actualiser la base avant une compilation

Cette opération concerne la personne qui prépare une nouvelle version.
L’application ne télécharge jamais les registres. Le script utilise Python 3.8
ou plus récent et curl. L’[IEEE limite les téléchargements à une fois par jour](https://regauth.standards.ieee.org/standards-ra-web/pub/view.html).

Depuis la racine du dépôt, lancez la mise à jour puis examinez le résultat.

```sh
./script/update_ieee_oui.sh
git diff --stat -- Resources/IEEEOUI.tsv
head -n 7 Resources/IEEEOUI.tsv
```

Si vous avez déjà les trois CSV, placez-les dans le même dossier avec leurs
noms d’origine. Pour vérifier une conversion sans accès réseau et sans toucher
au fichier embarqué, choisissez une autre destination.

```sh
./script/update_ieee_oui.sh --from-dir ./mes-csv --output .build/IEEEOUI.tsv
```

Le script vérifie les colonnes, les préfixes, les noms et un nombre minimal
d’entrées par registre avant de remplacer le fichier de destination. En cas
d’échec, il conserve la version précédente. Recompilez TheAgent pour intégrer
le nouveau fichier dans l’application.
