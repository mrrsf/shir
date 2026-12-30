"""Opens and closes the big player in every way a finger can, on several screen sizes."""
import re, subprocess, sys, time, xml.etree.ElementTree as ET
P = 'com.shirmusic.app.debug'; n = 0; bad = []
SCREEN = [1080, 2400]
def adb(*a, t=60): return subprocess.run(['adb', *a], capture_output=True, timeout=t).stdout
def sh(c, t=60): return adb('shell', c, t=t).decode(errors='replace')
def shot(name):
    global n; n += 1; open(f'out/{n:02d}-{name}.png', 'wb').write(adb('exec-out', 'screencap', '-p')); print('picture', name, flush=True)
def nodes():
    for _ in range(4):
        sh('uiautomator dump /sdcard/u.xml'); x = sh('cat /sdcard/u.xml')
        try: return list(ET.fromstring(x[x.index('<'):]).iter('node'))
        except Exception: time.sleep(1)
    return []
def box(e): return list(map(int, re.findall(r'\d+', e.get('bounds'))))
def find(s, whole=True): 
    for e in nodes():
        q = box(e)
        if q[3] - q[1] < 8 or q[1] >= SCREEN[1]: continue        # waiting below the screen
        for v in (e.get('text'), e.get('content-desc')):
            if v and (v == s if whole else s in v): return e
def wait(s, sec=40, whole=True):
    end = time.time() + sec
    while time.time() < end:
        e = find(s, whole)
        if e is not None: return e
        time.sleep(1)
    print('NOT FOUND', s, flush=True); bad.append(s)
def tap(s, sec=30, whole=True):
    e = wait(s, sec, whole)
    if e is None: return False
    a, b, c, d = box(e); sh(f'input tap {(a+c)//2} {(b+d)//2}'); time.sleep(1.2); return True
def back(): sh('input keyevent 4'); time.sleep(1.2)
def playing(): return re.search(r'state=(?:PLAYING|PlaybackState \{state=(?:PLAYING|3))', sh('dumpsys media_session')) is not None
def title():
    m = re.search(r'description=([^\n]*)', sh('dumpsys media_session')); return m.group(1) if m else ''
def spot():
    m = re.search(r'position=(\d+)', sh('dumpsys media_session')); return int(m.group(1)) if m else -1


P = sys.argv[1]
def mini():
    l = [box(x) for x in nodes() if (x.get('content-desc') or '') in ('Play', 'Pause') and box(x)[1] < SCREEN[1] - 60]
    return max(l, key=lambda b: b[1]) if l else None       # the lowest one: Home has play buttons too
def state(name, want):
    time.sleep(2.5); up = find('Close') is not None; shot(name + ('-ok' if up == want else '-WRONG'))
    if up != want: bad.append(name)
sh('settings put global hide_error_dialogs 1'); time.sleep(15)
for size, dpi, font in (('1080x2400', 420, 1.0), ('720x1600', 320, 1.0), ('1080x2340', 480, 1.3), ('2296x1615', 340, 1.0)):
    sh(f'wm size {size}'); sh(f'wm density {dpi}'); sh(f'settings put system font_scale {font}'); w, h = map(int, size.split('x')); SCREEN[:] = [w, h]; k = size + '-'
    sh(f'am force-stop {P}'); sh(f'pm grant {P} android.permission.POST_NOTIFICATIONS'); sh(f'am start -n {P}/com.shirmusic.app.MainActivity --ez sample true'); time.sleep(12)
    if not playing(): bad.append(k + 'not playing')
    m = mini()
    if m is None: bad.append(k + 'no small player'); shot(k + 'no-mini'); continue
    y = (m[1] + m[3]) // 2; x = w * 2 // 5; sh(f'input swipe {x} {int(h*.6)} {x} {int(h*.35)} 600'); time.sleep(2); shot(k + 'home-lower'); shot(k + 'mini')
    def close():
        if find('Close') is not None: sh('input keyevent 4'); time.sleep(2)
    sh(f'input tap {x} {y}'); state(k + 'tap', True); close(); state(k + 'back', False)
    sh(f'input swipe {x} {y} {x} {int(h*.25)} 250'); state(k + 'fast-swipe-up', True)
    sh(f'input swipe {x} {int(h*.3)} {x} {int(h*.85)} 250'); state(k + 'pull-down', False)
    sh(f'input swipe {x} {y} {x} {int(h*.3)} 1500'); state(k + 'slow-swipe-up', True); close()
    sh(f'input swipe {x} {y} {x} {y - 60} 120'); time.sleep(1.5); shot(k + 'flick')
    if find('Close') is not None: close()
    sh(f'input swipe {x} {y} {x} {y - 260} 90'); state(k + 'quick-flick-up', True); close()
    sh(f'input swipe {x} {y} {x} {y - 40} 700'); state(k + 'little-drag', False)
    sh(f'input tap {x} {y}'); state(k + 'tap-after-drag', True)
    sh(f'input swipe {x} {int(h*.4)} {x} {int(h*.5)} 900'); state(k + 'little-pull', True)
    close(); sh(f'input tap {x} {y}'); time.sleep(.15); sh(f'input tap {x} {y}'); state(k + 'double-tap', True); close()
    sh(f'input tap {x} {y}'); state(k + 'tap-again', True)
log = adb('logcat', '-d', '-s', 'Shir', 'AndroidRuntime').decode(errors='replace'); open('out/log.txt', 'w').write(log)
if 'FATAL EXCEPTION' in log: bad.append('it crashed')
print('PROBLEMS:' if bad else 'ALL GOOD', bad); sys.exit(1 if bad else 0)
