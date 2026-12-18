// Implementation of the C boundary. Every entry point catches C++ exceptions
// so that nothing unwinds into Swift.
#include "burin_manifold.h"

#include <vector>

#include "manifold/manifold.h"

using manifold::Manifold;
using manifold::MeshGL64;
using manifold::OpType;

struct BMSolid {
  Manifold m;
};

struct BMMesh {
  MeshGL64 mesh;
};

static OpType toOp(int op) {
  switch (op) {
    case BM_SUBTRACT:
      return OpType::Subtract;
    case BM_INTERSECT:
      return OpType::Intersect;
    default:
      return OpType::Add;
  }
}

extern "C" {

BMSolid *bm_from_mesh(const double *positions, size_t vertCount,
                      const uint64_t *tris, size_t triCount,
                      const uint64_t *faceIDs, int *status) {
  try {
    MeshGL64 mesh;
    mesh.numProp = 3;
    mesh.vertProperties.assign(positions, positions + 3 * vertCount);
    mesh.triVerts.assign(tris, tris + 3 * triCount);
    if (faceIDs != nullptr) mesh.faceID.assign(faceIDs, faceIDs + triCount);
    Manifold m(mesh);
    int st = static_cast<int>(m.Status());
    if (status) *status = st;
    if (st != 0) return nullptr;
    return new BMSolid{m};
  } catch (...) {
    if (status) *status = -1;
    return nullptr;
  }
}

BMSolid *bm_empty(void) { return new BMSolid{Manifold()}; }

void bm_free(BMSolid *s) { delete s; }

BMSolid *bm_boolean(const BMSolid *a, const BMSolid *b, int op) {
  try {
    return new BMSolid{a->m.Boolean(b->m, toOp(op))};
  } catch (...) {
    return nullptr;
  }
}

BMSolid *bm_batch(const BMSolid *const *solids, size_t count, int op) {
  try {
    std::vector<Manifold> list;
    list.reserve(count);
    for (size_t i = 0; i < count; ++i) list.push_back(solids[i]->m);
    return new BMSolid{Manifold::BatchBoolean(list, toOp(op))};
  } catch (...) {
    return nullptr;
  }
}

BMSolid *bm_transform(const BMSolid *s, const double *m) {
  try {
    manifold::mat3x4 t;
    for (int c = 0; c < 4; ++c)
      for (int r = 0; r < 3; ++r) t[c][r] = m[c * 3 + r];
    return new BMSolid{s->m.Transform(t)};
  } catch (...) {
    return nullptr;
  }
}

void bm_split_plane(const BMSolid *s, const double *normal, double offset,
                    BMSolid **below, BMSolid **above) {
  try {
    auto parts = s->m.SplitByPlane(
        manifold::vec3(normal[0], normal[1], normal[2]), offset);
    // SplitByPlane returns (positive side, negative side).
    *above = new BMSolid{parts.first};
    *below = new BMSolid{parts.second};
  } catch (...) {
    *above = nullptr;
    *below = nullptr;
  }
}

BMSolid *bm_hull(const BMSolid *s) {
  try {
    return new BMSolid{s->m.Hull()};
  } catch (...) {
    return nullptr;
  }
}

BMSolid *bm_hull_points(const double *points, size_t count) {
  try {
    std::vector<manifold::vec3> pts;
    pts.reserve(count);
    for (size_t i = 0; i < count; ++i)
      pts.emplace_back(points[3 * i], points[3 * i + 1], points[3 * i + 2]);
    return new BMSolid{Manifold::Hull(pts)};
  } catch (...) {
    return nullptr;
  }
}

int bm_status(const BMSolid *s) {
  try {
    return static_cast<int>(s->m.Status());
  } catch (...) {
    return -1;
  }
}

int bm_is_empty(const BMSolid *s) { return s->m.IsEmpty() ? 1 : 0; }
size_t bm_num_tri(const BMSolid *s) { return s->m.NumTri(); }
size_t bm_num_vert(const BMSolid *s) { return s->m.NumVert(); }
double bm_volume(const BMSolid *s) { return s->m.Volume(); }
double bm_area(const BMSolid *s) { return s->m.SurfaceArea(); }
int bm_genus(const BMSolid *s) { return s->m.Genus(); }
double bm_tolerance(const BMSolid *s) { return s->m.GetTolerance(); }

size_t bm_num_components(const BMSolid *s) {
  try {
    return s->m.Decompose().size();
  } catch (...) {
    return 0;
  }
}

void bm_bbox(const BMSolid *s, double *out6) {
  manifold::Box b = s->m.BoundingBox();
  out6[0] = b.min.x;
  out6[1] = b.min.y;
  out6[2] = b.min.z;
  out6[3] = b.max.x;
  out6[4] = b.max.y;
  out6[5] = b.max.z;
}

double bm_min_gap(const BMSolid *a, const BMSolid *b, double searchLength) {
  try {
    return a->m.MinGap(b->m, searchLength);
  } catch (...) {
    return -1;
  }
}

BMMesh *bm_get_mesh(const BMSolid *s) {
  try {
    return new BMMesh{s->m.GetMeshGL64()};
  } catch (...) {
    return nullptr;
  }
}

size_t bm_mesh_vert_count(const BMMesh *m) { return m->mesh.NumVert(); }
size_t bm_mesh_tri_count(const BMMesh *m) { return m->mesh.NumTri(); }

void bm_mesh_copy(const BMMesh *m, double *positions, uint64_t *tris,
                  uint64_t *faceIDs) {
  const auto &mesh = m->mesh;
  const size_t nv = mesh.NumVert();
  const size_t np = mesh.numProp;
  for (size_t v = 0; v < nv; ++v)
    for (size_t k = 0; k < 3; ++k)
      positions[3 * v + k] = mesh.vertProperties[np * v + k];
  // Property vertices that share a position are listed in the merge vectors;
  // resolve them so that the returned triangles are welded.
  std::vector<uint64_t> remap(nv);
  for (size_t v = 0; v < nv; ++v) remap[v] = v;
  for (size_t i = 0; i < mesh.mergeFromVert.size(); ++i)
    remap[mesh.mergeFromVert[i]] = mesh.mergeToVert[i];
  for (size_t i = 0; i < mesh.triVerts.size(); ++i)
    tris[i] = remap[mesh.triVerts[i]];
  const size_t nt = mesh.NumTri();
  for (size_t i = 0; i < nt; ++i)
    faceIDs[i] = i < mesh.faceID.size() ? mesh.faceID[i] : 0;
}

void bm_mesh_free(BMMesh *m) { delete m; }

}  // extern "C"
