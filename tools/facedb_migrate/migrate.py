#!/usr/bin/env python3
"""One-time migration of the lab face tool's database to PhotoLab's face database (PLAN.md 8).

Reads the face tool's `facerecognition` table (name, embeddings = pickled {index: 512 floats}, ...)
from its road SQLite file or from the home SQL server, and writes:
  --out FILE.plfaces   PhotoLab's face database (import it with Faces > Import Face Database...)
  --sql FILE.sql       optional: the same people and faces as SQL tables, for the home server

  python3 migrate.py --sqlite /path/to/fdb.sqlite --out Faces.plfaces [--sql faces.sql]
  python3 migrate.py --url 'mysql+pymysql://USER:PASSWORD@HOST/DB' --out Faces.plfaces

The face tool's data is only read. Running it again gives the same ids, so importing a second run
into PhotoLab adds only what is new. Needs numpy (and sqlalchemy + a driver for --url) - the face
tool's own Python environment has them.
"""
import argparse, base64, hashlib, json, pickle, sqlite3, sys, time, uuid

import numpy as np

NS = uuid.UUID('6f1d1e1a-2c3b-4d5e-8f90-a1b2c3d4e5f6')   # PhotoLab migration namespace
ORIGIN = 'migration-facetool'
MODEL = 'w600k_r50'


def rows_sqlite(path, table):
    con = sqlite3.connect('file:' + path + '?mode=ro', uri=True)
    try:
        for name, emb in con.execute(f'SELECT name, embeddings FROM {table}'):
            yield name, emb
    finally:
        con.close()


def rows_url(url, table):
    from sqlalchemy import create_engine, text
    eng = create_engine(url)
    with eng.connect() as c:
        for name, emb in c.execute(text(f'SELECT name, embeddings FROM {table}')):
            yield name, emb


def vectors(blob):
    """The face tool's pickled {index: vector} (or a list), as length-1 float32 vectors."""
    if blob is None:
        return []
    obj = pickle.loads(blob) if isinstance(blob, (bytes, bytearray, memoryview)) else blob
    items = obj.values() if isinstance(obj, dict) else obj
    out = []
    for v in items:
        a = np.asarray(v, dtype=np.float32).reshape(-1)
        n = float(np.linalg.norm(a))
        if a.size == 512 and n > 0 and np.isfinite(a).all():
            out.append(a / n)
    return out


def b64(v):
    return base64.b64encode(np.asarray(v, dtype='<f4').tobytes()).decode('ascii')


def migrate(rows):
    """Records in PhotoLab's format, people sorted by name."""
    recs, seq = [], 0
    at = time.time()
    hlc0 = int(at * 1000) * 1000

    def rec(d):
        nonlocal seq
        seq += 1
        d.update({'o': ORIGIN, 'seq': seq, 'hlc': '%016d-%s' % (hlc0 + seq, ORIGIN), 'at': at})
        recs.append(d)

    people = faces = skipped = 0
    for name, blob in sorted(rows, key=lambda r: str(r[0]).lower()):
        name = str(name).strip()
        if not name:
            continue
        vs = vectors(blob)
        if not vs:
            skipped += 1
            continue
        pid = str(uuid.uuid5(NS, 'person:' + name.lower()))
        rec({'t': 'person', 'id': pid, 'name': name})
        people += 1
        for v in vs:
            fid = str(uuid.uuid5(NS, 'face:' + name.lower() + ':' + hashlib.sha1(v.tobytes()).hexdigest()))
            rec({'t': 'face', 'id': fid, 'person': pid, 'model': MODEL, 'v': b64(v), 'src': 'migrated from the face tool',
                 'box': [], 'score': 0.0, 'by': 'migration', 'confirmed': True})
            faces += 1
    return recs, people, faces, skipped


def write_plfaces(path, recs):
    with open(path, 'w', encoding='utf-8') as f:
        f.write(json.dumps({'photolab-faces': 1, 'created': time.time(), 'migrated': True}) + '\n')
        for r in recs:
            f.write(json.dumps(r, separators=(',', ':')) + '\n')


def sql_quote(s):
    return "'" + str(s).replace("\\", "\\\\").replace("'", "''") + "'"


def write_sql(path, recs):
    with open(path, 'w', encoding='utf-8') as f:
        f.write('-- PhotoLab face database (PLAN.md section 8): people, faces and the change records.\n')
        f.write('CREATE TABLE IF NOT EXISTS pl_people (id CHAR(36) PRIMARY KEY, name VARCHAR(255) NOT NULL, '
                'created DOUBLE, deleted TINYINT DEFAULT 0, merged_into CHAR(36));\n')
        f.write('CREATE TABLE IF NOT EXISTS pl_faces (id CHAR(36) PRIMARY KEY, person_id CHAR(36) NOT NULL, '
                'model VARCHAR(32), vector BLOB NOT NULL, source TEXT, box VARCHAR(80), score FLOAT, '
                'added_by VARCHAR(64), added DOUBLE, confirmed TINYINT DEFAULT 1, deleted TINYINT DEFAULT 0);\n')
        f.write('CREATE TABLE IF NOT EXISTS pl_changes (origin VARCHAR(64), seq BIGINT, hlc VARCHAR(96), '
                'record MEDIUMTEXT, PRIMARY KEY (origin, seq));\n')
        for r in recs:
            if r['t'] == 'person':
                f.write(f"INSERT INTO pl_people (id, name, created) VALUES ({sql_quote(r['id'])}, {sql_quote(r['name'])}, {r['at']});\n")
            elif r['t'] == 'face':
                hexv = base64.b64decode(r['v']).hex()
                f.write(f"INSERT INTO pl_faces (id, person_id, model, vector, source, added_by, added) VALUES "
                        f"({sql_quote(r['id'])}, {sql_quote(r['person'])}, {sql_quote(r['model'])}, X'{hexv}', "
                        f"{sql_quote(r['src'])}, {sql_quote(r['by'])}, {r['at']});\n")
            f.write(f"INSERT INTO pl_changes (origin, seq, hlc, record) VALUES ({sql_quote(r['o'])}, {r['seq']}, "
                    f"{sql_quote(r['hlc'])}, {sql_quote(json.dumps(r, separators=(',', ':')))});\n")


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    src = ap.add_mutually_exclusive_group(required=True)
    src.add_argument('--sqlite', help="the face tool's road database file (fdb.sqlite)")
    src.add_argument('--url', help="the face tool's SQL server, as a SQLAlchemy URL")
    ap.add_argument('--table', default='facerecognition')
    ap.add_argument('--out', required=True, help='the .plfaces file to write')
    ap.add_argument('--sql', help='also write the people and faces as SQL for the home server')
    a = ap.parse_args(argv)
    rows = list(rows_sqlite(a.sqlite, a.table) if a.sqlite else rows_url(a.url, a.table))
    recs, people, faces, skipped = migrate(rows)
    write_plfaces(a.out, recs)
    if a.sql:
        write_sql(a.sql, recs)
    print(f'{people} people, {faces} faces written to {a.out}' + (f' and {a.sql}' if a.sql else '')
          + (f'; {skipped} name(s) without usable faces left out' if skipped else ''))
    return 0


if __name__ == '__main__':
    sys.exit(main())
