"""Draws the app icon and the mark from the design. Run: uv run --no-project --with resvg-py --with pillow scripts/icon.py"""
import io, json, pathlib
import resvg_py
from PIL import Image

ROOT = pathlib.Path(__file__).parent.parent / "App/Assets.xcassets"
PATH = "M10 14h44v9H43v33h-9V23h-9v22h-9V23H10z"
# oklch(.7 .24 340), oklch(.62 .21 295) and oklch(.81 .14 200) of the design
STOPS = zip((0, 0.5, 1), ("#f84fcc", "#9362f4", "#00dbe4"))
GRADIENT = '<defs><linearGradient id="g" x1="0" y1="0" x2="1" y2="1">%s</linearGradient></defs>' % "".join(
	f'<stop offset="{offset}" stop-color="{color}"/>' for offset, color in STOPS
)
INFO = {"author": "xcode", "version": 1}


def write(folder, contents):
	(ROOT / folder).mkdir(parents=True, exist_ok=True)
	(ROOT / folder / "Contents.json").write_text(json.dumps({**contents, "info": INFO}, indent=2) + "\n")


def svg(size, body):
	return f'<svg xmlns="http://www.w3.org/2000/svg" width="{size}" height="{size}" viewBox="0 0 64 64">{GRADIENT}{body}</svg>'


images = []
for look, background, fill in ((None, "#ffffff", "url(#g)"), ("dark", "#0a0a0b", "url(#g)"), ("tinted", "#000000", "#ffffff")):
	name = f"{look or 'light'}.png"
	body = f'<rect width="64" height="64" fill="{background}"/><g transform="translate(32 32) scale(.66) translate(-32 -35)"><path fill="{fill}" d="{PATH}"/></g>'
	image = {"filename": name, "idiom": "universal", "platform": "ios", "size": "1024x1024"}
	images.append({**image, "appearances": [{"appearance": "luminosity", "value": look}]} if look else image)
	(ROOT / "AppIcon.appiconset").mkdir(parents=True, exist_ok=True)
	# The App Store takes no icon with an alpha channel.
	picture = Image.open(io.BytesIO(bytes(resvg_py.svg_to_bytes(svg_string=svg(1024, body)))))
	picture.convert("RGB").save(ROOT / "AppIcon.appiconset" / name, optimize=True)
write(".", {})
write("AppIcon.appiconset", {"images": images})
write("Mark.imageset", {"images": [{"filename": "mark.svg", "idiom": "universal"}], "properties": {"preserves-vector-representation": True}})
(ROOT / "Mark.imageset/mark.svg").write_text(svg(64, f'<path fill="url(#g)" d="{PATH}"/>') + "\n")
