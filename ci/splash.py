import glob, re
from PIL import Image
BG = (245, 245, 243)
logo = Image.open("ci/ios-icon-1024.png").convert("RGBA")
n = 0
for f in glob.glob("android/app/src/main/res/drawable*/splash.png"):
    w, h = Image.open(f).size
    side = int(min(w, h) * 0.28)
    lg = logo.resize((side, side), Image.LANCZOS)
    mask = Image.new("L", (side, side), 0)
    from PIL import ImageDraw
    ImageDraw.Draw(mask).rounded_rectangle([0, 0, side - 1, side - 1], radius=int(side * 0.22), fill=255)
    im = Image.new("RGB", (w, h), BG)
    im.paste(lg, ((w - side) // 2, (h - side) // 2), mask)
    im.save(f)
    n += 1
print("splash images:", n)
p = "android/app/src/main/res/values/styles.xml"
s = open(p).read()
m = re.search(r'(<style name="AppTheme\.NoActionBarLaunch"[^>]*>)(.*?)(</style>)', s, re.S)
if m:
    add = '\n        <item name="windowSplashScreenBackground">#F5F5F3</item>\n        <item name="windowSplashScreenAnimatedIcon">@mipmap/ic_launcher</item>\n    '
    s = s[:m.end(2)] + add + s[m.end(2):]
    open(p, "w").write(s)
    print("styles patched")
else:
    print("launch style not found")
