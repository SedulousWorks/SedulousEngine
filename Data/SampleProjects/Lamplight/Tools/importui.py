#!/usr/bin/env python3
"""importui.py [name ...]: the game's screens on the engine GUI and the guards' meter (ui/*.xml
and its sheet ui/LamplightSheet.css, group UI, each checked with gui_validate first) imported through
the editor's MCP, the sheet made the project's GUI sheet, the game script (Code/Scripts/Lamplight.as)
made the project's run behavior, then cooked. With names, only those (Hud, ...). A re-run re-imports
over the same assets, keeping their ids. An asset is named by its file, so a sheet and a document may
not share a name. The scripts are code under Code/, edited there.
"""
import os, sys
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from scenegen import code, mcp


only = set(sys.argv[1:])
sheets = []
for folder, ext, group in (("ui", ".xml", "UI"), ("ui", ".css", "UI")):
    if not os.path.isdir(os.path.join(HERE, folder)):
        continue
    for f in sorted(os.listdir(os.path.join(HERE, folder))):
        name, e = os.path.splitext(f)
        if e != ext or (only and name not in only):
            continue
        source = os.path.join(HERE, folder, f)
        # Checked as its cook will check it: a problem stops the import.
        check = mcp("gui_validate", {"source": open(source).read(), "kind": "document" if ext == ".xml" else "sheet"})
        if not check["valid"] or check["diagnostics"]:
            sys.exit("%s: %s" % (f, check["diagnostics"]))
        r = mcp("asset_import", {"source": source, "group": group})
        print(group + "/" + name, r["guid"])
        if ext == ".css":
            sheets.append(r["guid"])
language, key = code("Lamplight")
mcp("project_settings_set", {"runBehaviorLanguage": language, "runBehaviorClass": key})  # the game's run behavior
if sheets:
    mcp("project_settings_set", {"guiStyleSheetIds": sheets}) # the game's look, over the GUI's theme
print(mcp("asset_cook", {}))
