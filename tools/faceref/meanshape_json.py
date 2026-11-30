#!/usr/bin/env python3
"""InsightFace's meanshape_68.pkl (a pickled numpy array, 68 x 3) -> meanshape_68.json, for the app.

Only numpy's own array classes may be loaded from the pickle (anything else is refused), so the
file can't run code. Used by CI (tools/fetch_onnxruntime.sh's neighbour step in build.yml); the
result goes to Vendor/insightface/meanshape_68.json and is bundled by tools/build.sh.

  python3 meanshape_json.py meanshape_68.pkl meanshape_68.json
"""
import json, pickle, sys

ALLOWED = {('numpy.core.multiarray', '_reconstruct'), ('numpy._core.multiarray', '_reconstruct'),
           ('numpy', 'ndarray'), ('numpy', 'dtype'), ('numpy.core.multiarray', 'scalar'),
           ('numpy._core.multiarray', 'scalar')}


class OnlyArrays(pickle.Unpickler):
    def find_class(self, module, name):
        if (module, name) not in ALLOWED:
            raise pickle.UnpicklingError(f'refused: {module}.{name}')
        return super().find_class(module, name)


def main():
    src, dst = sys.argv[1], sys.argv[2]
    with open(src, 'rb') as f:
        a = OnlyArrays(f).load()
    rows = [[float(x) for x in r] for r in a.tolist()]
    if len(rows) != 68 or any(len(r) != 3 for r in rows):
        sys.exit(f'unexpected shape: {len(rows)} rows')
    with open(dst, 'w') as f:
        json.dump(rows, f)
    print(f'{dst}: 68 x 3')


if __name__ == '__main__':
    main()
