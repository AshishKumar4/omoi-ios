"""Draws the app icon from the mark. Run: uv run --no-project --with resvg-py --with pillow scripts/icon.py"""
import io, json, pathlib
import resvg_py
from PIL import Image

ROOT = pathlib.Path(__file__).parent.parent / "App/Assets.xcassets"
MARK = (ROOT / "Mark.imageset/mark.svg").read_text().split(">", 1)[1].rsplit("</svg>", 1)[0]

images = []
for look, background in ((None, "#fbf8f5"), ("dark", "#0e0b11"), ("tinted", "#000000")):
	name = f"{look or 'light'}.png"
	mark = MARK.replace("url(#d)", "#ffffff") if look == "tinted" else MARK
	body = f'<rect width="64" height="64" fill="{background}"/><g transform="translate(32 32) scale(.86) translate(-32 -32)">{mark}</g>'
	image = {"filename": name, "idiom": "universal", "platform": "ios", "size": "1024x1024"}
	images.append({**image, "appearances": [{"appearance": "luminosity", "value": look}]} if look else image)
	# The App Store takes no icon with an alpha channel.
	picture = resvg_py.svg_to_bytes(svg_string=f'<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 64 64">{body}</svg>')
	Image.open(io.BytesIO(bytes(picture))).convert("RGB").save(ROOT / "AppIcon.appiconset" / name, optimize=True)
(ROOT / "AppIcon.appiconset/Contents.json").write_text(json.dumps({"images": images, "info": {"author": "xcode", "version": 1}}, indent=2) + "\n")
