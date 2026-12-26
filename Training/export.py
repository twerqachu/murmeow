# -*- coding: utf-8 -*-
"""python3 export.py: tagger.pt -> Murmur/Resources/entities.bin (weights, vocabulary and the examples the phone rehearses on)."""
import json, random, struct, sys
from bert import *; from data import *
m = Tagger(); m.load_state_dict(torch.load('tagger.pt', map_location='cpu')); m.eval()
blob, head = bytearray(), {}


def put(name, a, kind):
    a = a.detach().numpy() if torch.is_tensor(a) else np.asarray(a)
    while len(blob) % 16: blob.append(0)
    at, shape = len(blob), list(a.shape)
    if kind == 'i8':
        # One scale per row.
        s = np.maximum(np.abs(a).max(1), 1e-9).astype('<f4') / 127
        blob.extend(s.tobytes()); blob.extend(np.clip(np.round(a / s[:, None]), -127, 127).astype('i1').tobytes())
    else: blob.extend(a.astype({'f16': '<f2', 'f32': '<f4', 'u8': 'u1'}[kind]).tobytes())
    head[name] = dict(at=at, shape=shape, kind=kind)


sd = m.state_dict()
put('emb', sd['emb.weight'], 'i8'); put('pos', sd['pos.weight'] + sd['kind.weight'][0], 'f16')
for p in ('weight', 'bias'):
    put('norm.' + p, sd['norm.' + p], 'f32'); put('head.' + p, sd['head.' + p], 'f32')
    for i in range(3):
        for k in 'q k v o n1 up down n2'.split(): put(f'{i}.{k}.{p}', sd[f'layers.{i}.{k}.{p}'], 'f32' if k[0] == 'n' else 'f16')
R.seed(99); rng = random.Random(3)


def alone(ex, width):
    """The word by itself, as EntityModel.alone makes it: its first pieces weigh most."""
    out = torch.zeros(len(ex), width, 312)
    for r, (w, _) in enumerate(ex):
        for j, x in enumerate(w[:width]):
            p = pieces(x); e = (m.emb.weight[p] / torch.arange(1, len(p) + 1)[:, None]).sum(0); out[r, j] = 10 * e / e.norm()
    return out


def sample(ex, n):
    """Word features: half names of every kind, half ordinary words."""
    f, l = [], []
    with torch.no_grad():
        for i in range(0, len(ex), 64):
            ids, mask, first, lab = batch(ex[i:i + 64], 'cpu'); h = torch.cat([m.features(ids, mask, first), alone(ex[i:i + 64], lab.shape[1])], -1); ok = lab >= 0
            f.append(h[ok]); l.append(lab[ok])
    f, l = torch.cat(f).numpy(), torch.cat(l).numpy(); take = []
    for c in range(13):
        i = np.flatnonzero(l == c); np.random.RandomState(c).shuffle(i); take += list(i[:n // 2 if c == 0 else n // 24])
    return f[take], l[take]


tr = sample([spoken() for _ in range(1800)] + rng.sample(nerel('train'), 700), 3600)
va = sample([spoken() for _ in range(900)] + rng.sample(nerel('dev'), 500), 2400)
for n, (f, l) in (('train', tr), ('check', va)): put(n + '.x', f, 'i8'); put(n + '.y', l, 'u8')
voc = open('model/vocab.txt', encoding='utf8').read().rstrip('\n').encode(); head['vocab'] = dict(at=len(blob), shape=[len(voc)], kind='text'); blob.extend(voc)
j = json.dumps(dict(labels=LABELS, tensors=head)).encode(); j += b' ' * (-(len(j) + 4) % 16)
open('../Murmur/Resources/entities.bin', 'wb').write(struct.pack('<I', len(j)) + j + blob)
print('MB', (len(blob) + len(j)) / 1e6, 'rehearse', len(tr[1]), 'check', len(va[1]))
# What the app must reproduce.
out = []
with torch.no_grad():
    for w, l in voice_eval()[0][:12]:
        b = batch([(w, l)], 'cpu'); out.append(dict(words=w, ids=b[0][0].tolist(), pred=m(*b[:3])[0].argmax(-1).tolist(), logits=[round(x, 3) for x in m(*b[:3])[0, 0].tolist()]))
json.dump(out, open('eval/parity.json', 'w'), ensure_ascii=False)
dev, test = voice_eval()
json.dump([dict(words=w, labels=l) for w, l in dev + test], open('eval/voice.json', 'w'), ensure_ascii=False)
