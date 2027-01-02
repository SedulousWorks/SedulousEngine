# Working through the MCP server

The engine's MCP server (`engine-mcp`, the `Sedulous.Tools.Mcp` binary) is the headless
authoring surface: newline delimited JSON-RPC over stdio, the full project, asset, scene
and script workflow with the editor closed. This is the operating manual for any agent
connected to it. It is itself served as `docs://McpGuide.md`, so you can re-read it over
the wire.

## Two hosts, one surface

The headless host above is `Sedulous.Tools.Mcp`. The EDITOR serves the same engine tools over
HTTP (`engine-editor-mcp`) for the project it has open (the live one, one content database,
one writer), so an agent can work on what the user is looking at. Tell them apart by
`host_info.serverName` and `host_info.host.kind`.

The editor serves the project manager too, when MCP is on (Preferences, or `--mcp`) and no project
is open: `host_info.host` says `projectOpen: false` and `screen: "projectManager"` (`"editor"`
once a project is open). There the project's tools refuse with "no project is open" (the asset,
scene, page_open and PIE tools among them), the lists answer empty (`page_list`, `pie_list`), and
the editor's own work as they do in a project: `log_read`, `editor_screenshot`, `editor_find`,
`editor_click` and the other hands on the manager's screen and dialogs, `action_list`, the
profiler. Opening a project restarts the host over it, and closing one restarts it over the
manager, on the same port with the same token: reconnect after either. To look at the Samples tab
before a release carries samples: `python3 Code/Tools/pack-samples.py <folder>`, then
`Sedulous.Tools.Editor --mcp --release-files <folder>` (it opens on the Samples tab), then
`editor_screenshot` and `editor_click`. What differs: the stdio host has
`project_create` and `project_open` (the editor's project is the editor's), and the editor's
long tools (a cook) keep the call open until the editor's own background service finishes:
give the client a generous timeout rather than polling. The editor adds the page tools
(`page_list`, `page_open`, `page_reload`, `page_close`), `code_open` (opens a code asset by
`guid`, or a file by `path` in the project's Code folder, at a `line` and `column`, where the user's
Code Editor preference says: VS Code or another outside editor, or the built-in code page; with
neither, the Code folder; `page_open` always shows the built-in page), the layout tools (`layout_get`, the
dock's tree: a split is `{split, children, weights}` with any number of children, each weight its
child's share, and a stack is `{tabs, active}`, every panel by id: a page's asset guid, a Game
tab's PIE id, `welcome` for Project, `assets`, `console`, `mcp`, `profiler`, with the `floating` and
`hidden` panels listed apart; `panel_dock`, which moves a panel beside another, into its tabs,
along the window's edge or floating, as dragging its tab does, `share` setting its part of the
room it splits), the whole-window capture
(`editor_screenshot`), the editor's own UI used as a user would (`editor_find`, `editor_click`,
`editor_hover`, `editor_scroll`, `editor_type`, `editor_key`, `editor_drop`; see below), the action bridge (`action_list`,
`action_state`, `action_execute`: everything a user can do by menu, chord, toolbar or context
menu, over the active page, executed unattended; a disabled action may say why as
`disabledReason`, in its state and in a refused execute; a dialog an action would open is closed as
cancelled and named under `suppressedDialogs`, so the action most likely did nothing: use a
dedicated tool or ask the user) and the scene page's live tools
(`selection_get`, `selection_set`, `simulate_start`, `simulate_stop`, `entity_inspect`, `sequence_preview`,
`component_set`, `viewport_camera_get`, `viewport_camera_set`, `viewport_frame`, `viewport_screenshot`,
`viewport_run`, each addressed by the page's asset guid, and `navigation_bake` on a project that
enables the navigation plugin). `viewport_camera_get` and `viewport_camera_set` read and
move the viewport's editor camera in degrees (a position, a yaw and pitch, or a `lookAt` point),
and switch it to `orthographic` (an `orthoHeight` zooms it about its focus; the height follows
the zoom in either projection); editor state only, no undo step. `viewport_frame` frames entities (by name, path or guid;
default the selection), each with everything under it, as the user's F does: the camera stands
back along its view until they fit and orbits about them, at once, so a screenshot after shows
it. `viewport_screenshot` writes what the viewport renders to a
PNG and returns its path and size: the scene with the grid, the markers and the selection's
gizmo, not the HUD over the view (its chips, the stats, the view gizmo, the tool's status) or
the panels docked over the viewport. It brings the page to front first, since a
hidden viewport never renders. Move the camera, shoot, read the file. `viewport_run` plays a
device-level input timeline (pie_run's entries: keys, mouse moves in the viewport's render
pixels, buttons, the wheel) into a scene page's viewport for a `duration`, as a user's hands over
it: pick a brush first (`action_execute scene.tool.<id>`) and a drag paints, Shift + wheel sizes
it, a click selects and the gizmo drags; its `screenshots` are written as their times come, and
what it edits is the page's, undone as the user's edits are, saved by nobody. `editor_screenshot`
writes the whole editor window as the user sees it (panels, pages, menus, dialogs, toasts) the
same way, `window: "all"` adding each floating window beside it, for checking the editor's own
UI rather than a scene (the user's View > Screenshot Editor, F12, writes the same under
`<user-data>/screenshots`). `profiler_capture` profiles the editor's next few seconds, PIE
included (see **Performance** below). `entity_inspect` is the inspector's
view of one entity: hierarchy, transform, every component's fields with asset references as
guids and enums by name, the primary selection by default. `component_set` writes one of those
fields through the page's undo path, one labelled step per call, the page dirty after and
nothing saved. `value` takes the shape `entity_inspect` shows: numbers, booleans, strings,
guids, vectors, colours, quaternions, an enum case by name or number, an asset guid (or null)
for a reference, an entity guid (or null) for an entity reference, and for a list an array of
those: the whole list, resized to the array, in one undo step (a mesh's `Materials` as
`[guid, null, guid]`). A list of objects (foot IK's `Legs`, aim IK's `Bones`) takes an array of
objects, each naming the fields it sets as `entity_inspect` shows them, the rest at defaults:
the list is replaced whole, in one undo step. It refuses while simulating, on a read-only field,
on a structure, on a list of strings, on a list or object inside an element, and on a wrong
shape, any element's included.
`navigation_bake` (the navigation plugin's, on a project that enables it) bakes a zone, as the inspector's Bake Navigation button does: the static
geometry inside the zone's box (static, non-trigger rigid bodies and terrain; render meshes are
not read, so a floor or an obstacle agents should respect needs a static body, and what moves
never bakes) into the zone's Navigation Zone asset, which must be assigned first. The scene
itself is unchanged; cook for the game to see the navmesh. A `scene_write`, `prefab_write` or `asset_data_write` over an asset the user has open reaches
its page at once: a clean page reloads in place, a page with unsaved edits keeps them and
warns the user. Ask before `page_reload` with `force`, which discards them (back to the page's
last save; when its file does not read, the call refuses and the changes stay). A `prefab_write`
(or an `asset_data_write` over a prefab) also reloads the loaded prefab, so the next spawn of a
running game (Simulate or Play) is the written one; what was spawned before keeps its content.

The user sees what you do: the editor's MCP panel (View > MCP, or the status bar's MCP item, which
names a call while it runs) lists every tools/call with its arguments, its answer, how long it took
and whether its tool changes authored data (by its annotations), a call refused before its tool ran
(an unknown tool, arguments the schema refuses) among them, and the user starts and stops the host
from it. A Stop there holds until the user starts it again, so a host that went away mid-session was most likely
stopped by the user: ask before anything else.

Play in editor (PIE) is the editor's too, and it is how gameplay is tested: `simulate_start`
previews ONE scene in its page (its scripts as the page's own run: their screens over the page's
viewport, their sound heard while it has the focus), while PIE runs the project as the player does (the default
scene, the run behavior, the input map). PIE is not one game: every Game tab runs its own
instance, addressed by its `pie` id (`game-page`, the primary; `game-page-1`, ... for each new
instance), default the primary. `pie_start` cooks, opens and runs the primary (or with
`newInstance` another tab, a host and a client say) and answers once the first frame has
rendered; `pie_state` reports whether it runs, its scene, `runTime` (seconds of frames since
the start, unscaled, so it keeps going while the game pauses its scene at time scale 0, as
behind a menu), the frames rendered
and the run behavior (`runBehavior`: `running`, or `faulted` with the reason);
`pie_list` shows every instance, the ones the user started too; `pie_stop` stops one (or
`all`), its tab staying open and the others running. `pie_screenshot` writes what an
instance's tab renders, the game through its own camera with its UI, as `viewport_screenshot`
does for a scene page: the pixels the tab drew, without the bars. A tab smaller than the game's
render resolution draws the game scaled down; the answer then adds `renderWidth`, `renderHeight`
and `scale`, the PNG is that scaled image (soft text in it is the scale, not the font), and
`pie_run`'s mouse positions, which are in render resolution pixels, are its pixels divided by
`scale`. With the tab's Phone toggle on, its screen is a phone held upright (720 x 1560, letterboxed
in the panel), and a game held to the other orientation (its project's, or a chosen export
preset's) is presented turned, as a phone shows it: the screenshot is portrait and the game
sideways in it, while `pie_run` still takes the game's own pixels. `pie_resolution` reads or sets
a tab's resolution dropdown and Phone toggle: an entry by its key (`project`, `export:<preset>`,
`preset:<name>`, `panel`), its label, or a size (`1280x720`); the choice is the dropdown's, kept
for the project, so every Game tab opens at it.
`pie_quality` reads or sets the quality level a tab plays at, its quality dropdown: `preset` (the
previewed export preset's own level, else the project's starting one) or one of the project's
levels by its guid or asset path. The choice lasts the session and applies at once; compare two
levels with a `pie_screenshot` at each.

A networked game is played with two tabs at once: `pie_start`, then `pie_start` with
`newInstance`, then `panel_dock {panel: "game-page-1", position: "right", relativeTo:
"game-page"}` so both show (a background tab renders nothing), host in one and join from the
other, each driven by its own `pie_run`. A narrow tab draws the game scaled down, so read each
screenshot's `scale` before clicking.

`pie_run` is the playtest: it plays a device-level input timeline into one running instance
for `duration` seconds of run time and answers what happened. The timeline takes keys by their
KeyCode names (`{"at": 0, "key": "D"}`, `{"at": 0.4, "key": "Space", "down": false}`), mouse
moves, buttons and the wheel (`{"at": 0, "mouseMove": [650, 253]}`, `{"at": 0.2, "mouseButton":
"Left"}`, in the game's render resolution pixels: a `pie_screenshot`'s, divided by its `scale`
when it reports one), gamepads (`{"at": 0, "gamepad": 0, "axis":
"LeftX", "value": 1}`) and text typed into the focused text field (`{"at": 1.2, "text": "Ann"}`,
after a click on the field: text input, as a keyboard types it, with no key pressed), and goes
through the project's input map as a player's would. While it
runs, that tab ignores the real mouse and keys, the other instances keep theirs, and whatever
it holds is let go at the end. In a game that locked the pointer (mouse look), the lock carries
into each run and back out, and a mouse move turns the view by the move between two positions:
move to a point, then by the turn you want from there. `probes` read entities (by guid, name or slash path) at field
paths (`worldPosition`, `position`, `rotation`, `scale`, `active`, or `<component>.<property>`
as `entity_inspect` names them, or `<BehaviorClass>.<field>` for a behaviour running on the
entity, private fields too, then `.x`/`.y`/`.z` or a key or an index) and the run behavior's
fields, private ones too (`{"runBehavior": "m_score"}`; an enum reads as its number), and the scene
behavior's (`{"sceneBehavior": "m_round"}`), sampled `every` N seconds (0.5 by default) or at
`sampleAt` times; each row is `{t, frame, values}`, the last one at the end, and an entity
gone by then reads null. `screenshots` writes the tab at those run times. `until` ends the
run early, on a death or a win: `{"entity": "Player", "field": "worldPosition.y", "op": "<",
"value": -10}`, or on a behavior's value (`{"sceneBehavior": "m_over", "op": "==", "value": true}`). `endedBy` says why it stopped: `duration`, `until`, `stopped` or `timeout`. A menu
is played the same way: `pie_screenshot`, find the button, click it with a timeline. The tools
check probes and names against the running game before the run starts, so a typo fails at
once. Runs are real frames at real frame rates: a time lands within a frame of where it was
asked, so compare with tolerances, and start from `pie_start` for a run you mean to repeat. One
`pie_run` per instance at a time (a second is refused while the first plays); instances run
side by side. Over HTTP each call is its own, even two identical ones from two agents: two
`newInstance` starts open two tabs (they come to front in turn, since a hidden tab renders no
first frame), two screenshots of one tab each get their file, two `asset_import`s or
`project_export`s run side by side, and a call whose connection closes ends there (an
unfinished `pie_run` lets go of the tab's input). `entity_inspect` with `pie` (and
an `entity` by guid, name or path) reads a running game's entity outside a run, each running
behaviour's properties under `live` beside what is authored.

## First moves in a session

1. `tools/list`: read the real surface before guessing; the descriptions carry the contract,
   and each tool's `annotations` say what it does to the project: `readOnlyHint` (changes
   nothing of it; a screenshot or a capture written outside it does not count), `destructiveHint` (overwrites what exists: the scene and prefab writes),
   `idempotentHint`.
2. `host_info`: the pid (kill a hung host by it) and the `buildStamp`. After rebuilding the
   engine, compare stamps: a stale host serves yesterday's engine.
3. `resources/list`: the curated `docs://` shipping docs (Scripting, Assets, Scenes,
   KnownIssues), the scene format reference this host generates from what it has
   registered when you read it, its build and the open project's enabled plugins
   (`docs://generated/SceneSchema.json` and `docs://generated/SceneExample.scene.xml`) and,
   once a project is open, every scene and prefab as `project://scene|prefab/<guid>`.

## The ground rules

- **Files are truth.** The tools read and write the project's files directly; no editor is
  involved. Do NOT run against a project an open editor is actively editing: two writers,
  one set of files.
- **Validate first writes.** `scene_write` and `prefab_write` refuse invalid content with the
  full report; a refusal is the tool working, never something to bypass. What they store is the
  scene exactly as the editor saves it (its layout and number formatting), however the XML was
  passed, so a generated file reads like a saved one and a later save in the editor changes
  only what changed. `name` (with `group`) makes a NEW asset: a name already taken in that group
  is refused and nothing is written, naming what holds it (another type's asset: pick another
  name; one of the tool's own type: pass its `guid` to overwrite it). A generator that runs again
  looks its asset up by name first and passes the guid it finds.
- **Paths stay where the user put them in reach.** A file path a tool takes (asset_import's
  `source`, project_export's `out`, a screenshot's `path` or `screenshotDir` in
  editor_screenshot, viewport_screenshot, viewport_run, pie_screenshot and pie_run,
  project_create's and project_open's `directory`, script_declarations' `directory`) must be
  inside the open project, the user-data folder, the temp folder, the engine's data root, or a
  folder the user allowed: for `Sedulous.Tools.Mcp`, the folder it was started in and each
  `--allow-path <dir>`; for the editor, the MCP settings' `allowedFolders` (in the editor's
  settings file) and, for one run, each `--mcp-allow-path <dir>` it was started with; and, in
  either host, the open project's `mcpFolders` (folders outside it its tools work in, relative to
  it: a game's sources beside it as `../Game`) that the user approved for that project. Listing a
  folder grants nothing: the editor asks the user once per project and folder and keeps the answer
  in their data (`<user-data>/mcp-folders.xml`), never in the project; `Sedulous.Tools.Mcp`, with
  no one to ask, reaches only folders approved there, and `project_open` reports them as
  `mcpFolders` and the rest as `mcpFoldersNotApproved`. Anything else is refused, naming the folders that are allowed; ask the user to
  allow a folder (a downloads folder to import from) rather than copying the file around it. A
  relative path is taken against the host's working directory. plugin_enable's `path` stays
  inside the project. The tools that take such paths outside the project say so with
  `openWorldHint`.
- **Read before destructive changes.** `asset_uses` before deleting anything;
  `project_health` after: dangling references surface later, not at delete time.
- **Arguments are checked by name.** An argument a tool does not declare is refused as a
  protocol error, -32602, naming the tool, the argument and the ones it takes
  (`pie_run: no argument 'timeline' (it takes: ...)`): a misspelt argument never silently
  does nothing. The same holds at every depth, the field named by its path
  (`pie_run: no field 'probes[0].field' (it takes: entity, fields, script, level)`); only a map of
  names the tool resolves itself (asset_import's `options`, a behaviour's `properties`) takes
  any key, and the tool refuses one it does not know. `tools/list` gives each tool's schema.
- **Check `known_issues` before re-diagnosing** an odd symptom; if it matches a recorded
  issue, report the match and use its workaround.

## Workflows

**Project**: `project_create` makes the project with the editor's starter content, as New
Project does: Roboto as a distance-field font set as the default UI font (what an exported
game's text draws with: the engine's built-in font is not in a dist), the default sky, and every
primitive (cube, sphere, plane, cylinder, cone and torus), with physics and its Jolt backend
enabled (the `physics` and `physics_jolt` plugins) and audio and its miniaudio backend (`audio` and
`audio_miniaudio`); `plugin_disable` takes them off a project with no physics or no sound. It enables
the script languages it writes: `languages` names them by plugin id, AngelScript (`angelscript`) by default and `[]` for
none (a game of native behaviors needs none). Then `project_open` then `project_info`, which also reports the
settings play reads, keyed by their names: the asset settings (`defaultSceneId`,
`defaultInputMapId`, `defaultUiFontId`, each {guid, path} or null), the run behavior
(`runBehaviorClass`, a behavior's name the project's code provides, in `runBehaviorLanguage`),
`uiFontIds`, the other fonts
the game UI loads beside the default, each a family a label picks with
`font-family="<family>"`, a title face say; `guiStyleSheetIds`, the engine GUI's `.css` sheets in
order over its built-in theme, each over those before it (its fonts are the UI's),
`guiReferenceWidth`/`guiReferenceHeight`, the size the game's screens (the screen GUI, outside
any scene) are written for, scaled with the window on its tighter axis as a canvas's reference
resolution is (0 for the window's own pixels), and
`guiLoadingDocumentId`, a `.xml` document the player's boot splash shows through the engine GUI
instead of the engine's own (its load progress the GUI's data value `bootProgress`, 0 to 1); the
display: `renderWidth`/`renderHeight`, the resolution the game draws at, 0 for its output's
size, `renderFit`, and the player's
`windowWidth`, `windowHeight`, `windowMode`, `windowResizable` and `presentMode` (`Vsync`, the
default, `Mailbox` or `Immediate`: whether it waits for the display); `orientation` (`Any`,
`Landscape` or `Portrait`: the shape the game is made for, presented turned a quarter on a
window of the other shape, a landscape game on a phone held upright); and
the quality: `qualityLevelIds`, the game's `Render Quality` levels in the order an options menu
lists them, and `defaultQualityId`, the one it starts at where no export preset picks another,
null for the list's last; and `mcpFolders`, the folders outside the project its MCP tools work
in (relative to it, `../Game`), each reached once the user approves it; an export leaves them out.
Beside them, `settingCategories` says how they group: the Project
Settings dialog's tabs in order (General, Startup, Audio, UI, Display, Quality), each with the
names of its settings.
`project_settings_set` changes them by the names `project_info` reports (a name that is no
setting is refused with the list): each asset setting must name an asset of its type, `""`
clears it; `runBehaviorClass` must be a behavior the project's code provides (`""` for none);
`uiFontIds`, `guiStyleSheetIds`, `qualityLevelIds` and `mcpFolders` take the whole list,
`defaultQualityId` must be one of the levels as the call leaves them, a choice takes one of its
values by name (`Borderless`, `IntegerScale`), and nothing changes when any of it is refused.
`plugin_list` reports the plugins the project enables, in order: each
entry's id, path (a project-local package, empty for the engine's), platforms (empty is every
platform its manifest supports) and its state in this host (`loaded`, `notEnabled` on this
platform, `refused`, `missing`, or `pending` when it was enabled after the project opened and loads
when it next opens, with the reason), plus `unsupportedPlatforms`, platforms the
entry names that its plugin does not support. `available` lists what the project could enable:
each package in its `Plugins` folder that no entry names and each plugin this host links that no
entry enables, with its name, version, parts and platforms; `offered` is false, with a `problem`,
for one that cannot be enabled (its manifest does not read or suit this engine, or its id is
taken). `plugin_enable` (`id`, optional `path` and
`platforms`) adds an entry or changes an enabled one's path and platforms, keeping its settings;
it refuses a platform the plugin's manifest does not support and a `path` whose package is
another plugin. A plugin with content (a `Content/` folder in its package) shows its records in the
group `Plugins/<id>`, linked in as soon as it is enabled; `plugin_enable` refuses one while the project
has a content group of its own named `Plugins`, which must be renamed first. `plugin_disable` removes
an entry and unlinks its content, and the project keeps its settings: a `plugin_enable` of it
later brings them back. A host enables the project's
plugins when it opens the project, so either takes effect there. `plugin_scaffold` (`parts`: any of
Engine, Pipeline, Tooling, Editor; default Engine) makes the game's own native code, a plugin package
at `Plugins/<Game>` enabled in the project, or adds to it the parts it lacks, as the editor's Add
Native Code does; it never overwrites code, and the editor's Project > Build Project builds it into
the project's own editor and player. A loaded plugin reports its
`settings`, and `plugin_settings_set` (`id`, `settings` by name, each as `project_settings_set`
takes its kind; a plugin's settings may also be numbers, checked against their range, and colours,
`[r, g, b]` or `[r, g, b, a]` with each channel 0 to 1) changes them, checked in full first, then saved. An entry whose plugin is not
loaded keeps its settings as written: no tool reads or changes them. A loaded plugin may serve
tools of its own: `tools/list` shows them while it is loaded (each host enables the open project's
plugins when it opens the project), and none takes a name the engine's tools hold. `project_health`
is
the one call soundness sweep (dangling refs, broken sources, cook state); a dirty count
alone is normal, clear it with `asset_cook`. It also lists `pluginIdClashes`, a guid a plugin's record
shares with the project's or another plugin's (`answering` is the record a reference reaches: the
project's own, else the plugin listed first), and `pluginReferences`, a plugin's asset referring to
one outside its plugin and the plugins it depends on.

**Assets**: `asset_import` (an OS file into Sources/ plus a typed asset) then `asset_cook`
(incremental; `force` for a full one). When several importers claim an extension, `.png`
say, the first is used and the result lists the others under `alsoClaimableBy`; re-import
with `importer` set to choose. `options` sets the importer's settings by label, as the import
window shows them: a flag true or false (`{"Generate collision": true}` gives an imported model's
prefab colliders and a static body), a number (a model's `"Scale": 0.01` for a file in
centimetres) or a choice by its value's name (`"Up axis": "Z"` turns a Z-up model upright). A
model also takes Textures, Materials, Animations, Generate prefab, Generate scene, Convex
collision, Generate LODs, Root motion. An unknown one is refused with the importer's list, and
the result lists every setting's value. An imported model gets its prefab, the `Prefab` asset beside its manifest, in both
hosts (and a scene with `Generate scene`). Its materials come in as authored: an FBX Phong or
Lambert material and a classic OBJ `.mtl` on the built-in Phong, a glTF material with
`KHR_materials_unlit` on Unlit, everything else (glTF, Blender's FBX, an `.mtl` with PBR keys) on
PBR; to draw one another way, `material_set_shader` after the
import. Glass (a glTF material's transmission, an FBX PBR shader's) comes in blended, as
see-through as it transmits (the engine does not refract); a classic FBX material is as
see-through as its TransparencyFactor. Its clips come in playing once and holding their last pose (a model file does not say); a clip
that loops (a walk, an idle) is set so in the import with `parts`, on its page (Looping) or with
`asset_data_write` (`isLooping` true). `parts` sets a part's own settings, as the import window's
part details show them, by the part's name in the file and the setting's label:
`{"parts": {"Walk": {"Loop": true}, "Attack": {"Root travel": false}}}` (a model's clips: Loop,
Root travel, Root height, Root turn). An unknown part or setting is refused with the list, a part
not named imports as it would, and the result lists each named part's settings. A re-import keeps
what was authored on each clip: its root motion, whether it loops, and its events.
Names: re-importing the same file replaces its asset (guid and references kept), so an
authoring script can run again as it is. A name held by an asset of ANOTHER type is refused (pass
`name`); one held by an asset of its type that a DIFFERENT file made (two `a.png`s from two
folders) is refused unless `onConflict` says `replace` (that asset takes this file, into its own
copy under Sources/, which keeps its name) or `keepBoth` (this one under the next free name,
"a.2"). A model claims its folder the same way. Under Sources/, a copy never overwrites another
file's: it takes the next free name ("a.2.png"); a copy two assets share (the very same bytes from
two folders) is overwritten for neither, so a `replace` over one of them copies in beside. Which
OS file each came from is kept in the project's ignored `.cache/imports.txt`.
A project's folders read as its asset groups do: a copy lands in its group's folder
(`Sources/<group>/`, `Code/<group>/` for code; a model's files, sidecars too, in its own group's),
and a new file from `asset_create` likewise. Moving an asset to another group or
renaming a group in the editor moves its file with it (a .gltf's sidecars with it); a file assets in
different groups share stays where it is. Opening an older project puts every file in its group's
folder once.
`asset_list` and `asset_info` inspect either database; a plugin's asset (under `Plugins/<id>`) says
its `plugin` and whether it is `readOnly` (an official plugin's in an editor distribution), and a
write, rename or delete of a read-only one is refused, saying so.
Assets that are authored rather than imported (input maps, materials, scenes, prefabs,
particle effects, animation graphs, physics, audio and UI assets, primitive meshes, script
classes) come from `asset_create`: `asset_creators` lists every creator with the `type` it
makes and the `defaultGroup` it lands in; pass `creator` by label (or `type` when one
creator makes it), optionally `name` and `group`. A name already taken in the target group
is refused rather than renamed, and a `name` follows the New dialog's rule (no
`/ \ : * ? " < > |`, no space at an end, no dot at the end). A script, shader or GUI document
whose name another group's asset already holds gets its own source file (`Menu.2.xml`), never
the other one's. A data asset's content (an input map's actions and bindings,
a material, a physics material, a sound cue) is edited through its envelope:
`asset_data_read` gives the XML, and `asset_data_write` takes the edited whole back, loading it
exactly as the engine would and refusing it, unchanged, when it does not load. Enum fields are
numbers there; `type_info` on the field's type names the cases. A sequence (a cutscene timeline,
type `SequenceAsset`) has tools of its own instead, since its envelope stores each track by its
kind's type: `sequence_read` gives its parts (the cast's names, filled when it plays), its
markers (a `hold` stops the playhead until the game resumes the play), and each track by index -
its `kind` and `kindName`, its `part`, a property track's `source`, `target` and `property`, its key
`channels` with their keys, its `sections`, and its reflected `fields` - with `kinds` listing every
registered kind. `sequence_edit` takes `edits`, a list applied in order and written once (a
refused edit refuses the whole call, naming which and why, and writes nothing): `length`,
`add_part` / `remove_part`, `add_track` (a `kind` by either name; `part` when the kind plays on
one; a property track's `source` - `component` (the default: a component of the part's entity),
`settings` (a scene's settings, played on no part), `material` (the part's mesh material) or one a
plugin registers - its `target` - `Transform` or a component's type name (`LightComponent`, not its
shown name `Light`; a name that is neither is refused), a settings id such as `environment`, or a
material slot such as `0` - and `property`, the field looked up as playback finds it: a name in
another case is corrected (the result's `corrected` says so), an unknown one refused with the
target's animatable fields, and the kind is the field's own. A material's property is named as the
material editor names it (`EmissiveColor`, an effect's `Wind.Strength`); it and a plugin's target
the tool cannot reach take `valueKind` Float, Float3, Color or Quat, which is otherwise refused
when it is not the field's), `remove_track`, `key` (`track`, `channel` by
name or index, `time`, a curve's `value`, and the key's `interpolation` - Constant, Linear or Cubic,
the default - and `tangent` - Auto, the default, Smooth, Flat for an ease in and out, or Broken -
which `sequence_read` shows on each key; on a rotation channel `value` as [x, y, z, w] or `degrees`
as {yaw, pitch, roll}, both shown on the read; and `fields`, the key's own fields by name, an
event's `Name` and `Value`) and `remove_key`, `section` (`track`, `start`, `length`,
and `fields` set by name: a clip's `Clip` guid, `Speed`, `BlendIn`...) and `remove_section`,
`marker` (`time`, `name`, `hold`) and `remove_marker`, and `set` (`track`, a `path` from the read's
`fields` such as `Keys.0.Name` or `Sections.1.Clip`, or `part`, and its `value`). Each edit's
result gives the index it made, so a later edit in the same list can name it. On the editor host,
`sequence_preview` shows a scene page's sequence panel posing the scene with a sequence at a
`time`, its `cast` mapping each part to one of the page's entities (by name, path or guid); then
`viewport_screenshot` sees it. The pose is the panel's preview: nothing is saved by it. A material's envelope holds its
shader's values in `uniformDefaults` and each effect group (Wind; see **Shaders**) apart, in
`effects`: the effect's `name`, its `flag`, its parameters' `propertyNames`, types, offsets and
sizes, and their `values` bytes. The editor host holds the call while a cook is running and
requests the cook itself afterwards; the headless host does not, so `asset_cook` next.
A sprite atlas (type `SpriteAtlasAsset`, `asset_import` of a sprite sheet's `.plist`, which brings
its texture in beside it) has tools of its own too, since its frames are too many for the property
page: `sprite_atlas_read` gives its `texture`, `pixelsPerUnit`, `sheetWidth` and `sheetHeight` (0
when not known), the atlas's `frames`
(name, rectangle, untrimmed size, trim `offset`, `rotated`; `framePrefix` narrows them) and its
`clips`. `sprite_atlas_edit` takes `clips`, each a `name` with its `frames` by name or a
`framePrefix` (every frame starting with it, ordered by the number its name ends in: `run_2` before
`run_10`), `secondsPerFrame`, `loop` and `events` ({`frame`, `name`}); a clip of an existing name
replaces it. `removeClips` names clips to remove and `pixelsPerUnit` sets the scale. A clip naming a
frame the sheet does not have refuses the call and nothing is written. A `SpriteComponent` draws a
frame by its `Atlas` and `Frame`, standing on its `Pivot`; a `SpriteAnimatorComponent` plays its
`Clip`, posting `spriteEvent` and `spriteFinished` to the entity.
The engine GUI's assets are linked text, as scripts are:
`asset_create` with `GUI Document` (`.xml` markup) or `GUI Style Sheet` (`.css`), or
`asset_import` of such a file, each validated by its cook (what the loader or parser dropped is a
warning, markup that does not build an error; `gui_validate` runs that check on text before it is
saved: loop on it while writing a screen, then edit the asset's linked source file and cook); they
reference images, vector images, fonts, sheets and documents by asset guid (`{guid}`), each a
dependency of the cook. A scene shows them with `gui.Canvas`, `gui.Billboard` and
`gui.WorldPanel`; the editor's page for each is its text beside a live preview.

**Scenes**: read `docs://generated/SceneSchema.json` once (or `component_schema` for one
component; a component an enabled plugin adds is there while the plugin is loaded), copy from `docs://generated/SceneExample.scene.xml`, read the target with
`scene_read` (or the `project://` resource), author the XML, loop on `scene_validate` (`xml`
or `guid`; `valid` with empty `warnings` means the engine will load it), then `scene_write`.
Prefabs mirror it with the single root rule. To PLACE a prefab (an imported model's is the
`Prefab` asset beside its manifest), add an element to the scene's `prefabInstances`, in the
format's `prefabInstanceRecord` (the schema's `format` section): the prefab's guid, the root's
parent and transform, a fresh `rootLive` guid, and empty `members`, `destroyed`,
`transformOverrides` and `componentOps`; the load spawns it and a save fills those in.
`scene_validate` counts them as `prefabInstances`, apart from `entityCount`, and warns about
one whose prefab is not in the project.

To build ON AN OPEN PAGE instead, live and undoable (the editor host): `entity_create`,
`entity_update` (name, parent, active, transform), `entity_delete`, `component_add`,
`component_remove`, `prefab_spawn`, `behavior_add` (its `class` the behavior's name: a script's path within `Code/` or a native
class's full name, with `language` when two languages have one of that name) and
`behavior_set` (a behavior's properties by name, typed by its cooked class), with `component_set`
for a component's fields. Each call is one undo step, the page dirty after and nothing saved; an
entity is named by guid, name or slash path; each answers the entity as `entity_inspect` shows it,
a Behavior component's `behaviors` (each its `language`, its `class` by name and the cooked `className`) included. The user watches the level take shape and can undo any step; `file.save`
(action_execute) keeps it. XML suits a whole level written at once, these tools an edit.

**A game's look (render profiles)**: a scene's `environment` and `postprocess` settings take
their values from the scene itself or from a shared profile, by their `source`: 0 (Scene) uses
the values stored in the scene, 1 (Profile) uses the `Environment Profile` or `Post Process
Profile` asset its `profile` names, and the scene's own values then do nothing. To give several
scenes one look, make the profile with `asset_create` (the creators of those names, under
`Profiles/`), set its values with `asset_data_read` / `asset_data_write` (its fields are the
block's, without `source` and `profile`), `asset_cook` it, and set each scene's block to `source`
1 and `profile` the profile's guid. A change to the look is then one profile edit and a cook. To
change one scene's look, edit the profile when every scene should follow, or set that scene back
to `source` 0 with its own values. In the editor, a profile opens on its own page with a preview,
and a scene's settings in profile mode show and edit the profile's values.

**What the look costs (quality levels)**: a `Render Quality` asset (`asset_create` with that
creator, under `Quality/`, edited with `asset_data_read` / `asset_data_write`) is one level a
game offers: its `label` (what an options menu shows), the scene pass's `msaaSamples` and its
`antialiasing`, and a tier (`Off`, `Low`, `Medium`, `High`) for `shadows`, `ambientOcclusion`,
`reflections`, `globalIllumination` and `bloom`, with `shadowDistanceMax` (metres, 0 caps
nothing) and `environmentResolution` (`Low` to `High`). The scene keeps deciding the look and
which effects it wants; a level is what that look costs on a platform. List the levels in the
project's `qualityLevelIds`, pick its `defaultQualityId`, and give a phone's or a handheld's
export preset its own `qualityLevelId`; the export carries them into the dist. The player starts
at the player's saved choice (a script's `RenderQuality.Set`, kept in the user's settings), else
the preset's level, else the project's default, else the list's last (the engine's own highest,
4x MSAA and no antialiasing, when the game lists none), and the Game tab plays at the project's.
A game's options menu lists the levels by their `label` through `RenderQuality.Count()` and
`RenderQuality.Label(index)`. A level's MSAA count and antialiasing are the scene pass's; an `Off` tier turns its
effect off whatever the scene asks, `shadowDistanceMax` shortens the scene's shadow reach, and no
tier turns an effect on. Which antialiasing runs is the level's alone: a scene's post settings
keep only how TAA and FXAA look (`taaBlendFactor`, `taaVarianceGamma`, `fxaaSubpixel`). `High` is
each effect's full cost, as before the levels; `Medium` and `Low` cost less: fewer AO samples, SSR
march steps, SSGI rays and bloom levels, smaller shadow maps, and at `Low` a smaller environment
(the sky's prefiltered lighting and the reflection probes). The shadow and environment sizes are
the game's level (the player's), not a Game tab's: those textures serve every view. In the
editor, a Render Quality asset's page draws its preview at the level as it is edited; a Game tab's
quality dropdown (`pie_quality`) and a scene viewport's Shading chip (Quality Level) draw at one of
the project's levels; the Export dialog's Quality level row is the preset's `qualityLevelId`. A project
saved before the levels opens with one, `Quality/Default`, at its old MSAA count.

**Colours**: every colour is written as it is meant to look, in sRGB, the value a colour picker
and a hex code show (0.5 is `#808080`): component colours, the environment's ambient and sky, a
material's `Color` properties, particle colours, debug draw. The renderer decodes them; never
pre-convert. Brightness above white is an intensity, not a component above 1: a light's
`intensity`, or the w of a material's `ColorHdr` (its emissive). In a material's
`uniformDefaults` a colour is four floats (rgba, or rgb and the intensity); an effect group's
values (Wind's Strength, Speed and Height) are floats in the group's own `values`, never in
`uniformDefaults`.

**Scripts**: `script_api` first, the LIVE bound API per backend; never trust memorised
signatures. A property is listed only when a script can use it: a type's own and its bases',
writable only where its setter is bound (an asset reference, a skeletal animation's `Clip`, reads
and writes as the Guid it holds). A member with `readOnly: true` (a network identity's
`Authority`, for one) reads and refuses assignment. `script_create` writes a starter file under `Code/` (`kind`: an entity, scene or run behavior;
`folder`: where within `Code/`, `Code/<folder>/<name>.<ext>`) and answers its `key`; edit the
returned source FILE, loop on `script_validate`, and attach it by the key (no cook is needed
first). A script is its file: there is no script asset, and none is imported (code goes into
`Code/`, which `project_info`'s `codeRoot` names, as files). For a language whose classes build
together into a project, the first script with no project file in its folder or one above also gets
one at the top of `Code/`, named for the project, answered as `projectFile`. Their `language` is one the host has a cook for; an unknown one is refused with
the list. A script whose language's plugin the project does not enable is counted under
`asset_cook`'s `skipped`, not `failed`: it is not broken, and the log names the plugin to enable.
A script file may declare several classes (data, helpers); the one it plays is
the one deriving from a kind (`class Coin : EntityBehavior`), of any name. A script with none is
a module of helpers, refused where a behavior is set; two that derive from a kind fail the cook,
naming them. `script_validate` returns the class it plays as `className`, and its `kind`.
`script_declarations {directory}` writes the bound API as each backend's
declarations file (`as.predefined`) for an external editor's completion; write it into the
project's folder, and again after an engine update.

**Native behaviors**: a run, scene or entity behavior written in native code is a class a project's
plugin builds in, marked `[NativeBehavior]` and deriving from `RunBehavior`, `SceneBehavior` or
`EntityBehavior`. `native_behavior_list` lists the ones this host has: each one's `className` (its
full name), `name`, `kind`, `properties` (the fields it marks `[BehaviorProperty]`, with their
types and defaults), `handlers` (its `On<Name>` methods, by the names scripts use: `onStart`), an
and an `error` when it would not cook. `asset_cook` cooks every one, with no asset to make; an
entity, a scene or the project names one by its `className` with language `native`, as it names a
script by its path (`script_validate` has nothing to check: the class is compiled code). A plugin's
classes are built into the editor, so a changed class needs the editor rebuilt.

**Shaders**: a custom shader is one `.hlsl` with a `properties` block declaring its materials'
parameters, in one of two kinds. A SURFACE shader (a `// surface: lit`, `// surface: unlit` or
`// surface: distortion` line) holds `void Surface(SurfaceInput input, inout SurfaceOutput surface)` and optionally
`void Vertex(inout VertexInput v)` (world space; its shadows, depth and picking follow); the
engine wraps it in its forward, depth and pick programs and every variant, so it writes no
variants lines. A distortion surface draws no colour: its `Surface()` sets `surface.distortion`,
how far to move the picture behind it in world units along its tangent and bitangent (times a
`float DistortionStrength` property when it declares one), and only a material with the
Distortion blend draws with it; a material and shader that disagree are refused when the material
loads. A LOW-LEVEL shader is the whole program, `VSMain` and `PSMain` with its own
variants lines and the forward contract (`forward_vs.hlsli`, `lighting.hlsli`,
`forward_ps.hlsli`). Declaring `MATERIAL_TABLE` in both stages' variants, with
`LOAD_MATERIAL(input.materialRow);` first in `PSMain`, lets meshes whose materials differ only by
their values draw together (the starter does; a surface shader always does). `asset_create` with `Lit Surface Shader`, `Unlit Surface Shader` or
`Low-Level Shader` writes a starter to Sources/ (in its group's folder, `Sources/Shaders/` by
default) and links it; edit that FILE, loop on
`shader_validate` (every program and variant, as the cook compiles them; each error with its
file, line and column, plus the parsed properties and the main program's variant flags), then
`asset_cook`. A property is a global name in the generated code: one the engine's shaders already
use (`Tint`) is an error at its line. A surface reads the camera and the clock through its input
and `Time()`, not the frame's constants. A material goes on a shader by `material_set_shader`
(the shader cooked first): laid out by the shader's properties and saved, the values whose name
and type fit kept; `pbr`, `unlit` or `phong` puts it back on a built-in (Phong: Blinn-Phong
lighting, for a model authored with Phong). Not by `asset_data_write` of its
`shaderId`, which leaves it in its old layout, warned about on every cook. Its result lists the
material's `properties` and its `effects`.

**Effects (wind)**: an effect is a vertex behaviour the engine provides, with parameters of its
own that every material on a shader opting into it carries as a GROUP, apart from the shader's
properties. Wind is the one effect today: its group has `Strength` (metres of sway at the top of
the mesh; above zero sways, 0 is off), `Speed` (radians per second) and `Height` (the local
height where the sway is full; roots at or below the mesh's origin stay put), and the shadow and
the picking sway with the mesh. A shader opts in by `WIND` in its vertex variants: the built-in
PBR, Phong and Unlit do, every surface shader does (the engine's programs declare it), and the
`Low-Level Shader` starter's `// variants(vertex):` line lists it; strike it there and the
shader's materials have no Wind group. `material_set_shader` gives the material the group of
every effect its new shader declares (the values kept when the old shader declared it too) and
drops the rest; its result's `effects` lists each group: `name` (`Wind`), `flag` (`WIND`) and
`properties` (`name`, `type`, `value`). The material page shows the group as a section of its
own ("Wind"). A shader on the engine's vertex stage (a surface shader, a low-level one including
`forward_vs.hlsli`) writes nothing for wind: that stage applies the sway. One that needs the
values reads them as `Wind.Strength`, `Wind.Speed` and `Wind.Height` in vertex code under
`#ifdef WIND` once `wind.hlsli` is included (`forward_vs.hlsli` includes it; a surface shader's
`Vertex()` and a pixel stage cannot), and they need no line in its `properties` block. Scripts
(`SetMaterialFloat`) and a per-entity material override address them the same way
(`Wind.Strength`; the old `WindStrength` property is gone). An override changes how an already
swaying material sways; whether it sways at all is the shared material's Strength.

**Saves (test states)**: play in editor keeps its own saves in the project's
`Editor/<Game>.saves/` folder, apart from a player's: the global store and the game's slots.
`save_list` lists them (each slot's `savedAt`, the slot saved last first, as `Saves.Slots` orders
them); `save_read` shows a store's values (`slot`, or none for the global store), each
`{key, kind, value}` with kind bool, int, float, text or floats; `save_write` sets them (`clear`,
`remove`, `values`), checked in full before anything is written, and saves the store with the
current time, so a slot it writes is Continue's; `save_delete` takes a slot, or `all` for a new
game. A game with player profiles (`Saves.SetPlayer`) keeps each player's slots in a folder of
their own: `save_list` names the `players` and lists one's slots given `player`, the other tools
take `player` beside `slot`, and `save_delete` with a `player` alone removes that player's slots.
To play a beat of a story, write the flags and the place the beat starts from (the dialogue's
flags are `flag.<name>` bools in the store the game hands the dialogue) and play. The writes are
refused while a Game tab plays: its run writes the saves as it stops, so `pie_stop` first.

**Diagnostics**: `log_write` a marker, do the risky thing, then `log_read` with
`sinceSequence` set to the marker's sequence to see exactly what the engine said after it.

**Performance** (the editor host): `profiler_capture` with `seconds` (3 by default, at most 30)
records the editor's next frames, its pages and a running PIE game alike since they share the
process, and answers a summary: `frameMs` (min, median, max), `topScopes` (CPU scopes by total
time over the capture, nested ones counted inside their parents too) and `topGpuPasses` (render
graph passes on the GPU, and the UI's: `gui.window` the editor's own, `gui.screen` a game's
menus and HUD), each with its count, and `counterAverages` (draws, passes, pipeline
and bind group binds, GPU memory held and the budget). Where the device counts them, each GPU pass
also has `triangles`, `vertexShaderRuns` and `pixelShaderRuns` over the capture: a pass whose time
follows its triangles and not its pixels (a shadow cascade drawing a forest) is geometry-bound, and
a lower resolution will not help it. Set up what to measure first (`pie_start`
and play to the moment, or `viewport_camera_set` on a heavy view), capture, and compare two
captures rather than reading one number in isolation. The files stay: `path` is the
`.aeprofile` profile stream (`<user-data>/profiles/Editor-<ticks>.aeprofile`), `chromeTrace`
the same frames as Chrome trace JSON for Perfetto or chrome://tracing; hand those to the user
for a timeline. `action_execute` `profiler.record` starts and stops the editor's Profiler
page (a tab in the page area, brought to the front), for the user to read; its Save writes the
same two files. A debug editor is slower than an exported game, so measure the game's own
timing in its player: `<dist>/<player> --profile-capture <seconds>` writes the same two files
under `<user-data>/profiles` (F9 in any running game does too), and `--profile-overlay` shows
the profiler overlay (frame times, the longest scopes and passes, the counters) in its window
and so in its `--screenshot` (F3 toggles it). `--measure <frames>` averages that many frames after
a warm-up (every CPU scope and GPU pass, per frame), prints them, writes them with
`--measure-out <file>`, and exits: numbers that compare across builds. A ShippingRelease build has
no profiler, and says so.

**Screenshots**: four ways in, by what the picture is of. Each writes a PNG, by default under
`<user-data>/screenshots` (`~/.local/share/Sedulous/screenshots` on Linux), and answers its path;
read the file before trusting it, and leave the judgement of how it looks to the user.
- *The game (PIE)*, for a game's README, a store page or a playtest: `pie_start`, then
  `pie_screenshot` (`<pie>-<pid>-<n>.png`), or `pie_run` with `screenshots` at run times
  (`<pie>-<pid>-run<N>-<seconds>.png`, the seconds to two places), the pixels the Game tab drew.
  For a fixed size whatever the tab, set the game's render size first (`project_settings_set`
  `renderWidth`/`renderHeight`, 1280 x 720 for a README) and put it back after (0 / 0 when it
  was unset); the PNG is scaled to the tab when the tab is smaller (the answer's `scale`).
  Reach a screen by playing to it: a menu by a timeline (`Right`, `Return`), a level by a scene
  override (`project_settings_set` `defaultSceneId` to the level and `runBehaviorClass` to
  `""`, restored after, in a `finally`), a late moment by a scripted route, and a results
  screen by finishing a run. Take a few times around the moment (`[23.9, 24.3, 24.7, 25.1]`)
  and pick one. A run that finishes writes the game's saves: copy the project's
  `Editor/<Game>.saves/` folder aside right before, write a test save that unlocks what the shot
  needs (`save_write`), run, and copy the user's back after; never reuse an older backup, since the
  user plays between runs.
- *A scene in the editor*: `viewport_frame` the entities (or `viewport_camera_set` a position and
  a `lookAt`), then `viewport_screenshot`, which brings the page to front since a hidden
  viewport never renders.
- *Painting in the scene view* (a terrain's sculpt, splat or holes, a vegetation mask): frame the
  spot, `viewport_screenshot` to see where it lands in the view's pixels (its width and height
  are the timeline's space), pick the tool with `action_execute scene.tool.<id>`, then
  `viewport_run` a drag: a `mouseMove` to the start, the `mouseButton` Left down, `mouseMove`
  entries along the stroke a few hundredths of a second apart, the button up; its `screenshots`
  show the strokes. Save the page after (`file.save`), as a user would.
- *The editor itself* (panels, dialogs, menus, toasts): `editor_screenshot`
  (`editor-<pid>-<n>.png`; `window: "all"` adds each floating window), as the user's F12 (View >
  Screenshot Editor) does. For a run with no MCP, `Sedulous.Tools.Editor --project <dir>
  --screenshot <png> [--screenshot-after <s>] [--screenshot-exit]` writes the main window once it
  has drawn, and with `--screenshot-exit` quits once the file is written.
- *Using the editor's own UI*, to check what a page does and not only how it looks (the editor
  host): `editor_find` lists the nodes a target names with where they are, `editor_click` clicks
  one (`button` right for a context menu, `clicks` 2 for a double click, `modifiers` held),
  `editor_hover` moves the pointer over one (a tooltip shows after its delay), `editor_scroll`
  turns the wheel, `editor_type` types into the focus and `editor_key` presses a key or a chord
  (`return`, `escape`, `ctrl-s`; the keymap's names). `editor_drop` drops files (absolute paths)
  on the window as a file manager would: they import into the group the Assets panel shows, at
  once when nothing needs deciding, else through the import window, which the other tools then
  work. They go through the editor's own input,
  never the operating system's, so they reach that editor alone, its window hidden or not. A
  target is named as the GUI's tests name one: a CSS selector (`#input-tree`, `treeitem`),
  `text=Jump`, or `text~=Jum`, with `within` to look under another match and `index` to pick
  among several; or `x` and `y` in the screenshot's pixels. A click is refused when its target
  finds no node or several (each is named), or when something else lies over the target's middle
  (a popup or a dialog). Each acting tool answers a frame after it acts, with what has the focus;
  then `editor_screenshot` to see it. The main window only; a drag (a dock panel moved) is not
  offered, and `panel_dock` does that.
- *An exported game (the player)*, which is a different host from PIE: `<dist>/<player>
  --screenshot <png> [--screenshot-frame N | --screenshot-after S] [--screenshot-count N]
  [--screenshot-exit]` writes the window at frame N (30 by default) or after S seconds, N files
  in a row when counted (`shot-0.png`, ...: frame-to-frame changes such as TAA's jitter), and
  quits after the last. It plays no input, so it shows what the game opens on (`--scene <path>`
  opens another, `--quality <label>` starts at that quality level without keeping it, `--present-mode <vsync|mailbox|immediate>` presents so without keeping it); its window is the project's `windowWidth` / `windowHeight`. Compare it with
  PIE's picture of the same screen: a difference is a finding.

**Export**: `project_health` first, to catch breakage before a long cook, then
`project_export` (`preset` optional; the default is the first, or the host platform preset
when the project has no `export_presets.xml`). A behavior a scene, a prefab or a setting names by
a key no file or class of the code provides is in `project_health`'s `missingBehaviors`, each with
where it is named and the `nearest` keys that exist, and an export refuses until each is fixed:
name the right key where it is named (`behavior_add` on the entity, `project_settings_set` for a
setting) or write the missing file. The dist lands under `<project>/Dist` unless
`out` says otherwise: the player, its runtime libraries, `Content.pak`, `player.xml` and
`Data/Engine/Shaders/shaders.dpak`. A web export, its template and serving it: `docs://Web.md`.
A project's custom shaders ship as bytecode in the dist's shader pack, their HLSL left out unless
the preset's `includeShaderSource` is set. A script cooks once and ships to every platform, so before
an export cooks, every script is checked against what the preset's platform has of the project's
plugins: one using a type of a plugin the project does not enable there refuses the export,
naming the script, the plugin and the problem; `script_validate` with `platform` makes the same
check for an agent (its `absentPlugins` says what was left out). A preset's `kind` is how the
export makes its player: `Template` ships the template's prebuilt player, `Native` the game's own
build's (Project > Build Project), with its native parts linked in, for the host platform or Android.
A template export of a project that needs its own player (a package of its own enabled on the
host platform) is refused, saying to make the preset native. A template export ships the
template's player when it carries every plugin enabled on the preset's platform at a version at
least the plugin's; otherwise the export is refused, the response naming why (a plugin the
template lacks or carries older, one enabled where it is not supported, the project's own player
not built). The response's `player` says which ran and why. Each enabled plugin's deploy files ship
beside the player, and a plugin's export hooks run over the staged dist; one that fails fails the
export with its reason. A preset with `pruneToReachable` ships only what its entry points reach (the
project's default scene, run behavior and manifest assets, and what is flagged Always Export),
following each scene and prefab to what its components and settings name, the prefabs it places
(with what each placement's overrides name) and the assets its scripts' properties hold, and each asset to what it needs (a material's textures);
the response's `pruning` counts what was kept and dropped. An Android64 preset exports an app: its
`android*` fields (shown for an Android preset alone) give the application id, version, name, icon,
package (APK, App Bundle or both) and release keystore, and the dist holds the `.apk` / `.aab` with
the game inside. The export runs the template's Gradle project, so this machine needs the Android SDK
(`ANDROID_HOME`), a JDK 17 and, the first time, the network; a keystore's password comes from
`ANDROID_KEYSTORE_PASSWORD` (and `ANDROID_KEY_PASSWORD` when the key's own differs), never a preset.
A game with native packages of its own exports to Android through a `Native` preset: Build Project
links its player for the app (in each config an Android preset exports with) through the Android NDK
(`ANDROID_NDK_HOME`, else the newest under the SDK's `ndk/` folder), and the app carries that library
with the ones built beside it. Without an NDK, Build Project is refused, saying how to get one.

`export_presets` lists the project's presets, each its fields by the names
`export_preset_set` takes, and the templates this machine can export them with;
`export_preset_set` creates, changes or removes one by `name` (only what is given changes; a
name that is no preset field is refused with the list). A preset for another device names
that device's template by `templateId`, and can override the project's render resolution and
window for it (`overridesRender` with `renderWidth`, `renderHeight` and `renderFit`;
`overridesWindow` with `windowWidth`, `windowHeight`, `windowMode`, `windowResizable` and `presentMode`;
`overridesOrientation` with `orientation`, a phone-facing Web preset's `Landscape` say; a
choice by its value's name, `Fullscreen`). A template the machine lacks is kept, since presets travel with the
project and templates do not; the preset's `template` comes back null until one is installed.
A preset's `qualityLevelId` is the level its platform starts at, written into the dist as its
default; it must be one of the project's `qualityLevelIds` (`""`: the project's default), or the
call and the export refuse it.

## Per tool gotchas

- `script_validate` is a COMPILE check (`checkLevel: "compile"`): a call the language cannot
  see through, a misspelled member on a handle say, compiles and fails at runtime. Cross
  check against `script_api`. The compiler's warnings come in `warnings`, apart from `errors`:
  the script compiled (`valid` is true), but each is likely a mistake worth reading. It plays the
  class the cook would, the one deriving from a kind, and returns its `className` and `kind`. An
  `#include "<path>"` resolves against `name` (pass the file's path in the project's sources,
  `Scripts/Player.as`) and is read from the open project, as the cook reads it.
- `shader_validate` compiles every variant, the cook's check; an error under one flag says so
  (`(under ALPHA_TEST)`). An error in an engine include names that file, not yours.
- `scene_validate` warnings mean component records of a type the engine does not know; they
  would be SKIPPED on load. Treat a warning as breakage to fix, not noise.
- `asset_uses` reports DIRECT users only; re-run on a user to walk the chain. An empty
  result plus empty `projectSettingsUses` is the "safe to touch" signal. That list, the
  settings `asset_delete` refuses over and `project_health`'s `projectSettingsDangling` name a
  loaded plugin's setting as `<plugin>.<setting>` (`dialogue.cast`).
- `asset_delete` refuses while anything uses the asset (the same scan as `asset_uses`, and
  the refusal names the users); change those first, or pass `force` and fix the dangling
  references after. It removes the asset, not the original file an import copied under
  `Sources/`, unless `deleteSource`, which removes that file when no other asset names it and
  says so in `sourceDeleted` (or why not in `sourceKept`): delete a script or project file that
  way before making it again, or the new one lands beside the old as `Name.2`.
- `asset_rename` renames one within its group as the browser does: its guid stays, so what
  uses it still does, and the default scene's path follows; a name a file cannot take, or one
  taken in the group, is refused.
- `log_read` is incremental: always pass the previous `lastSequence`; a non zero `dropped`
  means the ring overflowed and old lines are gone. An entry that names a project file or asset
  carries `references` (`source`: file, line, column; `asset`: guid): read the file at that line
  rather than searching for it.
- `asset_cook` and `project_export` are long running calls (a full cook may run inside
  them); do not assume a hang before minutes have passed.
- `profiler_capture` keeps the call open for the capture plus a few frames for the GPU's
  last passes; the editor must be drawing (not minimised), or it gives up. One capture runs
  at a time, a game's F9 included.
- `project_export` failures say little in the response by design, a refusal by the project's
  plugins aside; the detail is in `log_read` (the Cook and Export categories). An export stops
  when an asset the game uses failed to cook or did not read (`asset_cook`'s `unreadable`: a
  source of another data version or a type the engine does not know); the Cook lines name it.

## When something looks wrong

1. `host_info`: is the host the binary you think it is (`buildStamp`)?
2. `log_read`: what did the engine actually say?
3. `known_issues`: is it already recorded?
4. `project_health`: is the project itself broken?
Only then diagnose fresh, and write a `log_write` marker before retrying so the next read
starts at your action.
