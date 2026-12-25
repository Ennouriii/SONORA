"""Draws the SawTone app icon (needs Pillow): python3 scripts/make-icon.py"""
import json, math, pathlib
from PIL import Image, ImageChops, ImageDraw, ImageFilter
OUT = pathlib.Path(__file__).parent.parent / "SawTone/Resources/Assets.xcassets"
S = 2048
def lerp(a, b, t): return tuple(round(x + (y - x) * t) for x, y in zip(a, b))
body = Image.new("RGBA", (S, S)); d = ImageDraw.Draw(body)
for y in range(S): d.line([(0, y), (S, y)], fill=lerp((58, 61, 68), (24, 25, 29), y / S) + (255,))
levels = [0.60, 0.80, 0.52, 0.30, 0.66]
xs = [S * (0.5 + (i - 2) * 0.128) for i in range(5)]; top, bottom = S * 0.27, S * 0.73
glow = Image.new("RGBA", (S, S)); g = ImageDraw.Draw(glow)
for x, l in zip(xs, levels):
    y = bottom - (bottom - top) * l
    d.rounded_rectangle([x - 17, top - 50, x + 17, bottom + 50], 17, fill=(13, 14, 16, 255))
    g.rounded_rectangle([x - 11, y, x + 11, bottom + 44], 11, fill=(242, 165, 65, 255))
body.alpha_composite(glow.filter(ImageFilter.GaussianBlur(26))); body.alpha_composite(glow); d = ImageDraw.Draw(body)
# Drawn on its own and then blended: straight into the picture it would leave see-through strips, and macOS 26 frames such icons.
soft = Image.new("RGBA", (S, S))
for x, l in zip(xs, levels): y = bottom - (bottom - top) * l; ImageDraw.Draw(soft).rounded_rectangle([x - 86, y - 46 + 14, x + 86, y + 46 + 14], 22, fill=(8, 9, 10, 120))
body.alpha_composite(soft); d = ImageDraw.Draw(body)
for x, l in zip(xs, levels):
    y = bottom - (bottom - top) * l
    d.rounded_rectangle([x - 86, y - 46, x + 86, y + 46], 22, fill=(86, 90, 99, 255)); d.rounded_rectangle([x - 82, y - 42, x + 82, y + 42], 19, fill=(66, 69, 77, 255))
    d.rounded_rectangle([x - 62, y - 8, x + 62, y + 8], 8, fill=(255, 184, 88, 255))
# Apple's shape: 824 of 1024 pixels wide, with corners that curve gradually. macOS 26 puts any other shape in a grey frame.
def shape(a, b, k=4):
    r = (b - a) * 0.225
    corner = [((1.52866483, 0), (1.08849323, 0), (0.86840689, 0), (0.63149399, 0.07491100)), ((0.63149399, 0.07491100), (0.37282392, 0.16905899), (0.16905899, 0.37282392), (0.07491100, 0.63149399)), ((0.07491100, 0.63149399), (0, 0.86840689), (0, 1.08849323), (0, 1.52866483))]
    one = [tuple(sum(w * p[i] for w, p in zip(((1 - t) ** 3, 3 * t * (1 - t) ** 2, 3 * t * t * (1 - t), t ** 3), c)) * r for i in (0, 1)) for c in corner for t in (n / 60 for n in range(61))]
    points = [(a + x, a + y) for x, y in one] + [(a + x, b - y) for x, y in reversed(one)] + [(b - x, b - y) for x, y in one] + [(b - x, a + y) for x, y in reversed(one)]
    big = Image.new("L", (S * k // 2, S * k // 2)); ImageDraw.Draw(big).polygon([(x * k / 2, y * k / 2) for x, y in points], fill=255); return big.resize((S, S), Image.LANCZOS)
a, b = S * 100 / 1024, S * 924 / 1024; mask = shape(a, b)
icon = Image.new("RGBA", (S, S)); shadow = Image.new("RGBA", (S, S)); shadow.paste((0, 0, 0, 90), (0, 20), mask); icon.alpha_composite(shadow.filter(ImageFilter.GaussianBlur(10))); icon.paste(body, (0, 0), mask)
rim = Image.new("RGBA", (S, S), (255, 255, 255, 38)); rim.putalpha(ImageChops.subtract(shape(a + 3, b - 3), shape(a + 8, b - 8)).point(lambda v: v * 38 // 255)); icon.alpha_composite(rim)
images = []
for size in (16, 32, 128, 256, 512):
    for scale in (1, 2):
        name = f"icon_{size}@{scale}x.png"; icon.resize((size * scale,) * 2, Image.LANCZOS).save(OUT / "AppIcon.appiconset" / name, optimize=True)
        images.append({"filename": name, "idiom": "mac", "scale": f"{scale}x", "size": f"{size}x{size}"})
info = {"author": "xcode", "version": 1}
(OUT / "AppIcon.appiconset/Contents.json").write_text(json.dumps({"images": images, "info": info}, indent=2)); (OUT / "Contents.json").write_text(json.dumps({"info": info}, indent=2))
