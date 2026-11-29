"""The migration tool against a made-up face tool database (the face tool's table layout)."""
import base64, json, os, pickle, sqlite3, sys
import numpy as np

sys.path.insert(0, os.path.join(os.path.dirname(__file__), '..'))
import migrate  # noqa: E402


def make_old_db(path):
    rng = np.random.default_rng(1)
    con = sqlite3.connect(path)
    con.execute('CREATE TABLE facerecognition (name VARCHAR PRIMARY KEY, embeddings BLOB, simple BLOB, entries INTEGER, data TEXT)')
    people = {'Ann Example': 3, 'Bob Example': 1, 'Empty Example': 0}
    for name, n in people.items():
        embs = {i: (rng.standard_normal(512) * 0.05).astype(np.float64) for i in range(n)}   # not length 1, like averages
        con.execute('INSERT INTO facerecognition VALUES (?,?,?,?,?)', (name, pickle.dumps(embs), pickle.dumps({}), n, None))
    con.commit()
    con.close()


def read(path):
    lines = open(path, encoding='utf-8').read().splitlines()
    return json.loads(lines[0]), [json.loads(l) for l in lines[1:]]


def test_migrate(tmp_path):
    old = str(tmp_path / 'fdb.sqlite')
    make_old_db(old)
    out, sql = str(tmp_path / 'Faces.plfaces'), str(tmp_path / 'faces.sql')
    assert migrate.main(['--sqlite', old, '--out', out, '--sql', sql]) == 0
    head, recs = read(out)
    assert head['photolab-faces'] == 1
    people = [r for r in recs if r['t'] == 'person']
    faces = [r for r in recs if r['t'] == 'face']
    assert [p['name'] for p in people] == ['Ann Example', 'Bob Example']        # the empty one left out
    assert len(faces) == 4
    for f in faces:
        v = np.frombuffer(base64.b64decode(f['v']), dtype='<f4')
        assert v.size == 512 and abs(np.linalg.norm(v) - 1) < 1e-5              # length 1
    assert [r['seq'] for r in recs] == list(range(1, len(recs) + 1))
    assert all(r['o'] == migrate.ORIGIN for r in recs)
    # The face tool's file is unchanged; a second run gives the same ids.
    out2 = str(tmp_path / 'again.plfaces')
    migrate.main(['--sqlite', old, '--out', out2])
    _, recs2 = read(out2)
    assert [r.get('id') for r in recs] == [r.get('id') for r in recs2]
    s = open(sql, encoding='utf-8').read()
    assert 'CREATE TABLE IF NOT EXISTS pl_people' in s and s.count('INSERT INTO pl_faces') == 4
