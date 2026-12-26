# -*- coding: utf-8 -*-
from bert import *; from data import *
m = Tagger(); m.load_state_dict(torch.load('tagger.pt', map_location='cpu')); dev, _ = voice_eval()
p = predict(m, dev, 'cpu'); print(score([l for _, l in dev], p))
for (w, l), q in zip(dev, p):
    if spans(l) != spans(q): print(' '.join(w), '| want', [(' '.join(w[a:b]), KINDS[k]) for a, b, k in sorted(spans(l) - spans(q))], '| got', [(' '.join(w[a:b]), KINDS[k]) for a, b, k in sorted(spans(q) - spans(l))])
