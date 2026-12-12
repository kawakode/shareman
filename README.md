<p align="center">
  <img src="docs/images/shareman-readme.png" alt="ShareMan" width="320">
</p>

<p align="center">
  <strong>Trouvez les partages NFS et SMB de votre réseau, et montez-les sur votre Mac en un clic.</strong><br>
  Sans <code>sudo</code>, sans configuration.
</p>

<p align="center">
  <a href="https://github.com/kawakode/shareman/releases/latest"><strong>Télécharger</strong></a> ·
  <a href="https://shareman.kawa.zip/">Site web</a> ·
  <a href="https://shareman.kawa.zip/guide.html">Guide</a>
</p>

---

## En bref

- **Trouve** les serveurs de votre réseau local, via Bonjour et un scan rapide du sous-réseau. NFS d'abord, SMB ensuite.
- **Liste** les exports NFS et les partages SMB de chaque serveur.
- **Monte** le partage choisi dans `/Volumes`, comme « Se connecter au serveur » du Finder. Le trousseau est utilisé automatiquement.
- **Ajoute** un partage monté aux favoris de la barre latérale du Finder, d'un clic sur l'étoile.
- **Scan approfondi** pour les serveurs NFS discrets, qui ne s'annoncent pas et répondent mal au scan normal.

## Installation

1. Téléchargez le `.dmg` de la [dernière version](https://github.com/kawakode/shareman/releases/latest).
2. Ouvrez-le et glissez ShareMan dans le dossier **Applications**.
3. Au premier scan, macOS demande l'accès au **réseau local** : acceptez, sinon aucun serveur ne sera trouvé.

Il faut macOS 13 Ventura ou plus récent.

## Utilisation

À gauche, les serveurs trouvés. À droite, les partages du serveur choisi, avec un bouton **Monter** (ou **Ouvrir** et **Démonter** s'il est déjà monté).

La barre d'outils permet de choisir NFS, SMB ou les deux et de lancer un scan. Le bouton d'options, à côté, active le scan approfondi et indique un sous-réseau précis (ex. `10.0.0.0/24`). Un serveur introuvable peut être ajouté à la main par son adresse IP.

Les exports NFS sont montés en **NFSv3** par défaut, la version la plus fiable avec macOS. Le menu **Version**, au-dessus des exports d'un serveur, permet de choisir NFSv4.0, NFSv4.1 ou de laisser macOS décider ; le choix est gardé pour chaque serveur. macOS ne permet pas d'imposer la version pour un montage dans `/Volumes` : un partage monté en NFSv4 va donc dans `~/ShareMan`.

## Ligne de commande

ShareMan existe aussi en ligne de commande, `shareman` :

```sh
shareman                                  # cherche les serveurs et liste leurs partages
shareman mount nas.local:/volume1/media   # monte un partage dans /Volumes (NFSv3)
shareman mount nas.local:/volume1/media --nfs-version 4   # en NFSv4, dans ~/ShareMan
shareman favorite add /Volumes/media      # l'ajoute aux favoris du Finder
```

L'outil est fourni avec chaque version (`shareman-macos.zip`). Toutes les commandes et options sont dans le [guide](https://shareman.kawa.zip/guide.html#ligne-de-commande).

## Compiler depuis les sources

Il faut Xcode ou les Command Line Tools (`xcode-select --install`).

```sh
scripts/build-app.sh --install   # ShareMan.app dans /Applications
swift build -c release           # l'outil shareman, dans .build/release/
swift test                       # les tests
```

## Problèmes courants

Voir le [guide](https://shareman.kawa.zip/guide.html#problemes) : app bloquée par macOS, aucun serveur trouvé, « accès refusé » en NFS, partages SMB invisibles.

## Structure du projet

| Dossier | Contenu |
| --- | --- |
| `Sources/ShareManCore` | Le moteur : découverte, listes de partages, montage |
| `Sources/ShareManApp` | L'application SwiftUI |
| `Sources/shareman` | L'outil en ligne de commande |
| `Tests/ShareManCoreTests` | Les tests unitaires |
| `scripts/build-app.sh` | Fabrique `ShareMan.app` |
| `docs/` | Le site web et le guide (GitHub Pages, FR/EN) |
| `assets/branding/` | Icône et logos originaux |
