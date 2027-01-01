#!/usr/bin/env python3
"""Builds the app icons people can pick in Loam, and the previews the picker shows.

Every icon starts from AppIcon.icon, so the arc keeps its place and size; only the colors change.
AppIcon-Dev and AppIcon-RC (the blueprints) come from blueprint.py. Export the three build
icons for Messages as well. Its asset catalog requires opaque square and landscape PNGs.

Run from the repository root, on a Mac with Xcode: python3 Design/brand/app-icons.py
"""

import copy
import json
import shutil
import subprocess
import tempfile
from pathlib import Path

from PIL import Image

RESOURCES = Path("Loam/Resources")
PREVIEWS = RESOURCES / "Assets.xcassets/AppIcons"
ICTOOL = "Applications/Icon Composer.app/Contents/Executables/ictool"
# 80 pt, the size the picker draws an icon, at 3x.
PREVIEW_SIZE = 240

INK, CREAM = "#241D1F", "#FFF9EF"
CORAL, LIME, FOREST, PINK, PLUM = "#FF673D", "#DAF582", "#123E39", "#F7D8EC", "#401E4A"

# Background and dots, in light and then in dark mode.
COLORS = {
    "AppIcon-Coral": ((CORAL, CREAM), ("#2E1610", CORAL)),
    "AppIcon-Graphite": ((INK, CREAM), (INK, CREAM)),
    "AppIcon-Lime": ((LIME, "#152D23"), ("#152D23", LIME)),
    "AppIcon-Pink": ((PINK, PLUM), ("#2A1331", PINK)),
    "AppIcon-Forest": ((FOREST, CREAM), ("#0A2623", CREAM)),
    # A pair of background colors is a gradient, from top to bottom.
    "AppIcon-Sky": ((("#DCE9FF", "#A3C2FA"), "#2F7DF6"), (("#27427F", "#0F1D40"), "#DCE8FF")),
    # None keeps the colors drawn in the SVG.
    "AppIcon-Confetti": ((INK, None), ("#151113", None)),
}

# The glass edge darkens only the sides of a dot, so mid-tone dots on a light background look squashed.
WITHOUT_GLASS = {"AppIcon-Sky"}

# The brand colors around the arc, for the outer dots and then the inner ones.
CONFETTI = [CORAL, "#FFC24B", LIME, "#7FB557", "#5986E8", "#B58AE0", "#E68AAA"] + [
    "#FFC24B", LIME, "#5986E8", "#E68AAA", CORAL
]


def srgb(color):
    channels = [int(color[i : i + 2], 16) / 255 for i in (1, 3, 5)]
    return "srgb:" + ",".join(f"{c:.6f}" for c in channels) + ",1.000000"


def fill(color):
    if isinstance(color, str):
        return {"solid": srgb(color)}
    orientation = {"start": {"x": 0.5, "y": 0}, "stop": {"x": 0.5, "y": 1}}
    return {"linear-gradient": [srgb(c) for c in color], "orientation": orientation}


def recolor(entries, light, dark):
    """Replaces the light and dark fills, keeping Tinted; watchOS follows light."""
    result = []
    for entry in copy.deepcopy(entries):
        if entry.get("appearance") != "tinted":
            color = dark if entry.get("appearance") == "dark" else light
            if color is None:
                continue
            entry["value"] = fill(color)
        result.append(entry)
    return result


def build(name, light, dark):
    base = RESOURCES / "AppIcon.icon"
    target = RESOURCES / f"{name}.icon"
    (target / "Assets").mkdir(parents=True, exist_ok=True)
    document = json.loads((base / "icon.json").read_text())
    layer = document["groups"][0]["layers"][0]
    document["fill-specializations"] = recolor(document["fill-specializations"], light[0], dark[0])
    layer["fill-specializations"] = recolor(layer["fill-specializations"], light[1], dark[1])
    if name in WITHOUT_GLASS:
        layer["glass"] = False
    (target / "icon.json").write_text(json.dumps(document, indent=2) + "\n")

    svg = (base / "Assets/final.svg").read_text()
    if light[1] is None:
        for color in CONFETTI:
            svg = svg.replace(f'fill="{INK}"', f'fill="{color}" ', 1)
    (target / "Assets/final.svg").write_text(svg)


def messages_icons(name, rendered):
    folder = Path("LoamMessages/Assets.xcassets") / f"{name}.stickersiconset"
    if not folder.exists():
        return
    # Icon Composer masks the corners for iOS. Restore the original background at the
    # edges so Messages can apply its own mask. Crop the landscape versions without
    # stretching the circular dots.
    blueprint = RESOURCES / f"{name}.icon/Assets/blueprint.png"
    canvas = Image.open(blueprint).convert("RGB") if blueprint.exists() else Image.new("RGB", rendered.size, CREAM)
    canvas.paste(rendered, mask=rendered.getchannel("A"))
    entries = json.loads((folder / "Contents.json").read_text())["images"]
    for filename in sorted({entry["filename"] for entry in entries}):
        width, height = map(int, Path(filename).stem.split("x"))
        inset = (canvas.height - canvas.width * height / width) / 2
        box = (0, inset, canvas.width, canvas.height - inset)
        canvas.resize((width, height), Image.Resampling.LANCZOS, box=box).save(folder / filename, optimize=True)


def preview(name, work):
    folder = PREVIEWS / f"{name}-Preview.imageset"
    shutil.rmtree(folder, ignore_errors=True)
    folder.mkdir(parents=True)
    developer = subprocess.run(["xcode-select", "-p"], check=True, capture_output=True, text=True).stdout.strip()
    images = []
    for rendition, file in (("Default", "light.png"), ("Dark", "dark.png")):
        full = work / f"{name}-{file}"
        subprocess.run(
            [str(Path(developer).parent / ICTOOL), str(RESOURCES / f"{name}.icon"), "--export-image",
             "--output-file", str(full), "--platform", "iOS", "--rendition", rendition,
             "--width", "1024", "--height", "1024", "--scale", "1"],
            check=True, capture_output=True,
        )
        rendered = Image.open(full).convert("RGBA")
        if rendition == "Default":
            messages_icons(name, rendered)
        rendered.resize((PREVIEW_SIZE,) * 2, Image.Resampling.LANCZOS).save(folder / file, optimize=True)
        image = {"idiom": "universal", "filename": file, "scale": "3x"}
        if rendition == "Dark":
            image["appearances"] = [{"appearance": "luminosity", "value": "dark"}]
        images.append(image)
    contents = {"images": images, "info": {"author": "xcode", "version": 1}}
    (folder / "Contents.json").write_text(json.dumps(contents, indent=2) + "\n")


if __name__ == "__main__":
    for icon, (light, dark) in COLORS.items():
        build(icon, light, dark)
    PREVIEWS.mkdir(parents=True, exist_ok=True)
    (PREVIEWS / "Contents.json").write_text(json.dumps({"info": {"author": "xcode", "version": 1}}, indent=2) + "\n")
    with tempfile.TemporaryDirectory() as work:
        for icon in ["AppIcon", "AppIcon-Dev", "AppIcon-RC", *COLORS]:
            preview(icon, Path(work))
            print(icon)
