// Thin C boundary around the Manifold library.
// No Manifold type crosses this header (requirement A3): Swift only sees
// opaque handles and flat double / uint64 buffers.
#ifndef BURIN_MANIFOLD_H
#define BURIN_MANIFOLD_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct BMSolid BMSolid;
typedef struct BMMesh BMMesh;

enum BMOp { BM_ADD = 0, BM_SUBTRACT = 1, BM_INTERSECT = 2 };

/// Builds a solid from an indexed triangle mesh (double precision).
/// `positions` holds 3 * vertCount doubles, `tris` 3 * triCount indices,
/// `faceIDs` triCount ids (may be NULL). Returns NULL on failure and writes
/// the Manifold status code in `status` (0 = no error).
BMSolid *bm_from_mesh(const double *positions, size_t vertCount,
                      const uint64_t *tris, size_t triCount,
                      const uint64_t *faceIDs, int *status);
BMSolid *bm_empty(void);
void bm_free(BMSolid *s);

BMSolid *bm_boolean(const BMSolid *a, const BMSolid *b, int op);
BMSolid *bm_batch(const BMSolid *const *solids, size_t count, int op);
/// `m` is a 3x4 column-major affine matrix (12 doubles).
BMSolid *bm_transform(const BMSolid *s, const double *m);
/// Splits by the plane n.x = offset; writes the two halves (below, above).
void bm_split_plane(const BMSolid *s, const double *normal, double offset,
                    BMSolid **below, BMSolid **above);
BMSolid *bm_hull(const BMSolid *s);
/// Convex hull of `count` points (3 doubles each).
BMSolid *bm_hull_points(const double *points, size_t count);

int bm_status(const BMSolid *s);
int bm_is_empty(const BMSolid *s);
size_t bm_num_tri(const BMSolid *s);
size_t bm_num_vert(const BMSolid *s);
double bm_volume(const BMSolid *s);
double bm_area(const BMSolid *s);
int bm_genus(const BMSolid *s);
size_t bm_num_components(const BMSolid *s);
double bm_tolerance(const BMSolid *s);
/// Writes min.xyz then max.xyz.
void bm_bbox(const BMSolid *s, double *out6);
double bm_min_gap(const BMSolid *a, const BMSolid *b, double searchLength);

BMMesh *bm_get_mesh(const BMSolid *s);
size_t bm_mesh_vert_count(const BMMesh *m);
size_t bm_mesh_tri_count(const BMMesh *m);
/// Copies positions (3 * vertCount doubles), triangles and face ids.
void bm_mesh_copy(const BMMesh *m, double *positions, uint64_t *tris,
                  uint64_t *faceIDs);
void bm_mesh_free(BMMesh *m);

#ifdef __cplusplus
}
#endif

#endif
