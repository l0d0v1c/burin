# Dépendances tierces

Toutes les dépendances sont sous licence permissive (§12 du cahier des charges).

| Dépendance | Version | Usage | Licence | Emplacement |
|---|---|---|---|---|
| Manifold | v3.5.5 (commit `32271a1`) | Booléens 3D, enveloppe convexe, coupe par un plan | Apache-2.0 | `Sources/CManifold/manifold/` (copie des dossiers `src/` et `include/`, texte de licence dans `LICENSE`) |
| swift-argument-parser | 1.5.0 | CLI | Apache-2.0 | dépendance SwiftPM |

Notes :

- Le module 2D de Manifold (`cross_section`, fondé sur Clipper2) n'est pas compilé pour l'instant : il servira aux profils 2D du lot 2. Clipper2 n'est donc pas encore inclus.
- Manifold est compilé sans parallélisme (`MANIFOLD_PAR=-1`), ce qui exclut TBB et garantit l'ordre des résultats (exigence E4).
- Aucun fichier de Manifold n'a été modifié. Le seul code ajouté côté C++ est `Sources/CManifold/burin_manifold.cpp` (frontière C, exigence A3).
- Outil de test utilisé ponctuellement, non distribué : Khronos glTF-Validator (Apache-2.0), installé localement dans `tmp/` pour valider les GLB produits.
