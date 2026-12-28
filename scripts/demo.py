#!/usr/bin/env python3
"""Makes a folder of made-up pages, posters, GIFs and videos to try Paperwall with. The screenshots in docs use it.

    python3 scripts/demo.py ~/Desktop/Paperwall\\ Demo

Needs Pillow, and ffmpeg for the videos.
"""
import math, os, random, subprocess, sys, time
from pathlib import Path
from PIL import Image, ImageDraw

if len(sys.argv) != 2: sys.exit(__doc__)
ROOT = Path(sys.argv[1]).expanduser()
if ROOT.exists() and any(ROOT.iterdir()): sys.exit(f"{ROOT} isn't empty.")
random.seed(7)
DAY = 86400


def dated(path, days):
    when = time.time() - days * DAY
    os.utime(path, (when, when))


# Pages -----------------------------------------------------------------------------------------------------------

def page(name, title, days, css, body):
    path = ROOT / name
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(f"""<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>{title}</title>
<style>*{{box-sizing:border-box;margin:0}}body{{font:17px/1.55 -apple-system,sans-serif;padding:64px}}h1{{font-size:64px;line-height:1.05;letter-spacing:-.02em}}{css}</style>{body}""")
    dated(path, days)


def rows(items, tag="div"): return "".join(f"<{tag}>{i}</{tag}>" for i in items)


page("Travel/lisbon.html", "Five Days in Lisbon", 1, """body{background:#f4e9d8;color:#24406b}h1{font:700 96px/0.95 Georgia;color:#d4552d}
.d{display:grid;grid-template-columns:120px 1fr;gap:20px;border-top:2px solid #24406b;padding:22px 0;font-size:21px}.d b{color:#d4552d;font-size:26px}p{margin:22px 0 40px;font-size:22px}""",
     "<h1>Five days<br>in Lisbon</h1><p>Tiles, trams and a long lunch by the river.</p>" + "".join(
         f"<div class=d><b>{d}</b><span>{t}</span></div>" for d, t in [("Day 1", "Alfama on foot, then the miradouro before sunset"), ("Day 2", "Tile museum in the morning, fado at night"),
         ("Day 3", "Train to Sintra. Book the palace for nine"), ("Day 4", "Belém, custard tarts, the tower"), ("Day 5", "Slow breakfast, bookshops, last swim at Cascais")]))
page("Travel/night-trains.html", "Night Trains of Europe", 34, """body{background:#101a33;color:#e8ecf8}h1{color:#ffd166}.r{display:flex;justify-content:space-between;border-bottom:1px solid #33426b;padding:20px 0;font-size:22px}p{margin:20px 0 36px;color:#a9b6d8}""",
     "<h1>Night trains<br>of Europe</h1><p>Fall asleep in one city, wake up in another.</p>" + "".join(f"<div class=r><span>{a}</span><b>{b}</b></div>" for a, b in [
         ("Vienna → Venice", "11 h"), ("Paris → Nice", "12 h"), ("Stockholm → Narvik", "18 h"), ("Zurich → Prague", "13 h"), ("Rome → Palermo", "12 h")]))
page("Recipes/focaccia.html", "Overnight Focaccia", 3, """body{background:#fffaf0;color:#3a2c1a}h1{font-family:Georgia;color:#7a8b2d}ol{margin-top:30px;font-size:22px;padding-left:28px}li{margin:14px 0}
.b{height:230px;border-radius:26px;margin:34px 0;background:radial-gradient(circle at 20% 40%,#7a8b2d 0 14px,transparent 15px),radial-gradient(circle at 55% 65%,#7a8b2d 0 12px,transparent 13px),radial-gradient(circle at 80% 30%,#c4472b 0 16px,transparent 17px),radial-gradient(circle at 38% 22%,#c4472b 0 12px,transparent 13px),#e6b45c}""",
     "<h1>Overnight focaccia</h1><div class=b></div><ol>" + rows(["Mix flour, water, salt and a pinch of yeast", "Fold four times, then rest in the fridge", "Tip into an oiled tray and dimple", "Bake hot until the edges are crisp"], "li") + "</ol>")
page("Recipes/dumplings.html", "饺子的五种包法", 40, """body{background:#c8322b;color:#fff3dc}h1{font-size:88px}.g{display:grid;grid-template-columns:repeat(2,1fr);gap:18px;margin-top:44px}.g div{background:#fff3dc;color:#8f1f1a;border-radius:18px;padding:26px;font-size:26px;font-weight:600}""",
     "<h1>饺子的<br>五种包法</h1><div class=g>" + rows(["元宝", "月牙", "麦穗", "柳叶", "四喜"]) + "</div>")
page("Design/type-specimen.html", "Type Specimen: Garamond", 6, """body{background:#fff;color:#111}h1{font:400 340px/0.8 Garamond,Georgia;letter-spacing:-.05em}p{font:30px/1.35 Garamond,Georgia;margin-top:50px;border-top:4px solid #111;padding-top:24px}""",
     "<h1>Aa</h1><p>ABCDEFGHIJKLMNOPQRSTUVWXYZ<br>abcdefghijklmnopqrstuvwxyz<br>0123456789 &amp; ? ! §</p><p>Quiet letters for long books.</p>")
page("Design/autumn-palette.html", "Autumn Palette", 12, """body{padding:0;color:#fff;background:#fff}.s{height:118px;padding:36px 44px;font:600 26px ui-monospace,monospace;display:flex;justify-content:space-between}""",
     "".join(f"<div class=s style='background:{c}'><span>{n}</span><span>{c}</span></div>" for n, c in [("Rust", "#a4452c"), ("Pumpkin", "#d9772b"), ("Wheat", "#d9a441"), ("Moss", "#6f7a3a"), ("Pine", "#2f4a3c"), ("Plum", "#54304a")]))
page("Design/onboarding-flow.html", "Onboarding Flow", 9, """body{background:#eef0ff;color:#23235b}.f{display:flex;gap:22px;margin-top:50px}.f div{flex:1;height:420px;border-radius:34px;background:#fff;padding:28px;font-size:22px;font-weight:600;box-shadow:0 10px 30px #5a5cf02b}.f i{display:block;height:200px;border-radius:20px;margin-bottom:24px;background:linear-gradient(140deg,#5a5cf0,#ff8fb1)}""",
     "<h1>Onboarding flow</h1><div class=f>" + rows(["<i></i>Say hello", "<i></i>Pick a folder", "<i></i>See your wall"]) + "</div>")
bars = [38, 52, 47, 66, 71, 90]
page("Work/quarterly-review.html", "Quarterly Review", 16, """body{background:#f7f8fa;color:#1b2430}.k{display:flex;gap:20px;margin:36px 0}.k div{flex:1;background:#fff;border-radius:16px;padding:26px;font-size:18px;color:#66758a}.k b{display:block;font-size:52px;color:#1b2430;line-height:1.2}.c{display:flex;align-items:flex-end;gap:18px;height:340px;background:#fff;border-radius:16px;padding:30px}.c i{flex:1;background:#2f6fed;border-radius:8px 8px 0 0}.c i:last-child{background:#12b886}""",
     "<h1>Quarterly review</h1><div class=k><div><b>1,284</b>visitors a day</div><div><b>4.7</b>average rating</div><div><b>31%</b>came back</div></div><div class=c>" + "".join(f"<i style='height:{b}%'></i>" for b in bars) + "</div>")
page("Work/launch-checklist.html", "Launch Checklist", 21, """body{background:#fdf6b2;color:#2b2a12}h1{font-size:76px}.i{display:flex;gap:18px;align-items:center;font-size:26px;padding:17px 0;border-bottom:2px dashed #cfc46a}.i:before{content:"";width:28px;height:28px;border:3px solid #2b2a12;border-radius:8px}.i.d:before{background:#2b2a12}""",
     "<h1>Launch checklist</h1><br>" + "".join(f"<div class='i {d}'>{t}</div>" for t, d in [("Write the announcement", "d"), ("Record a short demo", "d"), ("Check every link", "d"), ("Ask three friends to try it", ""), ("Prepare the press page", ""), ("Sleep", "")]))
page("Work/habit-dashboard.html", "Habit Dashboard", 27, """body{background:#0d1117;color:#e6edf3}.g{display:grid;grid-template-columns:repeat(18,1fr);gap:7px;margin:40px 0}.g i{aspect-ratio:1;border-radius:5px}.k{display:flex;gap:40px;font-size:20px;color:#8b98a9}.k b{display:block;font-size:46px;color:#3fb950}""",
     "<h1>Habits</h1><div class=g>" + "".join(f"<i style='background:{random.choice(['#161b22', '#0e4429', '#006d32', '#26a641', '#39d353'])}'></i>" for _ in range(18 * 8)) + "</div><div class=k><div><b>42</b>day streak</div><div><b>86%</b>this month</div></div>")
page("Reading/books.html", "Reading List", 48, """body{background:#efe7dd;color:#2d2320}h1{font-family:Georgia}.s{display:flex;align-items:flex-end;gap:8px;height:460px;margin-top:50px;border-bottom:14px solid #8a6748}.s i{display:block;border-radius:4px 4px 0 0;width:62px}""",
     "<h1>Reading list</h1><div class=s>" + "".join(f"<i style='height:{random.randint(58, 98)}%;background:{random.choice(['#c8553d', '#588b8b', '#f28f3b', '#2d3047', '#93b7be', '#e0a458', '#7d4e57'])}'></i>" for _ in range(13)) + "</div>")
page("Reading/moon-missions.html", "A Short History of Moon Missions", 75, """body{background:radial-gradient(circle at 82% 16%,#f3f1ea 0 120px,transparent 122px),#15161c;color:#f3f1ea}h1{max-width:8em}.t{border-left:3px solid #6b6f80;margin:60px 0 0 8px;padding-left:34px;font-size:22px}.t div{margin-bottom:30px}.t b{color:#ffb703;margin-right:14px}""",
     "<h1>A short history of Moon missions</h1><div class=t>" + rows(["<b>1959</b>First probe reaches the surface", "<b>1966</b>First soft landing", "<b>1969</b>First footsteps", "<b>1976</b>Last samples of the century", "<b>2019</b>First landing on the far side"]) + "</div>")
page("Home/garden-plan.html", "Garden Plan", 62, """body{background:#e3efd6;color:#274029}.g{display:grid;grid-template-columns:repeat(3,1fr);gap:16px;margin-top:40px}.g div{height:170px;border-radius:20px;padding:22px;color:#fff;font-size:24px;font-weight:700}""",
     "<h1>Garden plan</h1><div class=g>" + "".join(f"<div style='background:{c}'>{n}</div>" for n, c in [("Tomatoes", "#d1495b"), ("Beans", "#4c8c4a"), ("Lavender", "#8e7cc3"), ("Squash", "#edae49"), ("Kale", "#2e6f57"), ("Path", "#b9a88c")]) + "</div>")
page("Home/coffee-guide.html", "咖啡冲煮笔记", 90, """body{background:#2a1c15;color:#f3e4d2}h1{font-size:84px;color:#e9b872}.r{display:flex;justify-content:space-between;font-size:27px;padding:20px 0;border-bottom:1px solid #5b4335}""",
     "<h1>咖啡冲煮笔记</h1><br>" + "".join(f"<div class=r><span>{a}</span><b>{b}</b></div>" for a, b in [("手冲", "1:16 · 92°C"), ("法压壶", "1:15 · 4 分钟"), ("摩卡壶", "中小火"), ("冷萃", "12 小时")]))


# Pictures --------------------------------------------------------------------------------------------------------

def save(image, name, days, size):
    path = ROOT / name
    path.parent.mkdir(parents=True, exist_ok=True)
    image.resize(size, Image.LANCZOS).save(path)
    dated(path, days)


def canvas(w, h, color): image = Image.new("RGB", (w * 2, h * 2), color); return image, ImageDraw.Draw(image), w * 2, h * 2


def mix(a, b, t): return tuple(round(x + (y - x) * t) for x, y in zip(a, b))
def rgb(h): return tuple(int(h[i:i + 2], 16) for i in (1, 3, 5))


def gradient(w, h, top, bottom):
    image, draw, W, H = canvas(w, h, top)
    for y in range(H): draw.line([(0, y), (W, y)], fill=mix(rgb(top), rgb(bottom), y / H))
    return image, draw, W, H


def hills(name, days, size, sky, sun, layers):
    image, draw, W, H = gradient(*size, *sky)
    r = W * .16
    draw.ellipse([W * .62 - r, H * .3 - r, W * .62 + r, H * .3 + r], fill=sun)
    for n, color in enumerate(layers):
        base, a, b = H * (.46 + n * .13), random.uniform(1.2, 2.6), random.uniform(0, 6)
        top = [(x, base + math.sin(x / W * math.pi * a + b) * H * .05 + math.sin(x / W * 13 + b) * H * .012) for x in range(0, W + 8, 8)]
        draw.polygon(top + [(W, H), (0, H)], fill=color)
    save(image, name, days, size)


def bauhaus(name, days, colors, grid=(4, 5)):
    side = 200
    image, draw, W, H = canvas(grid[0] * side, grid[1] * side, colors[0])
    s = side * 2
    for gx in range(grid[0]):
        for gy in range(grid[1]):
            x, y = gx * s, gy * s
            back, front = random.sample(colors, 2)
            draw.rectangle([x, y, x + s, y + s], fill=back)
            kind = random.randrange(5)
            if kind == 0: draw.ellipse([x + s * .12, y + s * .12, x + s * .88, y + s * .88], fill=front)
            elif kind == 1: draw.pieslice([x - s, y - s, x + s, y + s], 0, 90, fill=front)
            elif kind == 2: draw.polygon([(x, y + s), (x + s, y + s), (x + s, y)], fill=front)
            elif kind == 3: draw.pieslice([x, y, x + 2 * s, y + 2 * s], 180, 270, fill=front)
            else:
                for i in range(4): draw.rectangle([x, y + s * i / 4, x + s, y + s * (i + .5) / 4], fill=front)
    save(image, name, days, (grid[0] * side, grid[1] * side))


def rings(name, days, size, back, colors):
    image, draw, W, H = canvas(*size, back)
    for cx, cy in [(W * .3, H * .28), (W * .74, H * .56), (W * .28, H * .84)]:
        for i in range(7):
            r = W * .3 * (1 - i / 7)
            draw.ellipse([cx - r, cy - r, cx + r, cy + r], fill=colors[i % len(colors)])
    save(image, name, days, size)


def terrazzo(name, days, size, back, colors):
    image, draw, W, H = canvas(*size, back)
    for _ in range(170):
        x, y, r = random.uniform(0, W), random.uniform(0, H), random.uniform(W * .015, W * .06)
        turn = random.uniform(0, 6)
        draw.polygon([(x + math.cos(turn + a) * r * random.uniform(.6, 1.2), y + math.sin(turn + a) * r * random.uniform(.6, 1.2)) for a in [0, 1.1, 2.2, 3.4, 4.6, 5.5]], fill=random.choice(colors))
    save(image, name, days, size)


def waves(name, days, size, colors):
    image, draw, W, H = canvas(*size, colors[0])
    for i in range(16):
        base = H * i / 15
        draw.polygon([(x, base + math.sin(x / W * 7 + i * .55) * H * .035) for x in range(0, W + 8, 8)] + [(W, H), (0, H)], fill=colors[i % len(colors)])
    save(image, name, days, size)


def cubes(name, days, size, tones):
    image, draw, W, H = canvas(*size, tones[1])
    s = W / 9; h = s * math.sqrt(3) / 2
    for row in range(-1, int(H / (s * 1.5)) + 2):
        for col in range(-1, int(W / (h * 2)) + 2):
            x, y = col * h * 2 + (h if row % 2 else 0), row * s * 1.5
            draw.polygon([(x, y), (x + h, y + s / 2), (x, y + s), (x - h, y + s / 2)], fill=tones[0])
            draw.polygon([(x - h, y + s / 2), (x, y + s), (x, y + 2 * s), (x - h, y + 1.5 * s)], fill=tones[1])
            draw.polygon([(x + h, y + s / 2), (x, y + s), (x, y + 2 * s), (x + h, y + 1.5 * s)], fill=tones[2])
    save(image, name, days, size)


hills("Posters/dusk-hills.png", 0, (900, 1200), ("#ffb199", "#ff6a88"), "#fff1c9", ["#c7466f", "#8f2d65", "#5a1f55", "#2c1440"])
bauhaus("Posters/shapes-01.png", 2, ["#f2e8cf", "#e63946", "#1d3557", "#f4a261", "#2a9d8f"])
waves("Wallpapers/tide.png", 4, (900, 1125), ["#caf0f8", "#90e0ef", "#00b4d8", "#0077b6", "#023e8a"])
terrazzo("Posters/terrazzo.png", 7, (1000, 1000), "#f6efe6", ["#e07a5f", "#3d405b", "#81b29a", "#f2cc8f", "#b56576"])
rings("Posters/records.png", 11, (900, 1200), "#fcbf49", ["#003049", "#d62828", "#f77f00", "#eae2b7"])
hills("Wallpapers/north.png", 18, (1200, 800), ("#0b1d3a", "#3a6ea5"), "#f5f3ea", ["#274c77", "#1b3a5c", "#122a44", "#0a1a2d"])
cubes("Posters/blocks.png", 25, (900, 1100), ["#ffd6e0", "#ef476f", "#8f2447"])
bauhaus("Wallpapers/shapes-02.png", 37, ["#faf3dd", "#5e6472", "#ffa69e", "#aed9e0", "#b8f2e6"], (5, 4))
hills("Wallpapers/desert.png", 52, (900, 1200), ("#fef0c7", "#f7a072"), "#ef6351", ["#dd8b5b", "#b9603f", "#833c2b", "#4a2018"])
waves("Wallpapers/meadow.png", 80, (1200, 900), ["#fefae0", "#dda15e", "#bc6c25", "#606c38", "#283618"])
rings("Posters/orbit.png", 100, (1000, 1250), "#14213d", ["#fca311", "#e5e5e5", "#14213d", "#8d99ae"])

icons = ["#ef476f", "#ffd166", "#06d6a0", "#118ab2", "#8338ec", "#ff7f51", "#3a86ff", "#fb5607", "#2ec4b6"]
for n, color in enumerate(icons):
    image, draw, W, H = canvas(500, 500, "#ffffff")
    draw.rounded_rectangle([90, 90, W - 90, H - 90], 190, fill=color)
    if n % 3 == 0: draw.ellipse([330, 330, 670, 670], fill="#ffffff")
    elif n % 3 == 1: draw.polygon([(500, 290), (720, 690), (280, 690)], fill="#ffffff")
    else: draw.rounded_rectangle([320, 320, 680, 680], 70, fill="#ffffff")
    save(image, f"Icon Set/icon-{n + 1:02}.png", 14, (500, 500))


def frames(size, count, back, colors):
    for f in range(count):
        image, draw, W, H = canvas(*size, back)
        for i, color in enumerate(colors):
            turn = 2 * math.pi * (f / count + i / len(colors))
            x, y, r = W / 2 + math.cos(turn) * W * .25, H / 2 + math.sin(turn * (1 if i % 2 else 2)) * H * .22, W * .11
            draw.ellipse([x - r, y - r, x + r, y + r], fill=color)
        yield image.resize(size, Image.LANCZOS)


for name, days, back, colors in [("Motion/orbiting-dots.gif", 5, "#fff4e6", ["#ff6b6b", "#ffd93d", "#6bcb77", "#4d96ff"]), ("Motion/loader.gif", 30, "#22223b", ["#f2e9e4", "#c9ada7", "#9a8c98"])]:
    shots = list(frames((520, 520), 36, back, colors))
    path = ROOT / name; path.parent.mkdir(exist_ok=True)
    shots[0].save(path, save_all=True, append_images=shots[1:], duration=45, loop=0)
    dated(path, days)

for name, days, size, back, colors in [("Motion/title-sequence.mp4", 8, (1280, 720), "#3a0ca3", ["#f72585", "#4cc9f0", "#ffffff", "#ffba08"]), ("Motion/lava-lamp.mp4", 44, (720, 960), "#6a040f", ["#ffba08", "#f48c06", "#dc2f02", "#ffd6a5"])]:
    path = ROOT / name
    encoder = subprocess.Popen(["ffmpeg", "-y", "-loglevel", "error", "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", f"{size[0]}x{size[1]}", "-r", "30", "-i", "-",
                                "-c:v", "libx264", "-pix_fmt", "yuv420p", "-movflags", "+faststart", str(path)], stdin=subprocess.PIPE)
    loop = [f.tobytes() for f in frames(size, 90, back, colors)]
    for _ in range(4):
        for frame in loop: encoder.stdin.write(frame)
    encoder.stdin.close()
    if encoder.wait(): sys.exit("ffmpeg couldn't make " + name)
    dated(path, days)
print("Made", sum(1 for p in ROOT.rglob("*") if p.is_file()), "files in", ROOT)
