"""Draws the app icons from the mark. Run: uv run --no-project --with resvg-py --with pillow scripts/icon.py"""
import io, json, pathlib
import resvg_py
from PIL import Image

ROOT = pathlib.Path(__file__).parent.parent
MARK = (ROOT / "Shared/Assets.xcassets/Mark.imageset/mark.svg").read_text().split(">", 1)[1].rsplit("</svg>", 1)[0]


def draw(body: str, size: int) -> Image.Image:
	picture = resvg_py.svg_to_bytes(svg_string=f'<svg xmlns="http://www.w3.org/2000/svg" width="{size}" height="{size}" viewBox="0 0 64 64">{body}</svg>')
	return Image.open(io.BytesIO(bytes(picture)))


def write(folder: pathlib.Path, images: list) -> None:
	(folder / "Contents.json").write_text(json.dumps({"images": images, "info": {"author": "xcode", "version": 1}}, indent=2) + "\n")


# iPhone: the whole square; iOS gives it its corners.
iphone = ROOT / "App/Assets.xcassets/AppIcon.appiconset"
images = []
for look, background in ((None, "#fbf8f5"), ("dark", "#0e0b11"), ("tinted", "#000000")):
	name = f"{look or 'light'}.png"
	mark = MARK.replace("url(#d)", "#ffffff") if look == "tinted" else MARK
	body = f'<rect width="64" height="64" fill="{background}"/><g transform="translate(32 32) scale(.86) translate(-32 -32)">{mark}</g>'
	image = {"filename": name, "idiom": "universal", "platform": "ios", "size": "1024x1024"}
	images.append({**image, "appearances": [{"appearance": "luminosity", "value": look}]} if look else image)
	# The App Store takes no icon with an alpha channel.
	draw(body, 1024).convert("RGB").save(iphone / name, optimize=True)
write(iphone, images)

# Mac: the rounded square of the macOS grid, 824 of 1024 points, with its shadow.
mac = ROOT / "Mac/Assets.xcassets/AppIcon.appiconset"
mac.mkdir(parents=True, exist_ok=True)
inset, side, corner = 100 / 16, 824 / 16, 185.4 / 16
body = (
	'<defs><filter id="s" x="-20%" y="-20%" width="140%" height="140%"><feDropShadow dx="0" dy=".6" stdDeviation=".7" flood-opacity=".3"/></filter></defs>'
	f'<rect x="{inset}" y="{inset}" width="{side}" height="{side}" rx="{corner}" fill="#0e0b11" filter="url(#s)"/>'
	f'<g transform="translate(32 32) scale(.72) translate(-32 -32)">{MARK}</g>'
)
images = []
for points in (16, 32, 128, 256, 512):
	for scale in (1, 2):
		name = f"icon-{points}@{scale}x.png"
		draw(body, points * scale).save(mac / name, optimize=True)
		images.append({"filename": name, "idiom": "mac", "scale": f"{scale}x", "size": f"{points}x{points}"})
write(mac, images)
