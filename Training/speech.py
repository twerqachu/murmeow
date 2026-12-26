# -*- coding: utf-8 -*-
"""Spoken test notes: `speech.py make` voices eval/speech/notes.txt, `speech.py score results.json` counts the mistakes.
The voice is synthetic (macOS `say`), so real speech will be recognised worse than this."""
import json, re, subprocess, sys
from collections import defaultdict
from pathlib import Path

HERE = Path(__file__).parent / 'eval/speech'
RATE = {'clean': 175, 'fast': 260}
# What ffmpeg does to the clean voice. Noise is made here with a fixed seed: the files come out the same every time.
NOISE = 'anoisesrc=color=pink:seed=7:sample_rate=16000:amplitude={a}'


def notes():
    for line in (HERE / 'notes.txt').read_text('utf8').splitlines():
        if line.startswith('#') or not line.strip(): continue
        i, group, text = [x.strip() for x in line.split('|', 2)]
        names = [(m[1], m[2]) for m in re.finditer(r'\[([^\]|]+)\|(\w+)\]', text)]
        yield i, group, re.sub(r'\[([^\]|]+)\|\w+\]', r'\1', text), names


def run(*a): subprocess.run([str(x) for x in a], check=True, capture_output=True)


def make():
    out = HERE / 'audio'; out.mkdir(exist_ok=True)
    ff = ['ffmpeg', '-y', '-loglevel', 'error']
    for i, _, text, _ in notes():
        for name, rate in RATE.items():
            aiff = out / 'x.aiff'
            run('say', '-v', 'Milena', '-r', rate, '-o', aiff, text)
            run(*ff, '-i', aiff, '-ar', 16000, '-ac', 1, out / f'{i}.{name}.wav'); aiff.unlink()
        clean = out / f'{i}.clean.wav'
        # A street, other people talking (the same voice, two other notes at once), a voice message with a bad connection.
        run(*ff, '-i', clean, '-filter_complex', f'[0]loudnorm,aresample=16000[v];{NOISE.format(a=0.25)}[n];[v][n]amix=duration=first:normalize=0', '-ar', 16000, out / f'{i}.street.wav')
        run(*ff, '-i', clean, '-af', 'highpass=300,lowpass=3400,volume=-14dB', '-c:a', 'libopus', '-b:a', '8k', out / 'x.ogg')
        run(*ff, '-i', out / 'x.ogg', '-ar', 16000, out / f'{i}.phone.wav'); (out / 'x.ogg').unlink()
    texts = {i: t for i, _, t, _ in notes()}
    ids = list(texts)
    for n, i in enumerate(ids):
        a, b = (out / f'{ids[(n + k) % len(ids)]}.fast.wav' for k in (3, 7))
        run(*ff, '-i', out / f'{i}.clean.wav', '-stream_loop', -1, '-i', a, '-stream_loop', -1, '-i', b,
            '-filter_complex', '[1]volume=-13dB[a];[2]volume=-13dB[b];[0][a][b]amix=inputs=3:duration=first:normalize=0', '-ar', 16000, out / f'{i}.crowd.wav')
    # Nobody speaks: every word here is made up by the model.
    run(*ff, '-f', 'lavfi', '-i', 'anullsrc=r=16000:cl=mono', '-t', 20, out / 'z0.silence.wav')
    run(*ff, '-f', 'lavfi', '-i', NOISE.format(a=0.1), '-t', 20, out / 'z1.silence.wav')


# The same thing written another way is not a mistake.
def same():
    f = HERE / 'same.txt'
    rows = [l.split('=') for l in f.read_text('utf8').splitlines() if '=' in l and not l.startswith('#')] if f.exists() else []
    return sorted(((norm(a), norm(b)) for a, b in rows), key=lambda r: -len(r[0]))


def norm(s): return re.findall(r'[^\W_]+', s.lower().replace('ё', 'е'))


def settle(ws, table):
    out, i = [], 0
    while i < len(ws):
        for a, b in table:
            if ws[i:i + len(a)] == a: out += b; i += len(a); break
        else: out.append(ws[i]); i += 1
    return out


def align(r, h):
    d = [[0] * (len(h) + 1) for _ in range(len(r) + 1)]
    for i in range(len(r) + 1): d[i][0] = i
    for j in range(len(h) + 1): d[0][j] = j
    for i in range(1, len(r) + 1):
        for j in range(1, len(h) + 1): d[i][j] = min(d[i - 1][j - 1] + (r[i - 1] != h[j - 1]), d[i - 1][j] + 1, d[i][j - 1] + 1)
    i, j, ops = len(r), len(h), []
    while i or j:
        if i and j and d[i][j] == d[i - 1][j - 1] + (r[i - 1] != h[j - 1]):
            if r[i - 1] != h[j - 1]: ops.append((r[i - 1], h[j - 1]))
            i, j = i - 1, j - 1
        elif i and d[i][j] == d[i - 1][j] + 1: ops.append((r[i - 1], '')); i -= 1
        else: ops.append(('', h[j - 1])); j -= 1
    return d[-1][-1], ops[::-1]


def holds(ws, part): return any(ws[i:i + len(part)] == part for i in range(len(ws) - len(part) + 1))


def score(path):
    table, refs = same(), {i: (g, t, n) for i, g, t, n in notes()}
    res = json.load(open(path, encoding='utf8'))
    by = defaultdict(lambda: [0, 0, 0, 0]); speed = defaultdict(lambda: [0, 0]); wrong = defaultdict(lambda: defaultdict(int))
    kinds = defaultdict(lambda: [0, 0]); links = defaultdict(lambda: [0, 0, 0, 0]); extra = defaultdict(list); missed = defaultdict(list)
    for r in res:
        i, cond = r['file'].split('.')[:2]; m = r['model']
        speed[m][0] += r['seconds']; speed[m][1] += r['duration']
        if i not in refs: print(m, r['file'], 'придумано:', repr(r['text'])); continue
        group, text, names = refs[i]
        a, b = settle(norm(text), table), settle(norm(r['text']), table)
        e, ops = align(a, b)
        for key in [(m, 'условие', cond), (m, 'всего', '')] + ([(m, 'тема', group)] if cond == 'clean' else []): by[key][0] += e; by[key][1] += len(a)
        for o in ops: wrong[m, cond][o] += 1
        if cond in ('clean',):
            print(m, i, f'{e}/{len(a)}', ', '.join(f'{x or "∅"}→{y or "∅"}' for x, y in ops))
        heard = [settle(norm(n), table) for n, _ in names]
        got = [(settle(norm(l['heard']), table), l['kind'], l) for l in r['links']]
        used = set()
        for (n, kind), h in zip(names, heard):
            ok = holds(b, h); kinds[m, cond, kind][0] += ok; kinds[m, cond, kind][1] += 1
            hit = next((k for k, (w, kd, _) in enumerate(got) if k not in used and (set(w) & {x for x in h if len(x) > 2})), None)
            if hit is not None: used.add(hit)
            elif ok: missed[m, cond].append(f'{i}:{n}|{kind}')
            s = links[m, cond]; s[0] += ok; s[1] += 1; s[2] += ok and hit is not None; s[3] += ok and hit is not None and got[hit][1] == kind
        for k, (w, kd, l) in enumerate(got):
            if k not in used: extra[m, cond].append(f"{i}:{l['heard']}|{kd}")
    print()
    for k, v in sorted(by.items()): print(*k, f'{100 * v[0] / v[1]:.1f}% слов с ошибкой ({v[0]}/{v[1]})')
    print()
    for k, v in sorted(kinds.items()): print(*k, f'расслышано {v[0]}/{v[1]}')
    print()
    for k, v in sorted(links.items()): print(*k, f'имён {v[1]}, расслышано {v[0]}, из них подсвечено {v[2]}, верного типа {v[3]}, лишних {len(extra[k])}:', '; '.join(extra[k][:12]), '| пропущены:', '; '.join(missed[k][:15]))
    print()
    for m, (s, d) in speed.items(): print(m, f'{d / s:.1f}× быстрее речи, {d / 60:.1f} мин звука')


if __name__ == '__main__': make() if sys.argv[1] == 'make' else score(sys.argv[2])
