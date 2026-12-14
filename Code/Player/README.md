# Player

The player is the application that runs a game on each platform: it brings up a window and a
device, mounts the project's content and plays its default scene. It is a host of the engine,
as the editor and the tools are, not part of it: the engine's subsystems and its default
application are in `Code/Engine/`, and the player builds on them.

| Project | What it is |
|---|---|
| `Sedulous.Player` | The application every platform shares: the subsystems, the project's content (a staged distribution or a project folder) and its default scene. |
| `Sedulous.Player.DesktopMain` | The desktop boot, as a library: reads the command line, finds the project, brings up an SDL3 shell and a device, and runs. |
| `Sedulous.Player.Desktop` | The stock desktop player: the executable over DesktopMain with every engine plugin linked. Export templates are built from it. |
| `Sedulous.Player.AndroidMain` | The Android boot: SDL's activity calls `SDL_main`, which reaches the program's Main. |
| `Sedulous.Player.Android` | The stock Android player over AndroidMain, with its Gradle app and native glue. |
| `Sedulous.Player.Web` | The browser player: WebAssembly with WebGPU through emscripten, its page shell and the content pak each browser is served. |

A project with native code builds its own player instead of the stock one (`<Game>Player`,
made by the editor's Build Project): it boots through the same DesktopMain or AndroidMain
library with the project's packages compiled in.
