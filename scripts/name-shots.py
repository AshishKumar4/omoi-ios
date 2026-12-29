"""Gives the pictures of a test run their names: xcresulttool exports them under random ones."""
import json, pathlib, re, shutil, sys

folder = pathlib.Path(sys.argv[1])
shots = [a for test in json.loads((folder / "manifest.json").read_text()) for a in test["attachments"]]
for shot in shots:
	file = folder / shot["exportedFileName"]
	name = re.sub(r"_\d+_[0-9A-F-]{36}(?=\.)", "", shot["suggestedHumanReadableName"])
	if file.suffix == ".png" or name.startswith("tree"):
		shutil.move(file, folder / name)
for rest in folder.iterdir():
	if rest.suffix != ".png" and not rest.name.startswith("tree"):
		shutil.rmtree(rest) if rest.is_dir() else rest.unlink()
print(*sorted(file.name for file in folder.iterdir()), sep="\n")
