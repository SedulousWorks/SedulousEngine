# Assets

How content flows through a project: **source assets** are authored or imported into the
project's source database, the **cook** compiles them into runtime products in the cooked
database, and the running game loads products by guid.

## Identity

Every asset has a **guid**, its stable identity. Names and groups are organisational and
safe to change; references, from other assets, scenes and project settings, bind by guid,
so a rename or a move never breaks one. Deleting is the dangerous operation: query first
(see below).

## The workflow

1. **Import**: a source file (texture, model, audio, script, ...) is copied under the
   project's `Sources/` directory and a typed asset envelope is created in the source
   database. MCP: `asset_import`, routed by file extension, with `importer` to choose when
   several claim it.
2. **Cook**: the incremental cook compares each buildable asset's recipe (source bytes,
   settings, dependency recipes, cook logic version) against its last build and rebuilds
   only what changed, in dependency order. MCP: `asset_cook`; `project_health` reports the
   dirty count without building.
3. **Reference**: components and other assets hold guid references; the runtime resolves
   them against cooked products.

Scenes and prefabs are NOT cooked: they are XML text sources staged directly (see
Scenes.md). A prefab is still a resource: the editor, and a game run from its project
folder, load prefabs from the sources beneath the cooked products, so a spawn reads a
loaded prefab rather than its file, and a reference to a prefab binds like any other.

Game GUI sources link like scripts: `.xml` documents, `.css` sheets and `.svg` vector images
import as assets whose text stays in `Sources/`. A document or sheet names images, vector
images, fonts, sheets and documents by asset guid (`{guid}`), each a dependency of its cook.

A sprite sheet's property list (`.plist`, frame formats 0 to 3, as sprite sheet tools write it)
imports as a Sprite Atlas, and the texture it names (beside it) as a texture set up for sprites,
named for the texture with `_sheet` after. The atlas holds the sheet in the engine's own format:
its frames, the sheet's size, its texture, its pixels per unit and its clips, and the cook reads the
atlas alone. A re-imported sheet replaces the frames and keeps the clips, the scale and the guids.
A particle system's `.plist` is refused, and so is a frame whose name is empty or holds a line
break. An atlas saved before atlases held their frames still cooks, reading them from its
`.plist`.

## Inspecting

- `asset_list` and `asset_info`: what exists (guid, name, type, group), in either database.
- `asset_uses`: REVERSE dependencies, every direct user of an asset with the edge kind. Call
  it before deleting anything (renames and moves are guid safe, but knowing the users still
  tells you the blast radius).
- `project_health`: one call for dangling references, sources that no longer load, the
  dirty count, orphaned products and last cook failures.

## Gotchas

- An asset that imports fine can still fail to cook (a missing companion file, say); cook
  failures are per asset and reported in the cook stats and by `project_health`.
- References to a deleted asset do not fail at delete time; they surface later as dangling
  refs. Make `asset_uses` (before) and `project_health` (after) the habit.
