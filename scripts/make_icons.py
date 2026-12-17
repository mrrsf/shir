#!/usr/bin/env python3
"""Makes the other versions of Shir's app icon from the original one (run from the repo root; needs Pillow, numpy and pycairo)."""
import json, math, os
import numpy as np
try: import cairo as C
except ImportError: import cairocffi as C
from PIL import Image, ImageFilter
A = 'iosApp/Assets.xcassets/'
OUT = 'swift/ShirLab/Sources/ShirLab/Resources/icons/'
original = Image.open(A + 'Icon-Original.appiconset/AppIcon.png').convert('RGB')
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

# --- The marks that blend the shin with an S -----------------------------------------------------------------------
def _ctx():
    s = C.ImageSurface(C.FORMAT_A8, N, N); c = C.Context(s); c.set_source_rgba(1, 1, 1, 1)
    c.set_line_cap(C.LINE_CAP_ROUND); c.set_line_join(C.LINE_JOIN_ROUND); return s, c
def _mask(s):
    s.flush(); return np.frombuffer(bytes(s.get_data()), np.uint8).reshape(N, s.get_stride())[:, :N].astype(np.float32) / 255
def _head(c, hx, hy, rx=80, ry=54):
    c.save(); c.translate(hx, hy); c.rotate(math.radians(-25)); c.scale(rx, ry); c.arc(0, 0, 1, 0, 2 * math.pi); c.restore(); c.fill()
def blend():
    """A shin whose middle arm is an S growing out of the bowl."""
    s, c = _ctx(); l, r, by = 246, 786, 540; c.set_line_width(74)
    c.move_to(l, 372); c.line_to(l, by); c.arc_negative((l + r) / 2, by, (r - l) / 2, math.pi, 0); c.line_to(r, 372); c.stroke()
    _head(c, l - 30, 358); _head(c, r - 30, 358)
    c.move_to(622, 356); c.curve_to(612, 292, 566, 262, 516, 262); c.curve_to(450, 262, 406, 304, 406, 362)
    c.curve_to(406, 436, 468, 462, 520, 486); c.curve_to(578, 512, 632, 546, 632, 620); c.curve_to(632, 700, 586, 768, 520, 810); c.stroke()
    return [(_mask(s), 'all')]
def ribbon():
    """One S ribbon whose lower curve is the bowl of the shin; the right arm stands on it."""
    R, L, bot = 776, 254, 820
    a, c = _ctx(); c.set_line_width(74); c.set_line_cap(C.LINE_CAP_BUTT); c.move_to(R, 420); c.line_to(R, 630); c.stroke(); _head(c, R - 30, 408)
    s, c = _ctx(); c.set_line_width(74); c.move_to(L, 440); c.line_to(L, 600); c.curve_to(L, 750, 376, bot, 514, bot); c.curve_to(654, bot, R, 750, R, 618)
    c.curve_to(R, 516, 640, 482, 530, 450); c.curve_to(432, 422, 380, 388, 380, 318); c.curve_to(380, 238, 434, 194, 506, 194); c.curve_to(576, 194, 612, 230, 618, 288)
    c.stroke(); _head(c, L - 30, 428)
    return [(_mask(a), 'arm'), (_mask(s), 'all')]
def layer(bg, parts, fg, arm, sh=.45, hal=None):
    mm = np.maximum.reduce([p[0] for p in parts])
    b = bg * (1 - sh * np.roll(blur(mm, 26), 14, 0)[..., None])
    if hal is not None: b = b + (hal - b) * blur(mm, 60)[..., None] * .30
    for k, kind in parts: b = b * (1 - k[..., None]) + (arm if kind == 'arm' else fg) * k[..., None]
    return Image.fromarray(np.clip(b, 0, 255).astype(np.uint8))
colour = lin([(0, '#ff698c'), (.5, '#6d3bea'), (1, '#141047')], (-1, 1)) + glow(.5, .5, .30) * np.array([62, 48, 0], np.float32)
night = lin([(0, '#1d1830'), (1, '#09080f')], (.3, 1))
icons['Blend'] = layer(colour, blend(), W, W)
icons['BlendDark'] = layer(night, blend(), brand, brand, .5, h('#7b46e8'))
icons['Ribbon'] = layer(colour, ribbon(), W, lin([(0, '#ffd0da'), (1, '#ff8fa8')], (0, 1)))
icons['RibbonDark'] = layer(night, ribbon(), brand, lin([(0, '#ff8a9f'), (1, '#ff6a86')], (0, 1)), .5, h('#7b46e8'))

os.makedirs(OUT, exist_ok=True)
original.resize((186, 186), Image.LANCZOS).save(OUT + 'Original.png')
for n, im in icons.items():
    d = A + f'Icon-{n}.appiconset/'; os.makedirs(d, exist_ok=True)
    im.save(d + 'AppIcon.png')
    json.dump({'images': [{'filename': 'AppIcon.png', 'idiom': 'universal', 'platform': 'ios', 'size': '1024x1024'}], 'info': {'author': 'xcode', 'version': 1}}, open(d + 'Contents.json', 'w'), indent=2)
    im.resize((186, 186), Image.LANCZOS).save(OUT + n + '.png')

# The app's own icon: Blend, its dark version when the Home Screen is in dark mode, and a grey one iOS tints.
grey = lin([(0, '#ffffff'), (1, '#b4b4b4')], (0, 1))
d = A + 'AppIcon.appiconset/'
icons['Blend'].save(d + 'AppIcon.png'); icons['BlendDark'].save(d + 'AppIcon-dark.png')
layer(np.zeros((N, N, 3), np.float32), blend(), grey, grey, 0).convert('L').save(d + 'AppIcon-tinted.png')
def entry(f, look=None):
    e = {'filename': f, 'idiom': 'universal', 'platform': 'ios', 'size': '1024x1024'}
    if look: e['appearances'] = [{'appearance': 'luminosity', 'value': look}]
    return e
json.dump({'images': [entry('AppIcon.png'), entry('AppIcon-dark.png', 'dark'), entry('AppIcon-tinted.png', 'tinted')], 'info': {'author': 'xcode', 'version': 1}}, open(d + 'Contents.json', 'w'), indent=2)
icons['Blend'].resize((384, 384), Image.LANCZOS).save('swift/ShirLab/Sources/ShirLab/Resources/logo.png', optimize=True)
half = icons['BlendDark'].copy(); half.paste(icons['Blend'].crop((0, 0, N // 2, N)), (0, 0)); half.resize((186, 186), Image.LANCZOS).save(OUT + 'Automatic.png')
print('made', ', '.join(icons))
