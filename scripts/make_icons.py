#!/usr/bin/env python3
"""Makes the other versions of Shir's app icon from the original one (run from the repo root; needs Pillow + numpy)."""
import json, os
import numpy as np
from PIL import Image, ImageFilter
A = 'iosApp/Assets.xcassets/'
OUT = 'swift/ShirLab/Sources/ShirLab/Resources/icons/'
original = Image.open(A + 'AppIcon.appiconset/AppIcon.png').convert('RGB')
src = np.asarray(original).astype(np.float32)
m = np.clip((src[..., 1] - 165) / 80, 0, 1)   # the white mark
M = m[..., None]
N = 1024; y, x = np.mgrid[0:N, 0:N].astype(np.float32) / (N - 1)
h = lambda s: np.array([int(s[i:i + 2], 16) for i in (1, 3, 5)], np.float32)
def lin(stops, ang=(1, 1)):
    t = x * ang[0] + y * ang[1]; t = (t - t.min()) / (t.max() - t.min())
    ps = [p for p, _ in stops]; cs = np.array([h(c) for _, c in stops])
    return np.stack([np.interp(t, ps, cs[:, i]) for i in range(3)], -1).astype(np.float32)
glow = lambda cx, cy, r: np.exp(-(((x - cx) ** 2 + (y - cy) ** 2) / (r * r)))[..., None]
blur = lambda a, r: np.asarray(Image.fromarray((a * 255).astype(np.uint8)).filter(ImageFilter.GaussianBlur(r))).astype(np.float32) / 255
shadow = np.roll(blur(m, 26), 14, 0)[..., None]; halo = blur(m, 60)[..., None]
def comp(bg, fg, sh=.45, hal=None):
    b = bg * (1 - sh * shadow)
    if hal is not None: b = b + (hal - b) * halo * .30
    return Image.fromarray(np.clip(b * (1 - M) + fg * M, 0, 255).astype(np.uint8))
brand = lin([(0, '#ff698c'), (.45, '#b45be0'), (1, '#6d3bea')], (-1, 1))
W = np.full((N, N, 3), 255, np.float32)
icons = {
    'Dark': comp(lin([(0, '#1d1830'), (1, '#09080f')], (.3, 1)), brand, .5, h('#7b46e8')),
    'Midnight': comp(lin([(0, '#54264f'), (.4, '#2f1a72'), (1, '#070616')], (-1, 1)) + glow(.5, .48, .33) * h('#2c1a52'), W, .55),
    'Black': comp(np.zeros((N, N, 3), np.float32), W, 0),
    'Light': comp(lin([(0, '#ffffff'), (1, '#ece8f8')], (0, 1)), brand, .10),
    'Gold': comp(lin([(0, '#1f1a12'), (1, '#080705')], (.3, 1)), lin([(0, '#fff0c2'), (.45, '#e3b758'), (1, '#a8742a')], (.35, 1)), .5, h('#8a6528')),
    'Emerald': comp(lin([(0, '#37d68a'), (.45, '#12805a'), (1, '#04251f')], (-1, 1)) + glow(.5, .48, .3) * h('#123a2c'), W, .4),
    'Ocean': comp(lin([(0, '#4fd6e8'), (.42, '#2672dd'), (1, '#0a1440')], (-1, 1)) + glow(.5, .48, .3) * h('#16305c'), W, .4),
}
os.makedirs(OUT, exist_ok=True)
original.resize((186, 186), Image.LANCZOS).save(OUT + 'Original.png')
for n, im in icons.items():
    d = A + f'Icon-{n}.appiconset/'; os.makedirs(d, exist_ok=True)
    im.save(d + 'AppIcon.png')
    json.dump({'images': [{'filename': 'AppIcon.png', 'idiom': 'universal', 'platform': 'ios', 'size': '1024x1024'}], 'info': {'author': 'xcode', 'version': 1}}, open(d + 'Contents.json', 'w'), indent=2)
    im.resize((186, 186), Image.LANCZOS).save(OUT + n + '.png')
print('made', ', '.join(icons))
