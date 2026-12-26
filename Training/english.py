# -*- coding: utf-8 -*-
"""Counts what was found in eval/english.txt: `english.py out.json [-v]`. Notes d* are listed with -v, t* and f* are only counted unless --all.
`english.py make <folder> [w]` voices the notes; `english.py out.json --heard transcripts.json --voice clean` says which misses the speech model is to blame for."""
import json, re, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from names import fold, alike

def notes():
    for b in (Path(__file__).parent / 'eval/english.txt').read_text('utf8').split('\n## ')[1:]:
        l = b.strip().split('\n'); n = dict(id=l[0].split()[0], text=l[1], promises=[], tasks=[], names=[], dates=[])
        for x in l[2:]:
            k, v = x.split(':', 1); opt = k.startswith('?'); k = k.lstrip('?')
            if k == 'promise': n['promises'].append(([p.strip() for p in v.split('|')], opt))
            elif k == 'task': n['tasks'].append((v.strip().lower(), opt))
            elif k == 'names': n['names'] = [(p.strip().lstrip('?').split(':')[0], p.strip().split(':', 1)[1].split('/'), p.strip().startswith('?')) for p in v.split(';') if p.strip()]
            elif k == 'dates': n['dates'] = [('date', p.strip().lstrip('?').split('/'), p.strip().startswith('?')) for p in v.split(';') if p.strip()]
        yield n

# One voice a note: American, British, Australian, Irish, Indian, South African.
VOICES = ['Samantha', 'Daniel', 'Karen', 'Moira', 'Rishi', 'Tessa', 'Aman']

def make(out, only='dtfvw'):
    out = Path(out); out.mkdir(parents=True, exist_ok=True); ff = ['ffmpeg', '-y', '-loglevel', 'error']
    def run(*a): subprocess.run([str(x) for x in a], check=True, capture_output=True)
    def one(p):
        n, note = p; i = note['id']; f = out / f'{i}.aiff'; clean = out / f'{i}.clean.wav'
        run('say', '-v', VOICES[n % len(VOICES)], '-r', 185, '-o', f, note['text'])
        run(*ff, '-i', f, '-ar', 16000, '-ac', 1, clean); f.unlink()
        # The same street and bad connection as in speech.py.
        run(*ff, '-i', clean, '-filter_complex', '[0]loudnorm,aresample=16000[v];anoisesrc=color=pink:seed=7:sample_rate=16000:amplitude=0.25[n];[v][n]amix=duration=first:normalize=0', '-ar', 16000, out / f'{i}.street.wav')
        ogg = out / f'{i}.ogg'
        run(*ff, '-i', clean, '-af', 'highpass=300,lowpass=3400,volume=-14dB', '-c:a', 'libopus', '-b:a', '8k', ogg)
        run(*ff, '-i', ogg, '-ar', 16000, out / f'{i}.phone.wav'); ogg.unlink()
    with ThreadPoolExecutor(4) as p: list(p.map(one, [(n, x) for n, x in enumerate(notes()) if x['id'][0] in only]))

# Said and written: Whisper turns the words into figures.
FIGURES = [('twenty eighth', '28th'), ('fifteenth', '15th'), ('thirtieth', '30th'), ('forty dollars', '40'), ('two hundred', '200'), ('anyway', 'any way'), ('anytime', 'any time')]
def figures(s):
    s = s.lower()
    for x, y in FIGURES: s = s.replace(x, y)
    return s

def holds(quote, frag):
    """Heard speech is not spelled as it was written: most words of the fragment are enough."""
    q, f = fold(figures(quote)), fold(figures(frag))
    return sum(w in q for w in f) >= (len(f) if len(f) < 3 else 0.6 * len(f))

HEARD = {}
def why(i, words):
    """"(не расслышано)" when the word never reached the analysis."""
    return ' (не расслышано)' if i in HEARD and not any(all(w in fold(figures(HEARD[i])) for w in fold(figures(x))) for x in words) else ''

def score(rows, part, show, tasks_key):
    c = dict.fromkeys('pw pf ps pd px tw tf tx nw nf nk nx nh dw df dx dh'.split(), 0); bad = []
    for n in notes():
        if n['id'][0] != part: continue
        r = rows.get(n['id'])
        if not r: continue
        miss = []
        got = [p.split('|', 2) for p in r['promises']]; used = set()
        for (who, due, frag), opt in n['promises']:
            k = next((k for k, g in enumerate(got) if k not in used and holds(g[2], frag)), None)
            if not opt: c['pw'] += 1
            if k is None:
                if not opt: miss.append(f'нет обещания: {frag}' + why(n['id'], [frag]))
                continue
            used.add(k)
            if opt: continue
            c['pf'] += 1
            if got[k][0].lower() in who.lower().split('/'): c['ps'] += 1
            else: miss.append(f'стороны: {got[k][0]} вместо {who}')
            if got[k][1] == due: c['pd'] += 1
            else: miss.append(f'срок: {got[k][1]} вместо {due} ({frag})')
        for k, g in enumerate(got):
            if k not in used: c['px'] += 1; miss.append('лишнее обещание: ' + ' | '.join(g))
        got = r[tasks_key]; used = set()
        for frag, opt in n['tasks']:
            k = [k for k, g in enumerate(got) if holds(g, frag)]
            if not opt: c['tw'] += 1; c['tf'] += bool(k)
            if not k and not opt: miss.append('нет задачи: ' + frag + why(n['id'], [frag]))
            used.update(k)
        for k, g in enumerate(got):
            if k not in used: c['tx'] += 1; miss.append('лишняя задача: ' + g)
        for want, items, a in ((n['names'], [x for x in r['names'] if not x.startswith('date:')], 'n'), (n['dates'], [x for x in r['names'] if x.startswith('date:')], 'd')):
            items = [i.split('|')[0].split(':', 1) for i in items]; used = set()
            for kind, names, opt in sorted(want, key=lambda x: x[2]):
                k = next((k for k, i in enumerate(items) if k not in used and any(alike(figures(i[1]), figures(x), kind) for x in names)), None)
                if not opt: c[a + 'w'] += 1
                if k is None:
                    if not opt: miss.append('нет ' + names[0] + why(n['id'], names)); c[a + 'h'] += bool(why(n['id'], names))
                    continue
                used.add(k)
                if opt: continue
                c[a + 'f'] += 1
                if a == 'n':
                    if items[k][0] == kind: c['nk'] += 1
                    else: miss.append(f'{items[k][1]}: {items[k][0]} вместо {kind}')
            for k, i in enumerate(items):
                if k not in used: c[a + 'x'] += 1; miss.append('лишнее ' + ':'.join(i))
        if miss: bad.append(n['id'] + ': ' + '; '.join(miss))
    print(f"{part}: обещания {c['pf']}/{c['pw']}, стороны {c['ps']}, срок {c['pd']}, лишних {c['px']} | {tasks_key} {c['tf']}/{c['tw']}, лишних {c['tx']} | имена {c['nf']}/{c['nw']}, тип {c['nk']}, лишних {c['nx']}, не расслышано {c['nh']} | даты {c['df']}/{c['dw']}, лишних {c['dx']}, не расслышано {c['dh']}")
    if show: print('   ' + '\n   '.join(bad))

if __name__ == '__main__':
    if sys.argv[1] == 'make': make(*sys.argv[2:4]); sys.exit()
    if '--heard' in sys.argv:
        v = sys.argv[sys.argv.index('--voice') + 1]
        HEARD = {k.split('.')[0]: ' '.join(s['text'] for s in t['segments']) for k, t in json.load(open(sys.argv.pop(sys.argv.index('--heard') + 1))).items() if k.endswith('.' + v)}
    for f in [a for a in sys.argv[1:] if a.endswith('.json')]:
        rows = {r['id']: r for g in f.split('+') for r in json.load(open(g))}
        key = 'tasks' if any(r['tasks'] for r in rows.values()) else 'candidates'
        for part in 'dtfvw':
            if any(i[0] == part for i in rows): score(rows, part, '-v' in sys.argv and part == 'd' or '--all' in sys.argv, key)
