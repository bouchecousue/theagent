# TheAgent

**TheAgent est le médecin du réseau vu depuis le Mac.** La V1 observe le poste,
effectue quelques sondes légères et explique la cause probable d’une dégradation
avec ses preuves, ses limites et une prochaine action sûre.

## V1 locale

- application native SwiftUI pour macOS 14 et versions ultérieures ;
- présence discrète dans la barre des menus et fenêtre de diagnostic ;
- état du chemin réseau, interface active, adresses, Wi‑Fi CoreWLAN lorsque
  disponible, VPN/proxy et état thermique ;
- sondes séparées vers la passerelle, le DNS système et une destination HTTPS ;
- moteur local `Observation → Preuve → Hypothèse → Confiance → Explication` ;
- chronologie locale de 90 jours, regroupée par réseau, et incidents manuels avant/après le signalement ;
- identification locale de la connexion utilisée, de la passerelle et des constructeurs via une base IEEE OUI hors ligne ;
- onboarding séquentiel pour les autorisations Réseau local et Localisation ;
- écoute passive LLDP/CDP bornée via un daemon signé, activé explicitement, et export JSON explicite.

TheAgent dit **« aucune anomalie détectée par les tests réalisés »**, jamais
« tout le réseau est sain ».

Le [barème de la 1.0.7](docs/DIAGNOSTIC.md) détaille les seuils Wi-Fi et Ethernet,
la confirmation des pics et la référence apprise par réseau.

## Construire et lancer

```bash
xcodegen generate
./script/build_and_run.sh
```

Tests :

```bash
xcodebuild -project TheAgent.xcodeproj -scheme TheAgent \
  -destination 'platform=macOS' test
```

La direction produit détaillée est dans [docs/PRODUCT_V1.md](docs/PRODUCT_V1.md).
La signature, la notarisation et le profil MDM sont documentés dans
[docs/DEPLOYMENT.md](docs/DEPLOYMENT.md).
