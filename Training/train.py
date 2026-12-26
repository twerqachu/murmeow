# -*- coding: utf-8 -*-
"""python3 train.py: fine-tunes the open model on NEREL and made-up voice notes, writes tagger.pt."""
import random, sys, time, torch
from bert import *; from data import *
EPOCHS, SPOKEN, BS = int(sys.argv[1]) if len(sys.argv) > 1 else 6, 18000, 32
dev = 'mps' if torch.backends.mps.is_available() else 'cpu'
torch.manual_seed(1); rng = random.Random(1)
news, ndev = nerel('train'), nerel('dev'); vdev, _ = voice_eval()
m = pretrained().to(dev)
body = [p for n, p in m.named_parameters() if not n.startswith('head')]
opt = torch.optim.AdamW([{'params': body, 'lr': 2e-4}, {'params': m.head.parameters(), 'lr': 2e-3}], weight_decay=.01)
base = [g['lr'] for g in opt.param_groups]; per = (len(news) + SPOKEN) // BS; total = per * EPOCHS; step = 0; t0 = time.time(); mean, seen = None, 0
for ep in range(EPOCHS):
    ex = news + [spoken() for _ in range(SPOKEN)]; rng.shuffle(ex)
    m.train(); run = 0.
    # Similar lengths together, batches in random order.
    chunks = [sorted(ex[i:i + BS * 40], key=lambda x: len(x[0])) for i in range(0, len(ex), BS * 40)]
    bs = [c[i:i + BS] for c in chunks for i in range(0, len(c), BS)]; rng.shuffle(bs)
    for b in bs:
        k = min(1, step / 300) * max(.03, 1 - step / total); step += 1
        for g, l in zip(opt.param_groups, base): g['lr'] = l * k
        ids, mask, first, lab = batch(b, dev, .12, rng)
        loss = torch.nn.functional.cross_entropy(m(ids, mask, first).flatten(0, 1), lab.flatten(), ignore_index=-100)
        opt.zero_grad(); loss.backward(); torch.nn.utils.clip_grad_norm_(m.parameters(), 1.); opt.step()
        if step % 100 == 0: print(f'step {step}/{total} loss {loss.item():.3f} {time.time() - t0:.0f}s', flush=True)
    a, v = (score([l for _, l in e], predict(m, e, dev)) for e in (ndev, vdev))
    print(f"EPOCH {ep + 1} news F1 {a['f1']:.3f} | voice dev P {v['p']:.3f} R {v['r']:.3f} F1 {v['f1']:.3f} {v['by']} | {time.time() - t0:.0f}s", flush=True)
    # The average of the second half is steadier than any single epoch.
    if ep >= EPOCHS // 2:
        now = {k: v.detach().cpu().double() for k, v in m.state_dict().items()}; seen += 1
        mean = now if mean is None else {k: mean[k] + (now[k] - mean[k]) / seen for k in now}
a = Tagger(); a.load_state_dict({k: v.float() for k, v in mean.items()}); torch.save(a.state_dict(), 'tagger.pt'); a.to(dev)
x, v = (score([l for _, l in e], predict(a, e, dev)) for e in (ndev, vdev)); print('AVERAGE news F1 %.3f | voice dev P %.3f R %.3f F1 %.3f' % (x['f1'], v['p'], v['r'], v['f1']), v['by'], flush=True)
