// Compact language reference (annex A of the specification) and grammar.
public enum Reference {
    /// Text returned by `burin ref` and `burin_ref`.
    public static let compact = """
BURIN — déclaratif, Z vers le haut, liaisons immuables, // commentaires.
EN-TÊTE  units mm|cm|m|in|ft     facets chord: 0.05, angle: 5deg
DÉCLARER let n = e   part n = e (visible)   param n: length = 4 in 2...10 step 0.5 "libellé"
         material m { color: #RRGGBB, metal: 0..1, rough: 0..1, opacity:, emissive: }
         fn f(a: length = 3, …) -> solid { let …  expr }   use "lib.burin" [as x]
         assembly a { part … }  (accès a.part)    check [warn] cond [else "msg"]
UNITÉS   40mm 2in 30deg 0.5rad 100mm2 2cm3 7.85g/cm3. Littéral nu = unité du contexte.
         Valeur typée jamais convertie : i * 25mm (pas i * 25).
OPÉR.    a + b union   a - b différence   a & b intersection   s1 | s2 union de sélections
         [for i in 0..<n, j in 0..<m: e]   if c { a } else { b }   a.f(x) == f(a, x)
PRIMIT.  (centrées XY, posées sur z=0 ; origin: base|center|corner)
         box(x,y,z) cylinder(d:|r:, h:) cone(d1:,d2:,h:) sphere(d:|r:) torus(D:,d:)
         tube(od:,id:,h:) prism(sides:,d:,h:) wedge(x,y,z) text("T", size:, depth:) import("f.stl")
2D       rect circle(d:) ellipse slot(l:,d:) regular(sides:,d:) polygon([(x,y)…])
         sketch(from:).line(to:).arc(to:, r:).close()   .offset .round(corners: all, r:)
         extrude(p, h, twist:, scale:)  revolve(p, angle:) (p = (rayon, hauteur))
         loft([(z, p)…])  sweep(p, along: path)
CHEMINS  polyline([(x,y,z)…]) spline([…]) helix(d:,pitch:,turns:) arc(center:, r:, from:, to:, plane: XZ)
OPS      move(x:,y:,z:) rotate(x:,y:,z:, about: origin|center) scale mirror(YZ) symmetric(YZ)
         on(ref, center: true, gap: 0)  align(x: min|center|max, …, to: ref|0)
         round(sel, r:) chamfer(sel, d:) shell(t:, open: sel) push(sel, by:)
         hole(d:, depth: through|L, from: +Z, at: [(u,v)…]) (commence sur la face extrême côté `from`)
         repeat(n, step: (x,y,z)) repeat(n, around: Z) grid(nx, ny, step: (dx,dy))
         split(XY, at: z) paint(mat|#hex) tag(sel, "nom") union(list)
SÉLECT.  faces(+Z) faces("tag") faces(all)  edges(along: Z) edges(of: s) edges(between: a, b)
         edges(convex|concave|all) edges(sharp: 30deg)  .largest() .extreme(+Z) .nearest(p)
TAGS     box: top bottom left right front back · cylinder: top bottom side · trou: "hole" ou name:
         extrude/loft/sweep: start end side · faces créées par une différence : +cut
MESURES  volume area mass(s, density:) bbox(s).size.z clearance(a,b) section(s, XY, at:) genus count
ERREURS  E2xx unités/types · E401 sélection vide · W701 coupe sans effet · W702 union disjointe
"""

    /// EBNF grammar (§5.17).
    public static let ebnf = """
program        = { statement newline } ;
statement      = units_stmt | facets_stmt | use_stmt | param_stmt | let_stmt
               | part_stmt | material_stmt | fn_stmt | assembly_stmt | check_stmt ;

units_stmt     = "units" length_unit ;
facets_stmt    = "facets" arg { "," arg } ;
use_stmt       = "use" string [ "as" ident ] ;
param_stmt     = "param" ident ":" type "=" expr
                 [ "in" expr ] [ "step" expr ] [ string ] ;
let_stmt       = "let" ident [ ":" type ] "=" expr ;
part_stmt      = "part" ident "=" expr ;
material_stmt  = "material" ident "{" field { "," field } [ "," ] "}" ;
field          = ident ":" expr ;
fn_stmt        = "fn" ident "(" [ fparam { "," fparam } ] ")" [ "->" type ] block ;
fparam         = ident ":" type [ "=" expr ] ;
assembly_stmt  = "assembly" ident "{" { ( part_stmt | let_stmt | assembly_stmt ) newline } "}" ;
check_stmt     = "check" [ "warn" ] expr [ "else" string ] ;

block          = "{" { let_stmt newline } expr "}" ;

expr           = or_expr ;
or_expr        = and_expr { "or" and_expr } ;
and_expr       = cmp_expr { "and" cmp_expr } ;
cmp_expr       = range_expr [ ( "<" | "<=" | ">" | ">=" | "==" | "!=" ) range_expr ] ;
range_expr     = sel_expr [ ( "..<" | "..." ) sel_expr ] ;
sel_expr       = add_expr { "|" add_expr } ;
add_expr       = mul_expr { ( "+" | "-" ) mul_expr } ;
mul_expr       = unary { ( "*" | "/" | "%" | "&" ) unary } ;
unary          = [ "-" | "+" | "not" ] postfix ;
postfix        = primary { "." ident [ call_args ] | call_args | "[" expr "]" } ;
call_args      = "(" [ arg { "," arg } [ "," ] ] ")" ;
arg            = [ ident ":" ] expr ;

primary        = number | string | color | symbol | axis | plane | ident
               | "(" expr { "," expr } ")"
               | "[" [ expr { "," expr } [ "," ] | "for" gen { "," gen } ":" expr ] "]"
               | "if" expr block "else" ( block | if_tail )
               | block ;
if_tail        = "if" expr block "else" ( block | if_tail ) ;
gen            = ident "in" expr ;

type           = "scalar" | "length" | "angle" | "area" | "volume" | "density"
               | "bool" | "string" | "color" | "vec2" | "vec3" | "direction"
               | "profile" | "path" | "solid" | "selection" | "material" | "bbox"
               | "list" "<" type ">" ;

(* Lexique *)
number         = digit { digit } [ "." digit { digit } ] [ ( "e" | "E" ) [ "-" ] digit { digit } ] [ unit ] ;
unit           = "um" | "µm" | "mm" | "cm" | "m" | "in" | "ft"
               | "deg" | "rad" | "turn"
               | "mm2" | "cm2" | "m2" | "mm3" | "cm3" | "m3" | "L"
               | "g/cm3" | "kg/m3" ;
length_unit    = "um" | "µm" | "mm" | "cm" | "m" | "in" | "ft" ;
color          = "#" hex hex hex hex hex hex [ hex hex ] ;
axis           = "X" | "Y" | "Z" ;
plane          = "XY" | "YZ" | "XZ" ;
symbol         = "through" | "all" | "min" | "max" | "center" | "base"
               | "corner" | "origin" | "convex" | "concave" ;
ident          = ( letter | "_" ) { letter | digit | "_" } ;   (* lettres Unicode *)
"""
}
