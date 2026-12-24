"""Draws the SawTone app icon (needs Pillow): python3 scripts/make-icon.py"""
import json, math, pathlib
from PIL import Image, ImageDraw, ImageFilter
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
for x, l in zip(xs, levels):
    y = bottom - (bottom - top) * l
    d.rounded_rectangle([x - 86, y - 46 + 14, x + 86, y + 46 + 14], 22, fill=(8, 9, 10, 120))
    d.rounded_rectangle([x - 86, y - 46, x + 86, y + 46], 22, fill=(86, 90, 99, 255)); d.rounded_rectangle([x - 82, y - 42, x + 82, y + 42], 19, fill=(66, 69, 77, 255))
    d.rounded_rectangle([x - 62, y - 8, x + 62, y + 8], 8, fill=(255, 184, 88, 255))
mask = Image.new("L", (S, S)); m = ImageDraw.Draw(mask); a, b = S * 0.0977, S * 0.9023; m.rounded_rectangle([a, a, b, b], (b - a) * 0.225, fill=255)
icon = Image.new("RGBA", (S, S)); shadow = Image.new("RGBA", (S, S)); shadow.paste((0, 0, 0, 90), (0, 20), mask); icon.alpha_composite(shadow.filter(ImageFilter.GaussianBlur(24))); icon.paste(body, (0, 0), mask)
rim = Image.new("RGBA", (S, S)); ImageDraw.Draw(rim).rounded_rectangle([a + 3, a + 3, b - 3, b - 3], (b - a) * 0.223, outline=(255, 255, 255, 38), width=5); icon.alpha_composite(rim)
images = []
for size in (16, 32, 128, 256, 512):
    for scale in (1, 2):
        name = f"icon_{size}@{scale}x.png"; icon.resize((size * scale,) * 2, Image.LANCZOS).save(OUT / "AppIcon.appiconset" / name, optimize=True)
        images.append({"filename": name, "idiom": "mac", "scale": f"{scale}x", "size": f"{size}x{size}"})
info = {"author": "xcode", "version": 1}
(OUT / "AppIcon.appiconset/Contents.json").write_text(json.dumps({"images": images, "info": info}, indent=2)); (OUT / "Contents.json").write_text(json.dumps({"info": info}, indent=2))
