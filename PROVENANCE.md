# Journal de provenance

Règle 4 du §0 : pour chaque algorithme non trivial, la source utilisée. Aucun code source de Sculta ni d'un logiciel sous licence copyleft n'a été consulté. Pour Manifold (Apache-2.0, donc autorisé par le §0), ont été lus les en-têtes publics (`include/manifold/*.h`), les `CMakeLists.txt` et les directives de préprocesseur des fichiers `src/` (recherche des macros `MANIFOLD_*` et des `#include`), uniquement pour l'API et la configuration de compilation.

| Élément | Fichier | Source |
|---|---|---|
| Booléens 3D, enveloppe convexe, coupe plane, distance minimale | `Sources/CManifold/burin_manifold.cpp` | Bibliothèque Manifold, documentation de l'API dans `include/manifold/manifold.h` et `mesh.h` (https://github.com/elalish/manifold). Les `faceID` de `MeshGL64` sont conservés par les booléens : c'est le support de la propagation des tags (K3). |
| Propagation des tags | `Sources/BurinKernel/Solid.swift` | Conception propre : un identifiant de face par face logique, table de métadonnées côté Swift, ré-étiquetage de l'opérande droit quand les identifiants se recouvrent. |
| Nombre de segments d'un cercle (K7) | `Solid.swift` (`segments`) | Géométrie élémentaire : la flèche d'une corde sous-tendant un angle θ sur un cercle de rayon r vaut r(1 − cos(θ/2)), d'où θ = 2·acos(1 − c/r) pour un écart de corde c. Arrondi au multiple de 4 : choix propre. |
| Raccord de deux anneaux de résolutions différentes | `Primitives.swift` (`zip`) | Conception propre : fusion des deux suites d'angles k/n triées, comparées en fractions exactes. |
| Volume signé d'un maillage | `Solid.swift` (`signedVolume`) | Théorème de la divergence appliqué à des tétraèdres origine-triangle (résultat classique). |
| Faces et arêtes logiques | `Topology.swift` | Union-find avec compression de chemin : R. E. Tarjan, « Efficiency of a Good But Not Linear Set Union Algorithm », *Journal of the ACM* 22(2), 1975, doi:10.1145/321879.321884. Convexité d'une arête : position du sommet opposé par rapport au plan de la face voisine (géométrie élémentaire). |
| Congés et chanfreins (K5) | `Features.swift` (`treatEdges`) | Dérivation propre. Cercle de rayon r tangent aux deux faces d'un dièdre d'angle α : distance de l'arête aux points de tangence r/tan(α/2), centre sur la bissectrice à r/sin(α/2). L'outil (région comprise entre l'arête et l'arc) est soustrait pour une arête convexe et ajouté pour une arête concave. |
| Coins sphériques | `Features.swift` (`cornerTools`) | Dérivation propre : la sphère de rayon r centrée au point situé à r des trois faces est contenue dans les trois cylindres de congé ; on retire la région de coin moins cette sphère. Sommets de la région par intersection de triplets de plans (règle de Cramer). |
| Perçage, poussée de faces | `Features.swift` | Conception propre (outils construits puis booléens). |
| Distance d'édition pour les suggestions (E102) | `Diagnostic.swift` | R. A. Wagner, M. J. Fischer, « The String-to-String Correction Problem », *Journal of the ACM* 21(1), 1974, doi:10.1145/321796.321811. |
| Lexer, parser à descente récursive | `Lexer.swift`, `Parser.swift` | Grammaire du §5.17 du cahier des charges ; technique classique de descente récursive avec un niveau de fonction par niveau de priorité. |
| Format GLB | `Writers.swift` | Spécification glTF 2.0, Khronos (https://registry.khronos.org/glTF/specs/2.0/glTF-2.0.html) : en-tête de 12 octets, blocs JSON et BIN alignés sur 4 octets, unités en mètres, axe Y vers le haut. |
| Format STL binaire | `Writers.swift` | Format de fait : en-tête de 80 octets, nombre de triangles sur 32 bits, 50 octets par triangle. |
| Format OBJ et MTL | `Writers.swift` | Format de fait Wavefront ; mots-clés `Pr` et `Pm` de l'extension PBR courante. |
| Archive ZIP et CRC-32 | `Zip.swift` | PKWARE, *APPNOTE.TXT — .ZIP File Format Specification* (https://pkware.cachefly.net/webdocs/casestudies/APPNOTE.TXT) : en-têtes locaux, répertoire central, enregistrement de fin, CRC-32 de polynôme 0xEDB88320. |
| USDZ | `BurinApple/AppleExport.swift` | Spécification USDZ, OpenUSD (https://openusd.org/release/spec_usdz.html) : archive ZIP non compressée, données de chaque fichier alignées sur 64 octets, premier fichier = couche USD. La couche USDC est écrite par Model I/O. |
| Générateur pseudo-aléatoire du fuzzing | `Tests/BurinKernelTests/KernelTests.swift` | SplitMix64 : G. L. Steele, D. Lea, C. H. Flood, « Fast splittable pseudorandom number generators », OOPSLA 2014, doi:10.1145/2660193.2660195. |
| Empreinte de maillage des tests de déterminisme | `Tests/BurinLangTests/IntegrationTests.swift` | Hachage FNV-1a, Fowler, Noll et Vo (http://www.isthe.com/chongo/tech/comp/fnv/). |
| Diamètres de passage de vis | `Sources/BurinSession/std/visserie.burin` | ISO 273, série moyenne. **La norme n'a pas été consultée** (document payant) : valeurs usuelles reprises de mémoire, à contrôler contre le texte de la norme avant toute publication. |

Les DOI ont été vérifiés via l'API Crossref (titre et auteurs) le 18 décembre 2026 ; les URL ci-dessus répondaient HTTP 200 à la même date.
