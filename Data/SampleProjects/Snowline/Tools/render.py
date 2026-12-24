#!/usr/bin/env python3
"""render.py [--check] ui/<Name>...: a screen ui/<Name>.xml (the engine GUI's), with {{Asset}}
placeholders -> Snowline's copy of <Name>.xml (under Sources/, in its group's folder), with the asset
ids. A placeholder whose asset does not exist yet is a nil id under --check (nothing written).
--stage <dir> writes there instead of Sources/ (a screen, which asset_import then copies in). The
scripts are code under Code/Scripts/, edited there; they name assets by their ids.

A placeholder is the asset's name, prefixed by its kind where names are shared (a course's scene, its
thumbnail and its terrain textures; the Finish screen and the Finish prefab): {{Scene:Meadow}},
{{GUI:Finish}}, {{Texture:Meadow}}, {{Prefab:GemSparkle}}; a sound is its bare name, {{Pop}}."""
import os, re, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from snowgen import mcp, assets, NIL
HERE = os.path.dirname(os.path.abspath(__file__))
SOURCES = os.path.join(os.path.dirname(HERE), "Sources")
def project_file(root, file_name):
    """The project's copy of `file_name` under `root`, in its group's folder; `root` itself for one
    not imported yet."""
    found = [os.path.join(d, file_name) for d, _, files in os.walk(root) if file_name in files]
    return found[0] if found else os.path.join(root, file_name)
check = "--check" in sys.argv
# --stage <dir>: written there instead of Sources/ (a screen, which asset_import then copies in).
args = sys.argv[1:]
stage = args[args.index("--stage") + 1] if "--stage" in args else None
names = [a for i, a in enumerate(args) if a not in ("--check", "--stage")
         and not (i > 0 and args[i - 1] == "--stage")]
# By name; a prefab sharing a script's name is written {{Prefab:Name}}, and an animation clip
# {{Clip:Name}} (a clip sharing another asset's name).
PREFIX = {"PrefabDocument": "Prefab:", "AnimationClipAsset": "Clip:", "SceneDocument": "Scene:",
          "GuiDocumentAsset": "GUI:", "TextureAsset": "Texture:"}
ids, ambiguous = {}, set()
for a in assets():
    key = PREFIX.get(a["type"], "") + a["name"]
    if key in ids:
        ambiguous.add(key)  # several assets answer to it: a screen must not name it (several models'
                            # Walk clips)
    ids[key] = a["guid"]


def resolve(match):
    key = match.group(1)
    if key in ambiguous:
        raise SystemExit("{{%s}} names more than one asset" % key)
    return ids.get(key, NIL) if check else ids[key]


for name in names:
    # A screen is named ui/<Name>: Finish is a screen and a prefab both.
    if name.startswith("ui/"):
        name = name[3:]
    file_name = name + ".xml"
    text = open(os.path.join(HERE, "ui", file_name)).read()
    text = re.sub(r"\{\{([^{}]+)\}\}", resolve, text)
    if not check:
        open(os.path.join(stage, file_name) if stage else project_file(SOURCES, file_name), "w").write(text)
    print(name, "written" if not check else "resolved")
