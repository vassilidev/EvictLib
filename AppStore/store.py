# store.py <raw-dir> <out-dir> : App Store previews, 1320x2868, caption on the icon's gradient above the real app screen.
import os, subprocess, sys, html

raw, out = sys.argv[1], sys.argv[2]
shots = [  # (raw stem, title, subtitle)
    ('01-home', 'See what fills<br>your iPhone', 'Measured on your iPhone. Nothing is uploaded.'),
    ('02-largest', 'Biggest files first', 'Pick a few videos, free gigabytes.'),
    ('03-swipe', 'Swipe to sort', 'Left to delete, right to keep. Largest first.'),
    ('04-duplicates', 'Keep the best shot', 'Near-identical copies grouped, extras pre-selected.'),
    ('05-compress', 'Shrink, don’t delete', 'Same memories, a fraction of the space.'),
    ('06-play', 'Clean up while<br>you play', 'Daily 10, On This Day, a 60-second sprint.'),
    ('07-thisorthat', 'This or That', 'Two look-alikes. Tap the one to keep.'),
    ('08-reminders', 'A nudge when<br>it’s time', 'Weekly, or when new photos pile up.'),
]
chrome = '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'
os.makedirs(out, exist_ok=True)
for stem, title, sub in shots:
    src = f'{raw}/{stem}-light.png'
    page = f'{out}/{stem}.html'
    open(page, 'w').write(f'''<!doctype html><html><head><meta charset="utf-8"><style>
html,body{{margin:0;width:1320px;height:2868px;overflow:hidden}}
body{{background:radial-gradient(120% 60% at 15% 0%,#4A9BFF 0%,rgba(74,155,255,0) 60%),linear-gradient(165deg,#3D7BF5 0%,#4458E3 45%,#4B3FD1 100%);
font-family:-apple-system,"SF Pro Display",sans-serif;color:#fff}}
h1{{margin:0;padding-top:{150 if '<br>' in title else 210}px;text-align:center;font-weight:700;font-size:{112 if '<br>' in title else 124}px;line-height:1.04;letter-spacing:-3px}}
p{{margin:34px 120px 0;text-align:center;font-size:50px;line-height:1.25;font-weight:500;color:rgba(255,255,255,.82);letter-spacing:-.5px}}
.phone{{position:absolute;left:110px;top:700px;width:1100px;border:16px solid #0C0C10;border-radius:156px;overflow:hidden;
box-shadow:0 0 0 3px rgba(255,255,255,.22),0 60px 160px rgba(20,10,90,.55)}}
.phone img{{display:block;width:100%}}
.island{{position:absolute;left:50%;top:27px;width:315px;height:92px;margin-left:-157px;border-radius:46px;background:#000}}
</style></head><body><h1>{title}</h1><p>{sub}</p><div class="phone"><img src="file://{html.escape(src)}"><div class="island"></div></div></body></html>''')
    png = f'{out}/{stem}.png'
    subprocess.run([chrome, '--headless=new', '--disable-gpu', '--hide-scrollbars', '--allow-file-access-from-files',
                    f'--screenshot={png}', '--window-size=1320,2868', '--force-device-scale-factor=1', f'file://{page}'],
                   check=True, capture_output=True)
    os.remove(page)
    print('ok', png)
