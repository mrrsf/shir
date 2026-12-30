"""Uses Shir on an emulator the way a person would, and saves pictures. Run by "Shir Android check"."""
import re, subprocess, sys, time, xml.etree.ElementTree as ET
P = 'com.shirmusic.app.lab'; n = 0; bad = []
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

w, h = map(int, re.findall(r'(\d+)x(\d+)', sh('wm size'))[0])
quick = len(sys.argv) > 1       # the signed app, before it's published: does it open and fill Home?
if quick: P = 'com.shirmusic.app'
sh('settings put global hide_error_dialogs 1'); time.sleep(20); sh('am broadcast -a android.intent.action.CLOSE_SYSTEM_DIALOGS')
if find('Wait') is not None: tap('Wait')
sh(f'pm grant {P} android.permission.POST_NOTIFICATIONS'); sh(f'monkey -p {P} 1'); time.sleep(8); shot('welcome')
shot('home-loading')
if quick:         # nobody gets in without an account
    if find('Sign in') is None: bad.append('no sign-in page')
    for s in ('Not now', 'Home', 'Search'):
        if find(s) is not None: bad.append('got in without an account: ' + s)
    tap('Create an account'); shot('create'); log = adb('logcat', '-d', '-s', 'Shir', 'AndroidRuntime').decode(errors='replace'); open('out/log.txt', 'w').write(log)
    if 'FATAL EXCEPTION' in log: bad.append('it crashed')
    print('PROBLEMS:' if bad else 'ALL GOOD', bad); sys.exit(1 if bad else 0)
if ' net 429 ' in adb('logcat', '-d', '-s', 'Shir').decode(errors='replace'):
    print('SKIPPED: YouTube is limiting this server, so there is nothing to look at'); shot('limited'); sys.exit(0)
t0 = time.time(); wait('New release', 60, False); print('Home was there after', round(time.time() - t0), 's', flush=True); shot('home-new-phone')
tap('Search'); shot('search-browse'); tap('What do you want to listen to?'); sh('input text "ishay%sribo"'); time.sleep(8); shot('search-results')
hit = next((e for e in nodes() if (e.get('text') or '').startswith('Song • ')), None)
if hit is None: bad.append('no songs in search')
else:
    a, b, c, d = box(hit); sh(f'input tap {(a+c)//2} {(b+d)//2}')
    ok = False
    for i in range(45):
        time.sleep(1)
        if playing(): ok = True; print('playing after about', i + 1, 's', flush=True); break
    if not ok: bad.append('song did not play')
    p = spot(); time.sleep(6); q = spot(); print('position', p, '->', q, flush=True); shot('playing-mini')
    sh(f'input tap {w//3} {int(h*.872)}'); time.sleep(3); shot('player')
    sh(f'input swipe {w//2} {int(h*.8)} {w//2} {int(h*.25)} 400'); time.sleep(8); shot('player-lyrics-card'); sh(f'input swipe {w//2} {int(h*.3)} {w//2} {int(h*.95)} 300'); time.sleep(2)
    tap('Lyrics'); time.sleep(3); shot('lyrics'); back(); tap('Queue'); shot('queue'); back()
    sh(f'input swipe {w//2} {int(h*.3)} {w//2} {int(h*.9)} 250'); time.sleep(2); shot('player-pulled-down')
    # With the screen off and Shir in the background, the next songs still have to come.
    sh('input keyevent 3'); time.sleep(1); sh('input keyevent 223'); time.sleep(1); one = title(); sh('cmd media_session dispatch next'); time.sleep(20); two = title(); print('next with the screen off:', one, '->', two, flush=True)
    if one == two: bad.append('next did nothing')
    print('playing in the background:', playing(), flush=True)
    if not playing(): bad.append('stopped in the background')
    sh('input keyevent 224'); sh('wm dismiss-keyguard'); sh(f'monkey -p {P} 1'); time.sleep(2)
back(); time.sleep(1)
if find('Artist') is None: tap('Search'); tap('What do you want to listen to?', 5); sh('input text "ishay%sribo"'); time.sleep(8); back()
tap('Artist'); time.sleep(6); shot('artist'); sh(f'input swipe {w//2} {int(h*.75)} {w//2} {int(h*.2)} 400'); time.sleep(3); shot('artist-down'); sh(f'input swipe {w//2} {int(h*.6)} {w//2} {int(h*.4)} 600'); time.sleep(2)
card = next((e for e in nodes() if (e.get('text') or '') == 'Album'), None)
if card is None: bad.append('no albums on the artist page')
if card is not None: a, b, c, d = box(card); sh(f'input tap {(a+c)//2} {b-60}'); time.sleep(6); shot('album'); sh(f'input swipe {w//2} {int(h*.75)} {w//2} {int(h*.2)} 400'); time.sleep(1); shot('album-down')
tap('Your Library'); shot('library'); tap('Liked Songs'); shot('liked'); tap('Settings'); shot('settings');
tap('Home'); time.sleep(25); shot('home'); sh(f'input swipe {w//2} {int(h*.75)} {w//2} {int(h*.2)} 400'); time.sleep(3); shot('home-down')
log = adb('logcat', '-d', '-s', 'Shir', 'AndroidRuntime', t=60).decode(errors='replace'); open('out/log.txt', 'w').write(log)
if 'FATAL EXCEPTION' in log: bad.append('it crashed')
print('PROBLEMS:' if bad else 'ALL GOOD', bad); sys.exit(1 if bad else 0)
