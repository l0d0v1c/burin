---
name: burin
description: Écrire des modèles 3D dans le langage déclaratif Burin (fichiers .burin) et les vérifier avec la CLI `burin`. À utiliser dès qu'on demande de modéliser une pièce, un objet, un meuble, une scène ou un assemblage 3D en Burin, de produire un fichier .burin, ou d'exporter en GLB, STL, OBJ ou USDZ avec Burin.
---

# Burin : modéliser en 3D par le texte

Burin décrit des solides par un texte court. Un fichier `.burin` est une suite d'instructions évaluées de haut en bas. Chaque `part` devient un solide visible et exportable.

Ce document décrit **la version actuelle** du moteur (lots 0 et 1). N'utilise que ce qui est listé ici : les autres fonctions du langage existent comme noms réservés mais répondent « pas encore disponible ».

## 1. Méthode de travail

1. Écris le fichier `.burin`.
2. Lance `burin check fichier.burin`. Lis **tous** les diagnostics.
3. Corrige, relance, jusqu'à « 0 erreur(s), 0 avertissement(s) ». Les avertissements (`W…`) signalent presque toujours une vraie erreur de placement.
4. Exporte : `burin build fichier.burin -o sortie.glb` (aussi `.stl`, `.obj`, `.usdz`).
5. Contrôle le résumé imprimé par `build` (une ligne par pièce) : taille (`bbox`), volume, nombre de morceaux implicite via `genus`, tags. Une taille absurde révèle une erreur d'unité ou de placement.

Commandes utiles :

```sh
burin check piece.burin                    # évalue + vérifications, sans export
burin build piece.burin -o piece.glb       # mode strict : aucune sortie s'il y a une erreur
burin build piece.burin -o piece.glb --set épaisseur=5mm   # surcharge d'un param
burin inspect piece.burin --json           # résumé, tags, paramètres
burin ref                                  # aide-mémoire du langage
```

Codes de sortie : 0 succès, 1 erreur de langage ou de géométrie, 2 un `check` a échoué, 3 entrée/sortie, 4 limite atteinte.

Si le binaire n'est pas dans le PATH : depuis le dépôt, `swift build -c release` puis `$(swift build -c release --show-bin-path)/burin`.

## 2. Repère et conventions

- **Z vers le haut.** X vers la droite, Y vers le fond.
- Toute primitive est **centrée en X et Y et posée sur z = 0** (le bas de sa boîte englobante est à z = 0). `origin: center` la centre sur les trois axes, `origin: corner` met son coin minimal à l'origine.
- `rotate` tourne **autour de l'origine** par défaut. Tourne donc une pièce **avant** de la déplacer, ou utilise `about: center`.
- Faces d'une boîte : `top` (+Z), `bottom` (−Z), `right` (+X), `left` (−X), `back` (+Y), `front` (−Y).

## 3. Structure d'un fichier

```burin
units mm                       // première instruction, une seule fois

param épaisseur: length = 4 in 2...10 step 0.5 "Épaisseur"
material acier { color: #8CA0B8, metal: 0.9, rough: 0.25 }

let trou = 5                   // valeur intermédiaire, invisible
part plaque = box(40, 20, épaisseur)
    .hole(d: trou, from: +Z, depth: through)
    .paint(acier)

check volume(plaque) > 2cm3 else "plaque trop légère"
```

| Instruction | Rôle |
|---|---|
| `units mm` | Unité des nombres sans suffixe : `um µm mm cm m in ft`. **Obligatoire** dès qu'un nombre nu sert de longueur (sinon E204). |
| `facets chord: 0.05, angle: 5deg` | Finesse des surfaces courbes (défaut 0.1 mm et 6°). |
| `param nom: type = défaut [in min...max] [step pas] ["libellé"]` | Paramètre réglable. |
| `let nom [: type] = expr` | Valeur intermédiaire. |
| `part nom = expr` | Solide visible et exporté. L'expression doit donner un solide. |
| `material nom { color: #RRGGBB, metal: 0..1, rough: 0..1, opacity: 0..1, emissive: #RRGGBB }` | Matériau PBR. |
| `fn nom(a: type = défaut, …) -> type { let …  expr }` | Fonction pure ; utilisable avant sa déclaration. |
| `assembly nom { part … \n let … \n assembly … }` | Groupe hiérarchique ; accès `nom.partie`. |
| `check [warn] condition [else "message"]` | Vérification : erreur E601, ou avertissement W601 avec `warn`. |
| `use "std/visserie.burin" [as vis]` | Bibliothèque (`clearance_hole("M4")` rend un diamètre). |

Types : `scalar length angle area volume density bool string color vec2 vec3 direction solid selection material bbox list<T>`.

## 4. Unités : la règle qui cause le plus d'erreurs

- Suffixes collés au nombre : `40mm`, `1.5in`, `30deg`, `0.5rad`, `0.25turn`, `100mm2`, `2cm3`, `0.5L`, `7.85g/cm3`. Un espace entre le nombre et l'unité est une erreur.
- Un **nombre nu** prend la dimension que le contexte attend : unité de `units` pour une longueur, **degrés** pour un angle.
- Une **valeur déjà typée ne change jamais de dimension**. Les variables de boucle et `len(…)` sont des `scalar` : écris `i * 25mm`, jamais `i * 25` là où une longueur est attendue (E201).
- `length × length → area`, `area × length → volume`, `length / length → scalar`.
- `+`, `-` et les comparaisons exigent la même dimension (`40mm + 30deg` → E201).

```burin
units mm
part rangée = union([for i in 0..<4: box(10, 10, 5).move(x: i * 15mm)])
```

## 5. Syntaxe

- Appel uniforme : `f(a, x: 1)` s'écrit aussi `a.f(x: 1)`. On construit par chaînage.
- Arguments : d'abord les positionnels, puis les nommés `nom: valeur`. Les dimensions ambiguës sont **nommées** : `cylinder(d: 10, h: 5)`, jamais `cylinder(10, 5)`.
- Une instruction finit en fin de ligne, **sauf** :
  - à l'intérieur de `( )` et `[ ]` ;
  - si la ligne finit par un opérateur ou une virgule ;
  - si la ligne suivante commence par `.nom`, par un opérateur binaire (`+`, `-`…) ou par `else`.
- Listes : `[a, b, c]`. Compréhensions : `[for i in 0..<3, j in 0..<2: expr]` (`..<` exclut la borne, `...` l'inclut ; bornes entières sans unité).
- `if c { a } else { b }` est une expression : le `else` est obligatoire.
- Bloc : `{ let a = …` (retour à la ligne) `let b = …` (retour à la ligne) `expression_finale }`.
- Vecteurs : `(x, y)` et `(x, y, z)` ; champs `.x .y .z`. Directions : `+X -Y +Z`, ou `dir(1, 1, 0)`.
- Booléens : `and or not`. Commentaires : `//` et `/* */`. Couleurs : `#RRGGBB` ou `#RRGGBBAA`.
- Les noms peuvent être accentués (`épaisseur`, `poste_pesée`).
- **Noms interdits** (mots réservés) : `units facets use as param let part material fn assembly check warn else if for in step and or not true false`, les valeurs `through all min max center base corner origin convex concave`, les axes et plans `X Y Z XY YZ XZ`, et les noms des fonctions prédéfinies (`box`, `hole`, `round`…). Exemple : `let base = …` est refusé, utilise `socle`.
- Pas de réaffectation : un nom ne se définit qu'une fois (E103).

## 6. Primitives

| Appel | Tags des faces |
|---|---|
| `box(x, y, z)` | `top bottom left right front back` |
| `cylinder(d: 10, h: 5)` ou `cylinder(r: 5, h: 5)` ; `sides: 6` pour un polygone | `top bottom side` |
| `cone(d1: 20, d2: 8, h: 10)` (`d2: 0` pour une pointe) | `top bottom side` |
| `sphere(d: 10)` ou `sphere(r: 5)` | `surface` |
| `torus(D: 40, d: 6)` (diamètre moyen, diamètre du tube) | `surface` |
| `tube(od: 20, id: 16, h: 5)` | `top bottom outer inner` |
| `prism(sides: 6, d: 20, h: 3)` (d = diamètre circonscrit) | `top bottom side` |
| `wedge(x, y, z)` : hauteur z côté −X, pente descendante vers +X | `bottom slope back left right` (`slope` porte aussi `top`) |

Toutes acceptent `origin: base | center | corner`.

## 7. Combiner et placer

| Opération | Effet |
|---|---|
| `a + b`, `a - b`, `a & b` | Union, différence, intersection. |
| `union([a, b, c])` ou `[a, b, c].union()` | Union d'une liste (pas d'avertissement si les morceaux sont disjoints). |
| `difference(a, [t1, t2])`, `intersection([a, b])` | Formes fonctionnelles. |
| `.move(x: 1, y: 2, z: 3)` ou `.move((1, 2, 3))` | Translation. |
| `.rotate(x: 90, y: 0, z: 45, about: origin \| center \| (x, y, z))` | Rotations appliquées dans l'ordre X, Y, Z ; angles nus en degrés. |
| `.scale(2)` ou `.scale(x: 2, z: 0.5)` | Échelle depuis l'origine. |
| `.mirror(YZ)` / `.symmetric(YZ)` | Symétrie / pièce + symétrique. Plans : `YZ` (inverse X), `XZ` (inverse Y), `XY` (inverse Z). |
| `.on(ref, center: true, gap: 0)` | Pose sur le dessus de `ref`. **Centre en XY par défaut** : `center: false` pour garder la position XY. |
| `.align(x: min \| center \| max, y: …, z: …, to: ref \| (x, y, z) \| 0)` | Aligne une borne de la boîte englobante sur celle de `ref` ou sur une coordonnée. |
| `.repeat(n, step: (dx, dy, dz))` | n copies à partir de la position actuelle, unies. |
| `.repeat(n, around: Z, angle: 360deg, about: origin)` | Copies en cercle (sur 360° : réparties ; sinon de 0 à `angle` inclus). |
| `.grid(nx, ny, step: (dx, dy))` | Grille à partir de la position actuelle (non centrée). |
| `.split(XY, at: z)` | Liste `[dessous, dessus]` ; prends un élément avec `[0]`. |
| `.paint(matériau)` ou `.paint(#C0392B)` | Apparence. |

## 8. Usinage

| Opération | Règles |
|---|---|
| `.hole(d: 5, from: +Z, depth: through \| 8, at: [(x, y), …], name: "hole")` | Le trou **part de la face extrême de la pièce dans la direction `from`** (pour `+Z` : le dessus). `from` : `±X ±Y ±Z` seulement. `at` est exprimé dans les deux autres axes : (x, y) pour ±Z, (y, z) pour ±X, (x, z) pour ±Y. Défaut : `[(0, 0)]` et `through`. |
| `.round(edges(…), r: 2)` | Congé. **Uniquement sur des arêtes droites entre deux faces planes** (pas sur le bord d'un cylindre). Erreur E301 si le rayon dépasse la face. |
| `.chamfer(edges(…), d: 1)` | Chanfrein, mêmes limites. |
| `.push(faces(…), by: 3)` | Déplace des faces planes le long de leur normale ; négatif = creuser. |
| `.tag(faces(…), "nom")` | Ajoute un tag aux faces choisies. |

Ordre des opérations :
- Fais congés et chanfreins **avant** les perçages et les booléens avec des cylindres ou des sphères : ensuite, des arêtes courbes apparaissent et `edges(all)` ou `edges(of: …)` en ramassent (E301).
- Un congé crée des arcs. Après `.round(edges(along: Z), r: 4)`, le contour du dessus n'est plus fait que de droites : chanfreine ou arrondis le dessus **d'abord**, puis les arêtes verticales.
- Tu peux toujours restreindre une sélection : `edges(of: faces(+Z)) & edges(along: X)`.

## 9. Sélections

On désigne faces et arêtes par des critères, jamais par un numéro.

- Faces : `faces(+Z)` (normale dans un cône de 5°, réglable avec `tol: 2deg`), `faces("top")` (par tag), `faces(all)`.
- Arêtes : `edges(along: Z)` (droites et parallèles à l'axe), `edges(of: faces(+Z))`, `edges(between: faces(+Z), faces(+X))`, `edges(convex)`, `edges(concave)`, `edges(sharp: 30deg)`, `edges(all)`.
- Combinaisons : `a | b` (union), `a & b` (intersection), `a - b` (différence).
- Affinages : `.largest(n: 1)`, `.smallest(n: 1)`, `.extreme(+Z)`, `.nearest((x, y, z))`.
- Tags posés automatiquement : ceux des primitives (§6) ; `hole` (ou la valeur de `name:`) sur les parois de trou ; `cut` sur toute face créée par une différence ; `round`, `chamfer`, `push` sur les faces créées par ces opérations.
- Une sélection vide donne E401, avec la liste des tags et des orientations présents : lis-la pour corriger.

```burin
units mm
part boîtier = box(60, 40, 20)
    .chamfer(edges(of: faces(+Z)), d: 1)
    .round(edges(along: Z), r: 4)
    .hole(d: 3, depth: 6, at: [(-25, -15), (25, -15), (-25, 15), (25, 15)])
```

## 10. Mesures et vérifications

`volume(s)`, `area(s)`, `mass(s, density: 7.85g/cm3)` (en grammes), `bbox(s)` (champs `.min .max .size .center`, puis `.x .y .z`), `clearance(a, b)` (distance minimale, négative en cas d'interpénétration), `count(sélection, in: s)`, `genus(s)` (nombre de trous traversants), `len(liste)`.
Maths : `sin cos tan` (angle → scalar), `asin acos atan atan2` (→ angle), `sqrt abs floor ceil`.

```burin
units mm
part p = box(40, 20, 4).hole(d: 5)
check genus(p) == 1
check warn bbox(p).size.z <= 180mm else "dépasse le volume d'impression"
```

## 11. Assemblages et scènes

```burin
units m
material tôle { color: #B4B8BF, metal: 0.9, rough: 0.35 }

assembly lampe {
    part pied = cylinder(d: 0.12, h: 0.015)
    part mât  = cylinder(d: 0.012, h: 0.3).on(pied)
    assembly tête {
        part abat_jour = cone(d1: 0.16, d2: 0.06, h: 0.09).on(lampe.mât).paint(tôle)
    }
}
check clearance(lampe.pied, lampe.tête.abat_jour) > 0.1m
```

- Une pièce par objet distinct : ne fusionne pas avec `+` des objets qui ne se touchent pas (W702). Si un objet est fait de morceaux séparés voulus (une rangée de fûts), utilise `union([...])`, `repeat` ou `grid`.
- Deux pièces d'un même assemblage ne doivent pas s'interpénétrer (W704) : pose-les avec `on`, `align`, ou laisse un jeu.
- Dans un assemblage, on désigne une pièce par son nom court ; de l'extérieur, par son chemin (`lampe.tête.abat_jour`). Un assemblage s'utilise comme un solide (union de ses pièces) dans `on`, `+`, `clearance`.
- Pour une scène en mètres, déclare `units m` et donne des dimensions réalistes.
- Les fonctions (`fn`) évitent de répéter un objet : `fn fût() -> solid { … }` puis `fût().repeat(3, step: (0.65, 0, 0))`.

## 12. Pas encore disponible

`text`, `import`, `extrude`, `revolve`, `loft`, `sweep`, `shell`, `section`, `instance`, les profils 2D (`rect`, `circle`, `polygon`, `sketch`…), les chemins (`helix`, `arc`…). Contourne avec les primitives, les booléens, `wedge`, `prism`, `push` et les motifs.

## 13. Diagnostics

| Code | Sens | Correction habituelle |
|---|---|---|
| E101 | Syntaxe | Voir la position ; souvent un mot réservé utilisé comme nom, un `else` manquant, une instruction sans `let`/`part`. |
| E102 | Nom inconnu | Une correction est proposée (« vouliez-vous dire »). |
| E103 | Nom déjà défini | Choisis un autre nom. |
| E201 | Dimensions incompatibles | Ajoute une unité (`i * 10mm`), vérifie angle contre longueur. |
| E202 | Type inattendu | Mauvais type d'argument (sélection de faces au lieu d'arêtes, etc.). |
| E203 | Argument manquant, inconnu ou en double | La liste des arguments valides est donnée. |
| E204 | Pas de `units` | Ajoute `units mm` en tête. |
| E301 | Géométrie impossible | Rayon trop grand, cote négative, arête courbe pour `round`. |
| E401 | Sélection vide | Lis les tags et orientations listés. |
| E501 | Fichier refusé ou illisible | `use` hors du dossier du projet. |
| E601 / W601 | `check` en échec | Les valeurs des deux membres sont affichées. |
| W701 | Soustraction sans effet | L'outil ne touche pas la pièce : vérifie `from:`, `at:`, les `move`. |
| W702 | Union de solides disjoints | Les pièces ne se touchent pas : corrige le placement ou utilise `union([...])`. |
| W704 | Interpénétration dans un assemblage | Décale ou pose avec `on`. |
| W705 | Facettisation grossière | Réduis `facets chord:`. |
| E801 | Limite atteinte | Boucle trop longue, récursion infinie, trop de triangles. |

## 14. Liste de contrôle avant de rendre

- [ ] `units` en tête ; toutes les dimensions réalistes dans cette unité.
- [ ] Aucun mot réservé comme nom (`base`, `center`, `min`, `max`, `all`, `step`…).
- [ ] Les objets posés au sol ont leur bas à z = 0 (primitives) ou sont posés avec `on`.
- [ ] Les rotations sont faites avant les translations (ou `about: center`).
- [ ] `burin check` : 0 erreur, 0 avertissement.
- [ ] Les tailles du résumé de `burin build` correspondent à l'intention.

## 15. Exemple complet

```burin
units mm

param épaisseur: length = 4 in 2...10 step 0.5 "Épaisseur de la bride"
material acier { color: #8CA0B8, metal: 0.9, rough: 0.25 }

fn équerre(l: length = 40, h: length = 30, t: length = 3) -> solid {
    let semelle = box(l, 20, t)
    let aile = box(l, t, h).align(y: max, to: semelle)
    (semelle + aile)
        .round(edges(concave), r: 4)
        .hole(d: 4.5, from: +Z, depth: through, at: [(-l / 3, 0), (l / 3, 0)])
}

part bride = box(40, 20, épaisseur)
    .round(edges(along: Z), r: 2)
    .hole(d: 10, from: +Z, depth: through, name: "alésage")
    .hole(d: 5, from: +Z, depth: through,
          at: [(-14, -5), (-14, 5), (14, -5), (14, 5)])
    .paint(acier)

part support = équerre().move(x: 60).paint(acier)

check volume(bride) > 2cm3 else "bride trop légère"
check genus(support) == 2
```

## 16. Exemples de référence

Dans `references/` : `bride.burin` (pièce paramétrée), `grille.burin` (motifs et sélections), `atelier.burin` (scène de 21 pièces en mètres, avec assemblages imbriqués, fonctions, matériaux et vérifications). Lis `atelier.burin` avant de composer une scène.
