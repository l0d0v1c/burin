# Burin

Moteur de modélisation 3D déclaratif et son langage, d'après le *Cahier des charges Burin* (v0.1, 18 décembre 2026). Ce dépôt contient les **lots 0 et 1** (prototype et noyau + langage de base), plus ce que l'exemple de la bride exige au-delà du lot 1 : congés sur arêtes planes, sélections d'arêtes, matériaux et `check`.

```burin
units mm
param épaisseur: length = 4 in 2...10 step 0.5 "Épaisseur de la bride"
material acier { color: #8CA0B8, metal: 0.9, rough: 0.25 }

part bride = box(40, 20, épaisseur)
    .round(edges(along: Z), r: 2)
    .hole(d: 10, from: +Z, depth: through, name: "alésage")
    .hole(d: 5, from: +Z, depth: through,
          at: [(-14, -5), (-14, 5), (14, -5), (14, 5)])
    .paint(acier)

check volume(bride) > 2cm3 else "bride trop légère"
```

## Rendus

Les quatre images sortent des exemples du dossier `examples/`, exportés en USDZ par `burin build`. Burin n'a pas encore de moteur de rendu (prévu au lot 3) : les images sont produites par un petit script SceneKit, `scripts/render.swift`.

<p align="center">
  <img src="docs/images/bride.jpg" width="49%" alt="Bride : plaque de 40 × 20 mm aux coins arrondis, un alésage central et quatre trous de fixation">
  <img src="docs/images/grille.jpg" width="49%" alt="Grille : plaque portant douze plots cylindriques en trois rangées">
</p>
<p align="center">
  <img src="docs/images/atelier.jpg" width="100%" alt="Scène d'atelier : poste de pesée au centre, établi, étagère, fûts, caisses et transpalette">
</p>
<p align="center">
  <img src="docs/images/pesee.jpg" width="100%" alt="Gros plan sur le poste de pesée : plateau, palette chargée de cartons et terminal sur colonne">
</p>

- `examples/bride.burin` : la pièce de référence du cahier des charges (§5.2), 14 lignes.
- `examples/grille.burin` : motifs par compréhension de liste (§5.18), avec la teinte par défaut du script de rendu.
- `examples/atelier.burin` : 21 pièces en mètres, assemblages imbriqués, fonctions, matériaux et deux `check`. Évaluation en ≈ 185 ms.

Pour reproduire :

```sh
burin build examples/atelier.burin -o tmp/atelier.usdz
swiftc -O scripts/render.swift -o tmp/render
tmp/render tmp/atelier.usdz atelier.png 0.75 0.75 1 1.35        # direction de vue (Y vers le haut), zoom
tmp/render tmp/atelier.usdz pesee.png 1 0.7 1.1 4.2 -0.2 0.6 0  # + point visé, en mètres
```

## Écrire du Burin avec une IA

`skill/burin/SKILL.md` décrit le langage tel qu'il est implémenté, avec la méthode de travail (écrire, `burin check`, corriger) et les pièges courants. Il se charge comme skill dans Claude ou se colle dans le prompt système d'un autre modèle.

## Construire et tester

Prérequis : Swift 6 (testé avec Swift 6.4 / Xcode 27 sur macOS 27, Apple Silicon).

```sh
swift build -c release
swift test
.build/out/Products/Release/burin build examples/bride.burin -o bride.glb -o bride.stl -o bride.obj -o bride.usdz
.build/out/Products/Release/burin check examples/bride.burin --set épaisseur=3mm
.build/out/Products/Release/burin inspect examples/grille.burin --json
.build/out/Products/Release/burin ref
```

Le chemin du binaire dépend de la version de SwiftPM : `swift build -c release --show-bin-path` l'indique.

Codes de sortie de la CLI (§9) : 0 succès, 1 erreur de langage ou de géométrie, 2 vérification `check` en échec, 3 entrée/sortie, 4 limite atteinte. Le mode strict est le défaut : à la moindre erreur, aucun fichier n'est écrit. `--lenient` exporte les pièces valides.

## Architecture (§4)

| Paquet | Rôle | Dépendances |
|---|---|---|
| `CManifold` | Manifold v3.5.5 compilé par SwiftPM, derrière une frontière C (`burin_manifold.h`) | — |
| `BurinKernel` | Solides, faces et arêtes logiques, tags, sélections, primitives, congés, chanfreins, perçages | `CManifold` |
| `BurinLang` | Lexer, parser, unités, évaluation, diagnostics, référence compacte | `BurinKernel` |
| `BurinIO` | Writers GLB, STL, OBJ+MTL, ZIP sans Foundation | `BurinKernel` |
| `BurinSession` | Façade partagée CLI/MCP, chargement des bibliothèques, résumés, exports | les trois précédents |
| `BurinApple` | USDZ (Model I/O), conversion RealityKit | macOS uniquement |
| `BurinCLI` | Exécutable `burin` | `BurinSession` |

`BurinKernel`, `BurinLang` et `BurinIO` n'importent aucun framework Apple (règle A1). Aucun type Manifold ne sort de `CManifold` (règle A3).

## État par rapport au cahier des charges

**Fait et testé**

- Langage : tout le §5.17 se parse (y compris `fn`, `assembly`, `use`, compréhensions, blocs, `if`). Unités typées avec dimensions, littéraux sans unité adoptant le contexte, E204 sans `units`.
- Primitives `box`, `cylinder`, `cone`, `sphere`, `torus`, `tube`, `prism`, `wedge`, avec leurs tags et `origin:`.
- Booléens (`+ - &`, `union`, `difference`, `intersection`) avec propagation des tags et tag `cut` ; `move`, `rotate`, `scale`, `mirror`, `symmetric`, `on`, `align`, `repeat`, `grid`, `split`, `paint`, `tag`, `push`.
- `round` et `chamfer` sur arêtes rectilignes entre faces planes, convexes ou concaves, avec calottes sphériques aux coins de trois congés (K5) ; `hole` (traversant ou borgne, six directions).
- Sélections de faces et d'arêtes, combinaisons, affinages ; E401 avec tags et orientations.
- Mesures : `volume`, `area`, `mass`, `bbox`, `clearance`, `count`, `genus`.
- Diagnostics texte et JSON avec corrections (`fixes`), atomicité par instruction (E3), limites (E801), déterminisme (E4), validation K2 de chaque pièce.
- Exports GLB (hiérarchie, matériaux PBR, mètres, Y vers le haut), STL binaire, OBJ+MTL, USDZ.
- Tests : 308 cas de conformité (`Tests/BurinLangTests/Conformance/*.burintest`), tests du noyau dont un fuzzing de 360 booléens à graine fixe, balayages paramétriques (S1), déterminisme, writers, USDZ et RealityKit.

**Écarts assumés**

- Le typage des dimensions est vérifié à l'évaluation, pas avant : une erreur d'unité dans une branche `if` jamais prise n'est pas signalée.
- Une ligne qui commence par un opérateur binaire ou par `else` continue l'expression précédente. Le §5.3 ne le prévoit pas, mais l'exemple « grille » du §5.18 en a besoin.
- W702 n'est émis que pour l'opérateur `+` : `union([...])`, `repeat` et `grid` produisent souvent des morceaux disjoints volontairement.
- Hors du dossier du projet, seuls les fichiers `std/…` de la bibliothèque livrée sont lisibles par `use`.
- `wedge` : `slope` porte aussi le tag `top` (le §5.7 liste six tags pour cinq faces).
- `round` ne vérifie que la place disponible arête par arête : deux congés qui se chevauchent sur une face trop étroite ne sont pas détectés.

**Pas encore fait (lots 2 et suivants)** : profils 2D, `extrude`, `revolve`, `loft`, `sweep`, `shell`, `text`, `import`, `section`, `instance`, 3MF, STEP, SVG, W703, E303, cache incrémental (E2), app SwiftUI, serveur MCP, GBNF, rendu hors écran. Ces fonctions existent comme noms réservés et répondent E202 « pas encore disponible ».

## Performances mesurées

Mac Apple M2 Max (le §10 vise un M1), compilation release, 18 décembre 2026 :

| Mesure | Cible | Mesuré |
|---|---|---|
| Évaluation à froid de la bride | < 20 ms | 9,6 à 14,5 ms |
| Booléen `box − cylinder` (lot 0) | < 10 ms | ≈ 1 ms |
| Démarrage de la CLI | < 50 ms | ≈ 9 ms |
| Taille du binaire CLI (moteur compris) | < 15 Mo | 3,2 Mo |

## Précision (K1)

Manifold calcule en double précision et `MeshGL64` restitue des doubles : la chaîne est en double de bout en bout dans le moteur (test `doublePrecisionRoundTrip`). La précision tombe à 32 bits uniquement à l'écriture des formats qui l'imposent : GLB (accesseurs `FLOAT`), STL, USDZ. Les identifiants de face sont stockés sur 32 bits par Manifold ; Burin les alloue entre 2³⁰ et 2³¹.

Voir aussi `PROVENANCE.md` (sources des algorithmes) et `THIRD_PARTY.md` (licences).

## Licence

Burin est distribué sous licence Apache 2.0 : voir `LICENSE`. Les dépendances, Manifold comprise, sont elles aussi sous Apache 2.0 (détail dans `THIRD_PARTY.md`).
