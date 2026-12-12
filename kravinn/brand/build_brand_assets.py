"""Builds every icon and app asset from the real Kravinn logo.

The source is brand/kravinn-k-source.png, the artwork as supplied. Everything
downstream is generated from it, so no surface can drift from the mark: the
Android launcher icons, the Play listing icon, the Windows .ico used by the
desktop app and its installer, and the transparent cutout the apps show on
screen.

An earlier version of these icons was drawn from geometry copied out of a Dart
painter, which was an approximation of the logo rather than the logo. This
resizes the artwork instead.

Run:  python brand/build_brand_assets.py
"""

from __future__ import annotations

import os

from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)              # kravinn/
SOURCE = os.path.join(HERE, "kravinn-k-source.png")

# Measured off the source: the mark occupies x 413..857, y 363..859 of a
# 1254x1254 canvas, and is 445x497 — slightly taller than wide.
GROUND = (9, 9, 12, 255)                  # obsidian, matching the app's surfaces


def cutout() -> Image.Image:
    """The mark alone, on transparency, cropped to its own bounds.

    The supplied artwork sits on near-black with no alpha channel. Luminance
    becomes the alpha ramp, so the antialiased edges survive rather than being
    hard-thresholded into a jagged mask.
    """
    source = Image.open(SOURCE).convert("RGB")
    luminance = source.convert("L")

    # A soft ramp: fully transparent at or below 12, fully opaque from 36. The
    # darkest part of the mark itself is around 110, well clear of this.
    alpha = luminance.point(lambda v: 0 if v <= 12 else min(255, int((v - 12) * 255 / 24)))

    mark = source.copy()
    mark.putalpha(alpha)
    return mark.crop(mark.getbbox())


def on_ground(size: int, inset: float, radius_fraction: float | None) -> Image.Image:
    """The mark centred on the obsidian ground, optionally rounded."""
    from PIL import ImageDraw

    canvas = Image.new("RGBA", (size, size), (0, 0, 0, 0))

    if radius_fraction is None:
        canvas.paste(GROUND + (), (0, 0, size, size))
        ground = Image.new("RGBA", (size, size), GROUND)
    else:
        ground = Image.new("RGBA", (size, size), (0, 0, 0, 0))
        ImageDraw.Draw(ground).rounded_rectangle(
            [0, 0, size - 1, size - 1],
            radius=size * radius_fraction,
            fill=GROUND,
        )
    canvas = ground

    mark = cutout()
    available = int(size * (1.0 - 2.0 * inset))
    ratio = mark.width / mark.height
    if ratio >= 1.0:
        width, height = available, max(1, round(available / ratio))
    else:
        width, height = max(1, round(available * ratio)), available

    mark = mark.resize((width, height), Image.LANCZOS)
    canvas.alpha_composite(mark, ((size - width) // 2, (size - height) // 2))
    return canvas


def transparent(size: int) -> Image.Image:
    """The mark alone, no ground — for the adaptive icon and in-app use."""
    mark = cutout()
    ratio = mark.width / mark.height
    height = size
    width = max(1, round(size * ratio))
    return mark.resize((width, height), Image.LANCZOS)


# --- Android ---------------------------------------------------------------

LEGACY = {
    "mipmap-mdpi": 48,
    "mipmap-hdpi": 72,
    "mipmap-xhdpi": 96,
    "mipmap-xxhdpi": 144,
    "mipmap-xxxhdpi": 192,
}

# Adaptive layers are 108dp; only the middle 66dp is guaranteed visible.
ADAPTIVE = {
    "mipmap-mdpi": 108,
    "mipmap-hdpi": 162,
    "mipmap-xhdpi": 216,
    "mipmap-xxhdpi": 324,
    "mipmap-xxxhdpi": 432,
}

# --- Windows ---------------------------------------------------------------

ICO_SIZES = [16, 24, 32, 48, 64, 128, 256]


def main() -> None:
    written: list[str] = []

    def note(path: str, extra: str = "") -> None:
        written.append(f"{os.path.relpath(path, ROOT)}  {extra}".rstrip())

    # 1. Android launcher icons.
    res = os.path.join(ROOT, "mobile", "android", "app", "src", "main", "res")
    for folder, size in LEGACY.items():
        target = os.path.join(res, folder)
        os.makedirs(target, exist_ok=True)

        icon = on_ground(size, inset=0.16, radius_fraction=0.22)
        for name in ("ic_launcher.png", "ic_launcher_round.png"):
            icon.save(os.path.join(target, name))
            note(os.path.join(target, name), f"{size}x{size}")

        foreground = Image.new("RGBA", (ADAPTIVE[folder],) * 2, (0, 0, 0, 0))
        mark = transparent(int(ADAPTIVE[folder] * 0.42))
        foreground.alpha_composite(
            mark,
            ((foreground.width - mark.width) // 2,
             (foreground.height - mark.height) // 2),
        )
        path = os.path.join(target, "ic_launcher_foreground.png")
        foreground.save(path)
        note(path, f"{ADAPTIVE[folder]}x{ADAPTIVE[folder]} adaptive")

    # 2. Play listing icon: exactly 512, square, no transparency allowed.
    store = os.path.join(ROOT, "mobile", "store")
    os.makedirs(store, exist_ok=True)
    listing = Image.new("RGBA", (512, 512), GROUND)
    listing.alpha_composite(on_ground(512, inset=0.16, radius_fraction=0.22))
    path = os.path.join(store, "play-icon-512.png")
    listing.convert("RGB").save(path)
    note(path, "512x512 Play listing")

    # 3. Windows icon, for the app and the installer.
    frames = [on_ground(s, inset=0.12, radius_fraction=0.22) for s in ICO_SIZES]
    for path in (
        os.path.join(ROOT, "desktop_app", "windows", "runner", "resources", "app_icon.ico"),
        os.path.join(ROOT, "desktop_app", "installer", "kravinn.ico"),
    ):
        os.makedirs(os.path.dirname(path), exist_ok=True)
        frames[-1].save(path, format="ICO",
                        sizes=[(s, s) for s in ICO_SIZES])
        note(path, "/".join(str(s) for s in ICO_SIZES))

    # 4. The MSIX tile source.
    #
    #    msix_config's logo_path used to be the .ico above, whose largest frame
    #    is 256x256. The packager scales that single image up to every tile it
    #    generates, and Square310x310Logo at scale-400 is 1240x1240 — a 4.8x
    #    blowup. Microsoft Store certification failed the package under policy
    #    10.1.1.11 On Device Tiles for exactly that: "not distorted, blurry, or
    #    low resolution".
    #
    #    1240 is the largest tile the packager asks for, so generating at that
    #    size means nothing downstream is ever enlarged. The artwork is 1254px
    #    square, so this is a downscale from the source, not an upscale.
    tile_path = os.path.join(ROOT, "desktop_app", "windows", "runner",
                             "resources", "app_tile.png")
    os.makedirs(os.path.dirname(tile_path), exist_ok=True)
    on_ground(1240, inset=0.16, radius_fraction=0.22).save(tile_path)
    note(tile_path, "1240x1240 MSIX tile source")

    # 5. Store display images. Optional — the Store falls back to the tiles in
    #    the package — but those used to be resized from a 256px .ico, so a
    #    300x300 would be upscaled. These come straight from the 1254px artwork.
    listing = os.path.join(ROOT, "desktop_app", "installer", "store-images")
    os.makedirs(listing, exist_ok=True)
    for size in (300, 150, 71):
        path = os.path.join(listing, f"store-{size}x{size}.png")
        # No transparency: the Store composites these on its own backgrounds.
        tile = Image.new("RGBA", (size, size), GROUND)
        tile.alpha_composite(on_ground(size, inset=0.16, radius_fraction=0.22))
        tile.convert("RGB").save(path)
        note(path, f"{size}x{size} Store display")

    # 6. Store hero art, 16:9, for the top of the listing. Microsoft's rule for
    #    this slot is that it must not carry the product's title, so it is the
    #    mark alone on the obsidian ground — which is what the brand is anyway.
    hero = Image.new("RGB", (3840, 2160), GROUND[:3])
    mark = transparent(int(2160 * 0.34))
    hero.paste(
        mark,
        ((hero.width - mark.width) // 2, (hero.height - mark.height) // 2),
        mark,
    )
    path = os.path.join(ROOT, "desktop_app", "installer", "store-images",
                        "store-hero-3840x2160.png")
    hero.save(path)
    note(path, "3840x2160 16:9 hero, no title text")

    # 7. The mark itself, for both apps to show on screen.
    for app in ("mobile", "desktop_app"):
        target = os.path.join(ROOT, app, "assets", "brand")
        os.makedirs(target, exist_ok=True)
        path = os.path.join(target, "kravinn-k.png")
        transparent(1024).save(path)
        note(path, "1024 tall, transparent")

    for line in written:
        print("  " + line)


if __name__ == "__main__":
    main()
