"""Draws Folio's icon for iPadOS's Dark and Tinted/Clear home screen looks.

The normal icon (AppIcon.png) stays as it is. iPadOS uses:
  AppIcon-Dark.png    dark home screen: the pages on a see-through background
  AppIcon-Tinted.png  tinted and clear looks: grey shades only, the system adds the colour/glass

Run:  python scripts/make-icon-variants.py
"""
import math
from pathlib import Path
from PIL import Image, ImageDraw

OUT = Path(__file__).resolve().parent.parent / "Resources" / "Assets.xcassets" / "AppIcon.appiconset"
S = 4                      # drawn 4x larger, then scaled down for smooth edges
SIZE = 1024
PAGE = (470, 630)          # page size, in icon pixels
RADIUS = 38


def page(fill, line, wave=None, dot=None, lines=True):
    w, h = PAGE[0] * S, PAGE[1] * S
    img = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    d.rounded_rectangle([0, 0, w - 1, h - 1], radius=RADIUS * S, fill=fill)
    if lines:
        for y in (178, 253, 328, 403, 478, 553):
            d.line([(40 * S, y * S), (430 * S, y * S)], fill=line, width=6 * S)
    if wave:
        # Round discs close together make a smooth, round-ended line.
        r = 15 * S
        for i in range(0, 1201):
            x = 42 + (408 - 42) * i / 1200
            y = 317 - 55 * math.cos(2 * math.pi * (x - 118) / 288)
            d.ellipse([x * S - r, y * S - r, x * S + r, y * S + r], fill=wave)
    if dot:
        x, y, r = 408 * S, 262 * S, 21 * S
        d.ellipse([x - r, y - r, x + r, y + r], fill=dot)
    return img


def shadow(img, alpha):
    """A soft drop shadow in the page's shape."""
    a = img.split()[3].point(lambda v: v * alpha // 255)
    sh = Image.new("RGBA", img.size, (0, 0, 0, 0))
    sh.putalpha(a)
    from PIL import ImageFilter
    return sh.filter(ImageFilter.GaussianBlur(18 * S))


def compose(back, front, bg=None, shadow_alpha=90):
    canvas = Image.new("RGBA", (SIZE * S, SIZE * S), bg or (0, 0, 0, 0))
    c = (516 * S, 515 * S)
    for img, angle in ((back, 6.6), (front, -3.4)):
        r = img.rotate(angle, resample=Image.BICUBIC, expand=True)
        pos = (c[0] - r.width // 2, c[1] - r.height // 2)
        if shadow_alpha:
            sh = shadow(r, shadow_alpha)
            canvas.alpha_composite(sh, (pos[0], pos[1] + 14 * S))
        canvas.alpha_composite(r, pos)
    return canvas.resize((SIZE, SIZE), Image.LANCZOS)


# Dark: soft grey pages (not glaring white), the teal wave kept as the one bit of colour.
dark = compose(
    back=page((92, 100, 112, 255), (0, 0, 0, 0), lines=False),
    front=page((214, 220, 228, 255), (176, 190, 204, 255), wave=(30, 74, 140, 255), dot=(43, 182, 192, 255)),
    shadow_alpha=140,
)
dark.save(OUT / "AppIcon-Dark.png")

# Tinted / clear: grey only. Bright parts take the tint most, so the wave is the brightest
# thing and the pages are mid grey: it reads as "a page with writing" through the glass.
tinted = compose(
    back=page((70, 70, 70, 255), (0, 0, 0, 0), lines=False),
    front=page((150, 150, 150, 255), (120, 120, 120, 255), wave=(255, 255, 255, 255), dot=(255, 255, 255, 255)),
    bg=(0, 0, 0, 255),
    shadow_alpha=0,
)
tinted.convert("L").convert("RGB").save(OUT / "AppIcon-Tinted.png")
print("wrote", OUT)
