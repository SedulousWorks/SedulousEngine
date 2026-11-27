# Working on Sedulous: notes for agents

How to build, test and change this engine without breaking it. The README describes what the
engine is; this is how to work in it.

## Build

Everything is one Beef workspace under `Code/`. BeefBuild comes from a recent Beef nightly, or
the `working` branch of [the fork](https://github.com/jayrulez/Beef). Run it from `Code/`:

```
BeefBuild -proddir=. -config=Debug -platform=Linux64 -project=Sedulous.Tools.Editor
BeefBuild -proddir=. -platform=Linux64 -test -project=Sedulous.Core.Tests
```

The editor is on the GUI, as Raptor's editor-gui series moved it: `Sedulous.Tools.Editor` is
the shell (its window, dock, menus, palette, project manager, the assets browser, Preferences,
Project Settings, export, the MCP host over `--mcp`), the scene page with its hierarchy and its
inspector, the Game tab with the play-in-editor tools, every asset page and the Profiler page.
The old editor's files are deleted (the swap); the last editor on Sedulous.UI builds at e293ee1f.
`Sedulous.Tools.Mcp` is the headless MCP host, and `Samples.GUISandbox --editor-mock` shows the design.
The old UI framework (Sedulous.UI and its toolkit, shell, runtime, application and VFS libraries)
and its UISandbox live under `Code/Deprecated/UI`, in the workspace but disabled in every config:
nothing else links them, and enabling them builds the sandbox.

- Outputs land in `Code/build/<Config>_<Platform>/<Project>/`.
- Configs: Debug, Test, Release (optimised, the profiler compiled in) and ShippingRelease
  (Release without the profiler: `SHIPPING` is defined). The export templates a game ships on
  are ShippingRelease builds; a Release build packages as the `profile` template.
- Build ONE project at a time, and never beside another heavy build (a second BeefBuild, the
  Steam Deck container, another engine's build). Two at once has run the machine out of memory.
- A tool built before a change does not have it: rebuild the editor, the player or
  `Sedulous.Tools.Mcp` after changing what they use. The script compiler lives in them too, so
  a stale editor fails to compile a game script that uses new script API.

## Test

- Every Foundation and Engine module has a sibling `.Tests` project; `Code/Integration/` holds
  the flows that cross collections. Run the tests of every project a change touches, and add a
  test for each behaviour you change or fix.
- On Linux a plain `BeefBuild -test` run reports NO leaks: the debug runtime is built without
  its leak checker. Check new or changed tests for leaks and memory errors with
  `python3 Code/Tools/asan-test.py <TestProject> [name filter]` after building them: exit 0 is
  clean; a nonzero exit with no test failures is a leak, its stacks printed above. A Vulkan
  backend test also reports a known leak inside libdbus; read past it for engine frames.
- Tests write `scratch_*/` directories beside the project they run from; those are ignored.

## Change

- **Verify, don't guess.** Read the source, or run it, before relying on or stating a
  constant, a count or an API's behaviour (ownership, what a call deletes, what it returns).
- **Match the code around you**: its naming (`mField` for private fields, PascalCase types and
  members), its ownership idioms (`~ delete _`, `scope`, `defer`), its comment density and
  voice (`///` on what is not obvious, saying why).
- **Keep the documents honest in the same commit.** A change to the MCP tools updates
  `Documentation/Shipping/McpGuide.md`; the engine tool count (`EngineTools.cEngineToolCount`)
  is a deliberate tripwire, bumped when a tool is added. A change a user would notice adds its
  line to `CHANGELOG.md` under Unreleased.
- **Versions:** master is labelled `dev` between releases; cutting a release and the bump after
  it are under Releases below.
- **Commits**: one per piece of work, the subject `Area: what it does` with a body saying why,
  and no `Co-Authored-By` or session trailer lines. Push only when asked.
- **Third-party content**: check its licence before adding it. Nothing goes in that may not be
  published (a "free for personal use" font may not); keep the licence text beside it, and
  credit what requires it. A library that ships in a binary also joins
  `Code/Tools/third-party-notices.py`, which writes the `Dependencies/THIRD-PARTY-NOTICES.txt`
  every player, editor and export carries; run it after adding or updating one (Integration.Mcp
  fails while the committed file is stale).

## Raptor

Raptor (C++) is this engine's mirror in another language; the two move together. It is the
reference for how a feature should behave. Syncs run from Raptor to Sedulous and carry code,
not transliterated idiom: Beef's way wins. `Documentation/Changes.md` lists what changed from
the previous engine, on the `v0` branch.

## Agent tooling

- `Sedulous.Tools.Mcp` is the headless MCP host; the editor serves the same tools over HTTP for
  its open project (`--mcp` or `--mcp-port <port>`), plus page and play-in-editor tools.
  `.claude/skills/engine-mcp` is the recipe to build and wire it; once connected, read
  `docs://McpGuide.md` (`Documentation/Shipping/McpGuide.md`), the operating manual.
- When an MCP tool is missing or wrong for a task, that is a finding: fix the tool in the
  engine, rather than routing around it by editing project files by hand.

## Sample projects

`Data/SampleProjects/` holds game projects: **Sky Hopper** (`SkyHopper`), built entirely
through the MCP tools, **PaperKid**, rebuilt the same way (its authoring scripts in `Tools/`),
**Snowline**, Raptor's snowboard demo ported through the same tools (its scripts in `Tools/`),
**Lamplight**, Raptor's stealth heist ported the same way (its scripts in `Tools/`), the
**Shader Gallery**, Raptor's custom shaders sample ported the same way (its scripts in `Tools/`),
**Masquerade**, Raptor's networked masked ball ported the same way (its scripts in `Tools/`), and
**NativeSample**, a game's own native code: a plugin package of all four parts (projects of the
workspace, linked by Integration.Plugins), a scene its Spin component turns, and its game logic as
native behaviors, built through the
project's own editor by its scripts in `Tools/`.
Their `Cooked/`, `.cache/`, `Editor/` and `Dist/` are generated and ignored. Integration.Mcp
checks that PaperKid, the Shader Gallery and Masquerade read at the current data versions and cook;
Integration.Plugins checks that NativeSample reads with its package loaded and cooks. Each one's `CREDITS.md` and
`Licenses/` must stay in step with its assets.

The editor's Samples tab downloads the games `Data/SampleProjects/Samples.json` lists from the
GitHub release of its own version. `python3 Code/Tools/pack-samples.py <out-dir>` packs them
(each one's tracked files less `Tools/`, a zip with its `Project.xml` at the root, its picture, and a
`samples.json` with sizes and SHA-256s, at the version in `EngineVersion.bf` with its label: the
release's, so it runs on the release commit). It runs by hand: there is no workflow, so whoever makes the release attaches what it
writes to release `v<version>` (v0.1.0-beta for the first). Compatibility checks compare the numbers alone
(`EngineVersion.String`); what people read carries the label (`EngineVersion.Display`), and a build
handed out gets its `EngineVersion.BuildNumber`, set by hand (0 is a local build). A game joins the tab by an entry in `Samples.json` (its folder, its name, one line,
its picture from `Documentation/Images`). To try the tab before a release carries them, pack into
a folder and run the editor with `--release-files <folder>`: it serves the folder on loopback and
opens the manager on Samples.

## Releases

- **The changelog:** `CHANGELOG.md` at the root. A change someone using the engine, the editor or a
  game would notice adds its line under `## Unreleased` (Added, Changed, Fixed, Removed) in the
  same commit; internal work (a refactor, a test, a plan) adds none. Lines say what changed for
  that person, in public terms: no internal names, no other engines.
- **The version:** `Code/Engine/Sedulous.Engine.Project/src/EngineVersion.bf` (String, Label and
  Display, which a test holds in step). On master between releases the label is `dev` and the
  version is the one being worked toward (0.1.0-dev before 0.1.0-beta; 0.2.0-dev after 0.1.0).
- **Cutting a release:** on master, one commit `Release: <version>`: the label set to the
  release's (`beta` for a pre-release, empty for a final) and `## Unreleased` renamed to
  `## <version> - <date>`. Tag it `v<version>`, make the GitHub release from the tag, and attach
  what `pack-samples.py` writes from that commit.
- **After a release:** the next commit on master puts the label back to `dev`, bumps the version
  when the release was final, and opens a new `## Unreleased`.

## Steam Deck

`Code/Tools/SteamDeck/build-steamdeck.sh` builds a player in an Ubuntu 22.04 container (glibc
2.35, below SteamOS), Beef included, and installs it as the `sedulous-steamdeck-release-<ver>`
export template. It needs podman or docker, and nothing else building beside it.

## Android

The player builds for Android on a Linux host through the NDK (`ANDROID_NDK_HOME`); the recipes
are in [Documentation/BUILDING.md](Documentation/BUILDING.md). `Code/Tools/android-tests.sh` runs
the suites on a phone over adb, and `Code/Tools/android-app.sh` builds, installs and starts a
development app with a sample game in it. Input, rotation and how a game looks on the phone are
the user's to check on the device. A project the workspace builds for Android needs its Android
Test section (`Code/Tools/android-workspace.py` writes them) for its suite to link.
