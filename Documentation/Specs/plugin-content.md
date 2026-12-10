# Plugin content

Status: built on the branch `plugin-content` (2026-12-10), rebased onto dev with `source-paths`.

A plugin used to be code and a manifest; anything else it needed lived in the engine's own data
folders. A package now carries its own files, so a plugin is whole in its folder: enabled, its
content is there; left off, none of it ships.

## What "content" means

1. **Data files**, read by path through the data mount: shaders, editor markup, icons, code language
   definitions.
2. **Assets**, records with guids in a content database, cooked and referred to by a game.

## Package layout

```
<package>/Plugin.xml
<package>/<Name>.<Part>/...       code
<package>/Data/Engine/...         data files a game needs (Shaders/)
<package>/Data/Editor/...         data files only the editor needs
<package>/Content/                the plugin's source assets (.xasset)
<package>/Sources/                raw files its assets import from
```

An engine plugin's package is `Code/Plugins/<Name>/`; a project's is `<project>/Plugins/<Name>/`. A
folder that is absent means the plugin has none of that kind; the manifest gains no field.

## Where a package is found

Plugins are compiled into each binary. A binary built in a checkout (`Code/build/<Config>_<Platform>/
<Project>`) finds its plugins' packages in that checkout's `Code/Plugins`, by manifest id
(`PluginPackages.OwnPackageFolders`); a binary outside a checkout has none. An editor distribution
keeps each engine plugin's files under its data root, `Data/Plugins/<id>/`, and marks itself with
`Data/.distribution`. There is no such distribution script in this engine yet; the hosts read the
layout when one exists.

## Data files

- Every host lays the `Data/` of each package it has over the data root with a `LayeredFileSystem`,
  under the plugin's id: a file is read at the path it had under the data root, so no reader changes.
  A project's own package is laid while its plugin is loaded and comes off with the plugin host.
- A path two packages hold, or a package and the data root, is refused when the layer is laid, naming
  both; a test over the engine's packages keeps the tree free of such clashes.
- The editor makes one layered mount and shares it with the embedded application.
- The shader cook takes plugins' shader folders beside the engine's (`PluginShaderDirectories`,
  `Tools.ShaderPack --plugin`); an export's pack takes those of the plugins the project enables on the
  preset's platform.
- What reads a checkout's files by path (the suites, the GUI sandbox) finds them in `Data/` or in the
  package that holds them (`FindSourceDataFile`).

## Assets

- **A link, not a database.** A native mount links folders at any path (`Link`, `Unlink`). An enabled
  plugin's `Content/` is linked into the project's source database mount as the group `Plugins/<id>`,
  and its `Sources/` into every sources mount at the same path, so lookup by guid and path, the
  resource view and the cook all see one source database.
- **The links follow the project's plugin list.** Enabling a plugin links its content and turning it
  off unlinks it (`RelinkPluginContent`); there is no link file.
- **Read-only is the host's to say.** An engine plugin's content is editable in a checkout, where an
  edit writes into the package, and read-only in a distribution; a project package's is editable. A
  read-only link refuses writes (`ErrorCode.ReadOnly`), the database asks first, and the editor and
  the MCP tools say why.
- **The link's group is fixed.** `Plugins/` and each `Plugins/<id>` cannot be renamed, moved or
  deleted, nor anything made beside them. A project with a content group of its own named `Plugins`
  cannot enable a plugin with content.
- **Clashes.** Of two records with one guid, the project's own answers, then the plugin listed first
  (`ContentIdentityOrder`). `project_health` lists `pluginIdClashes`, and `pluginReferences`: a
  plugin's asset referring to one outside its plugin and the plugins it depends on.

## Cooking

- Plugin assets cook in the project's cook. The editor's whole-project plan holds them back
  (`SetHeldBack`) until the project's records reach them, a page shows them, or the settings name
  them (`SetHeldBackRoots`); once cooked they are kept fresh.
- A plugin asset's recipe folds in its plugin's version, and an engine plugin's the engine's version
  too (`SetRecipeSalt`), so an updated plugin cooks again.

## Export and the player

- An export that does not prune takes the reachable closure from every record of the project's own
  and the export roots (`ContentRoots`), so a plugin's content ships only where something reaches it
  or it is flagged. A product whose source is gone never ships.
- A player run from a project folder links the enabled plugins' content read-only and scans by the
  same identity rule.

## First use

The dialogue plugin ships a conversation box: `DialogueBox`, the stock box's markup as a GUI document,
and `DialogueBoxSheet`, a parchment look, under `Plugins/dialogue`. A project names them in the Stock
box document and Stock box sheet settings to start from.
