# -*- coding: utf-8 -*-
"""Counts what the language model found in eval/entities.txt: `names.py out.json [-v]`, shards joined with "+", `--fresh` for eval/entities_fresh.txt."""
import json, re, sys
from pathlib import Path

def fold(s): return re.findall(r'[^\W_]+', s.lower().replace('ё', 'е'))
DATEWORDS = {'в', 'во', 'на', 'к', 'до', 'за', 'с'}
def near(a, b):
    n = next((i for i, (x, y) in enumerate(zip(a, b)) if x != y), min(len(a), len(b)))
    return a == b or n >= 3 and n >= max(len(a), len(b)) - 3 or min(len(a), len(b)) == 3 and n >= 2
def alike(a, b, kind):
    x, y = ([w for w in fold(s) if not (kind == 'date' and w in DATEWORDS)] or fold(s) for s in (a, b))
    if len(x) > len(y): x, y = y, x
    return bool(x) and all(any(near(p, q) for q in y) for p in x)

def notes(name='entities.txt'):
    lines = [l for l in (Path(__file__).parent / 'eval' / name).read_text('utf8').splitlines() if l and not l.startswith('#')]
    for i in range(0, len(lines), 2):
        want = []
        for p in lines[i + 1].lstrip('= ').split(';'):
            p = p.strip()
            if not p: continue
            opt = p.startswith('?'); kind, names = p.lstrip('?').split(':', 1)
            want.append((kind, names.split('/'), opt))
        yield lines[i], want

def score(rows, part=None, verbose=False, dates=False, name='entities.txt'):
    n = dict(want=0, found=0, kind=0, form=0, got=0, extra=0); bad = []
    known = list(notes(name))
    for r in rows:
        text, want = known[r['n'] - 1]
        if part and (r['n'] % 2 == 1) != (part == 'dev'): continue
        want = [w for w in want if (w[0] == 'date') == dates]
        items = [i for i in r['items'] if (i['kind'] == 'date') == dates]; used = set(); miss = []
        for kind, names, opt in want:
            k = next((k for k, i in enumerate(items) if k not in used and any(alike(i['name'], x, kind) for x in names)), None)
            if not opt: n['want'] += 1
            if k is None:
                if not opt: miss.append('нет ' + names[0])
                continue
            used.add(k); i = items[k]
            if opt: continue
            n['found'] += 1; n['got'] += 1
            if i['kind'] == kind: n['kind'] += 1
            else: miss.append(f"{i['name']}: {i['kind']} вместо {kind}")
            if any(fold(i['name']) == fold(x) for x in names): n['form'] += 1
            else: miss.append(f"форма: {i['name']} вместо {names[0]}")
        ex = [f"лишнее {i['name']}|{i['kind']}" for k, i in enumerate(items) if k not in used]
        n['got'] += len(ex); n['extra'] += len(ex)
        if miss or ex: bad.append(f"{r['n']}: " + '; '.join(miss + ex))
    t = 'даты ' if dates else 'имена'
    print(f"{part or 'все':4} {t}: найдено {n['found']}/{n['want']}, верный тип {n['kind']}, верная форма {n['form']}, лишних {n['extra']}")
    if verbose: print('   ' + '\n   '.join(bad))

if __name__ == '__main__':
    for f in [a for a in sys.argv[1:] if a.endswith('.json')]:
        rows = sorted((r for g in f.split('+') for r in json.load(open(g))), key=lambda r: r['n']); print(Path(f.split('+')[0]).stem, f"{len(rows)} заметок, {sum(r['seconds'] for r in rows) / len(rows):.1f} с на заметку, сбоев {sum(r['raw'] == 'FAILED' for r in rows)}")
        fresh = '--fresh' in sys.argv
        for part in (None,) if fresh else ('dev', 'test'):
            for dates in (False, True): score(rows, part, '-v' in sys.argv and part != 'test', dates, 'entities_fresh.txt' if fresh else 'entities.txt')
