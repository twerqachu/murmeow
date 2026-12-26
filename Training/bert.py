# -*- coding: utf-8 -*-
"""rubert-tiny2 (MIT, cointegrated) in plain PyTorch, with one label per word on top."""
import json, struct
import numpy as np, torch
from torch import nn

VOCAB = {t: i for i, t in enumerate(open('model/vocab.txt', encoding='utf8').read().split('\n')) if t}
CLS, SEP, UNK, MASK = 2, 3, 1, 4


def pieces(word):
    """Greedy longest-match WordPiece."""
    out, at = [], 0
    while at < len(word):
        for end in range(len(word), at, -1):
            i = VOCAB.get(('##' if at else '') + word[at:end])
            if i is not None: break
        else: return [UNK]
        out.append(i); at = end
    return out[:12]


def encode(words):
    ids, first = [CLS], []
    for w in words:
        first.append(len(ids)); ids += pieces(w)
    return ids + [SEP], first


class Layer(nn.Module):
    def __init__(s, d=312, f=600, h=12):
        super().__init__()
        s.h, s.q, s.k, s.v, s.o = h, nn.Linear(d, d), nn.Linear(d, d), nn.Linear(d, d), nn.Linear(d, d)
        s.n1, s.up, s.down, s.n2 = nn.LayerNorm(d, eps=1e-12), nn.Linear(d, f), nn.Linear(f, d), nn.LayerNorm(d, eps=1e-12)
        s.drop = nn.Dropout(.1)

    def forward(s, x, mask):
        b, n, d = x.shape
        q, k, v = (l(x).view(b, n, s.h, d // s.h).transpose(1, 2) for l in (s.q, s.k, s.v))
        a = (q @ k.transpose(-1, -2)) / (d // s.h) ** .5 + mask
        y = (s.drop(a.softmax(-1)) @ v).transpose(1, 2).reshape(b, n, d)
        x = s.n1(x + s.drop(s.o(y)))
        return s.n2(x + s.drop(s.down(nn.functional.gelu(s.up(x)))))


class Tagger(nn.Module):
    def __init__(s, labels=13, d=312, vocab=83828):
        super().__init__()
        s.emb, s.pos, s.kind, s.norm = nn.Embedding(vocab, d), nn.Embedding(512, d), nn.Embedding(2, d), nn.LayerNorm(d, eps=1e-12)
        s.layers = nn.ModuleList(Layer() for _ in range(3))
        s.head, s.drop = nn.Linear(d, labels), nn.Dropout(.1)

    def features(s, ids, mask, first):
        x = s.emb(ids) + s.pos.weight[:ids.shape[1]] + s.kind.weight[0]
        x = s.drop(s.norm(x))
        m = (1 - mask[:, None, None, :].float()) * -1e4
        for l in s.layers: x = l(x, m)
        return x.gather(1, first[..., None].expand(-1, -1, x.shape[-1]))

    def forward(s, ids, mask, first): return s.head(s.drop(s.features(ids, mask, first)))


def pretrained():
    raw = open('model/model.safetensors', 'rb').read()
    n = struct.unpack('<Q', raw[:8])[0]
    head = json.loads(raw[8:8 + n])
    def t(k):
        a, b = head['bert.' + k]['data_offsets']
        return torch.from_numpy(np.frombuffer(raw[8 + n + a:8 + n + b], '<f4').reshape(head['bert.' + k]['shape']).copy())
    m = Tagger(); sd = m.state_dict()
    e = 'embeddings.'
    sd['emb.weight'], sd['pos.weight'], sd['kind.weight'] = t(e + 'word_embeddings.weight'), t(e + 'position_embeddings.weight')[:512], t(e + 'token_type_embeddings.weight')
    names = {'q': 'attention.self.query', 'k': 'attention.self.key', 'v': 'attention.self.value', 'o': 'attention.output.dense', 'n1': 'attention.output.LayerNorm',
             'up': 'intermediate.dense', 'down': 'output.dense', 'n2': 'output.LayerNorm'}
    for p in ('weight', 'bias'):
        sd['norm.' + p] = t(e + 'LayerNorm.' + p)
        for i in range(3):
            for a, b in names.items(): sd[f'layers.{i}.{a}.{p}'] = t(f'encoder.layer.{i}.{b}.{p}')
    m.load_state_dict(sd)
    return m


def batch(examples, dev, mask_names=0., rng=None):
    enc = [encode(w[:120]) for w, _ in examples]
    n, k = min(256, max(len(i) for i, _ in enc)), max(len(f) for _, f in enc)
    ids, mask = np.zeros((len(enc), n), 'int64'), np.zeros((len(enc), n), 'int64')
    first, lab = np.zeros((len(enc), k), 'int64'), np.full((len(enc), k), -100, 'int64')
    for r, ((i, f), (_, l)) in enumerate(zip(enc, examples)):
        if rng and mask_names:
            # Hide a name now and then: the words around it must be enough.
            for j, y in enumerate(l[:len(f)]):
                if rng.random() < (mask_names if y else .02):
                    for q in range(f[j], f[j + 1] if j + 1 < len(f) else len(i) - 1): i[q] = MASK
        i = i[:n]; ids[r, :len(i)] = i; mask[r, :len(i)] = 1
        for j, p in enumerate(f):
            if p < n: first[r, j] = p; lab[r, j] = l[j]
    return [torch.from_numpy(x).to(dev) for x in (ids, mask, first, lab)]


def spans(labels):
    out, cur = [], None
    for i, l in enumerate(list(labels) + [0]):
        k = (l - 1) // 2 if l else None
        if cur and (k != cur[2] or l % 2 == 1): out.append((cur[0], i, cur[2])); cur = None
        if l and not cur: cur = (i, i, k)
    return set(out)


def score(gold, pred):
    """Exact spans: hits, found, there."""
    h = f = t = 0; by = {}
    for g, p in zip(gold, pred):
        g, p = spans(g), spans(p)
        h += len(g & p); f += len(p); t += len(g)
        for k in range(6):
            a = by.setdefault(k, [0, 0, 0]); a[0] += sum(x[2] == k for x in g & p); a[1] += sum(x[2] == k for x in p); a[2] += sum(x[2] == k for x in g)
    fn = lambda h, f, t: 2 * h / max(1, f + t)
    return dict(p=h / max(1, f), r=h / max(1, t), f1=fn(h, f, t), by={k: round(fn(*v), 3) for k, v in by.items()})


def predict(m, examples, dev, size=64):
    m.eval(); out = []
    with torch.no_grad():
        for i in range(0, len(examples), size):
            b = examples[i:i + size]
            y = m(*batch(b, dev)[:3]).argmax(-1).cpu().tolist()
            out += [r[:len(l)] + [0] * (len(l) - len(r)) for r, (_, l) in zip(y, b)]
    return out
