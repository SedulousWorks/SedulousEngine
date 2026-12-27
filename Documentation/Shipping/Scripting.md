# Scripting

How gameplay code works in a game project. This is the workflow guide; the AUTHORITATIVE
API surface, every bound type, member and facade per backend, comes from the MCP
`script_api` tool. Always prefer it over memorised signatures.

## Backends

Scripts are AngelScript. A script's file extension says its language, so a second backend can
join later without changing the scripts. The bound surface is described per backend by
`script_api`, spelled the way that language writes it.

## The three kinds of behavior

A class the engine runs is a **behavior**, and declares its kind by deriving from it. A script
holds one behavior class, of any name; other classes beside it are its helpers.

- **EntityBehavior**: attached to an entity through a Behavior component. The engine fills in
  its `Entity self` and `Scene@ scene` fields. This is where most gameplay lives.
- **SceneBehavior**: one per scene, set in the scene's Scene Behavior settings, with `scene` filled
  in. Use it for scene wide orchestration: spawning, win conditions, sequencing.
- **RunBehavior**: the run's orchestrator, set as the project's startup script. It runs for
  the whole game run, across scene loads, and reaches the run through the `Run` service:
  `Run.LoadScene(sceneId)`, `Run.RequestExit()`, `Run.Emit(...)`.
  A load destroys the level it replaces: a scene, entity, component or `scene.Physics` style
  handle a member kept from it reads as gone afterwards (an entity is not valid and has no
  name, the scene is empty, `scene.Physics` is null) and every call through it does nothing.
  A debug menu can show the profiler overlay with `Run.SetProfilerOverlay(true)`;
  `Run.ProfilerAvailable()` says whether this build and app have one (never in a shipped
  build), so the menu can hide its entry. Both compile in every build.

```angelscript
class Coin : EntityBehavior
{
    Entity self;
    Scene@ scene;
    void onStart() {}
}
```

A behavior can also derive from a base class of its own (`class Mover : Base, EntityBehavior`).
A script whose classes derive from no kind is not a behavior: it is a module of helpers, and is
refused where a behavior is set (a Behavior component, a scene's Scene Behavior settings, the project's
startup script). A script with two behavior classes does not cook.

## Lifecycle and events

Handlers dispatch **by presence**: implement only what you need. Every kind shares the names;
each has the ones its scope needs:

| Handler | RunBehavior | SceneBehavior | EntityBehavior |
|---|---|---|---|
| `onStart()` | yes | yes | yes |
| `onUpdate(float dt)` | yes | yes | yes |
| `onFixedUpdate(float dt)` | | yes | yes |
| `onStop()` | yes | yes | |
| `onEnable()`, `onDisable()`, `onDestroy()` | | | yes |
| `on<Event>(...)` | yes | yes | yes |

- `onStart()`: after the run, scene or entity is live. `onStop()`: when the run or scene stops;
  `onDestroy()`: before an entity's behavior goes.
- `onUpdate(float dt)`: each frame, `dt` in seconds. Scripts update before the systems that act on what they write (the navigation crowd,
  animation), so a destination or a graph parameter set in `onUpdate` takes effect this frame;
  positions read there are where those systems left things last frame. So a speed is not a
  moved position over `dt`: that move was made last frame, with last frame's time, and on uneven
  frames the quotient swings (a navigation agent's speed fed to its graph jerks its walk). Read
  the speed the system reports, a navigation agent's `DesiredVelocity` say. A scene's Level
  script updates before its entities' behaviors.
- `onFixedUpdate(float dt)`: each fixed physics step, `dt` the step's length; for forces and other
  work that belongs to the simulation's rate. An entity's behavior gets its first step after its
  `onStart()`, and none while its entity is inactive.
- `on<Event>(...)`: named events. Physics contacts, an animation's one-shot ending
  (`onAnimationFinished`) and its clip events (`onAnimationEvent`) arrive as events; any script
  can send one: `scene.Behaviors.Send(entity, "Name", payload)` to one entity's behaviors, and
  `scene.Behaviors.Emit("Name", payload)` or `Run.Emit(...)` to everyone listening. A scene's
  event bus IS its run's bus (a game's, or a scene page's Simulate): one bus per run, heard by
  every behaviour, each Level and the Game. Emit an event once; emitting it through both calls
  delivers it twice. A payload is a float, an int, a bool, a string, an entity, a `Float3` (a
  lock's place), a `Float4` (a place and a measure together: a noise's origin and its
  loudness) or a struct the engine declares for scripts (a sequence's `SequenceNotice`), and the
  handler takes it by value: `void onPicking(Float3 at)`,
  `void onNoise(Float4 n)`.
- Networked entities: gate on `NetworkComponent::of(self).Authority` (`NetworkAuthority::Server` or
  `Client`): the owning side drives, the rest interpolate. It reads; replication owns the
  identity, so nothing on it is assignable from a script.

## The engine from a script

Engine verbs live on facades, in script shape: `scene.Physics.RayCast(...)`,
`scene.Audio.Play(...)`, `scene.Render`, `scene.Animation`, `scene.Particles` (with the
particles plugin enabled), `scene.Splines`, `scene.Prefabs.Spawn(...)`, `scene.Sequences.Play(...)`, `scene.Debug`; the services `Audio`, `Input`,
`Saves`, `Gui`, `Run`, `Random`, `Http`, `RenderQuality`, `Display`; and the globals `Print`, `PrintWarning`, `PrintError` with the math
free functions. `script_api` lists exactly what each one binds.

`scene.Particles` plays, stops and swaps effects, and fires one where it happens:
`PlayAt(effect, position[, rotation])` or `PlayAtPath(path, position)` plays an effect once on an
entity the scene keeps in a pool and uses again once the effect has played out.

## Numbers from text

A number carried as text (a sequence event's value, a line of a data file) is read with the global
`ParseFloat(text)`, beside `Print`: the whole text, spaces at either end aside, as a decimal, the
same in every locale. Text that is not one gives 0, or `otherwise` with `ParseFloat(text,
otherwise)`, so a script can tell a bad value apart.

`UnixNow()` is the wall clock in Unix seconds, and `FormatDate(seconds, pattern)` shows such a time
as the local date and time, filling `YYYY`, `MM`, `DD`, `hh`, `mm` and `ss` in the pattern
(`FormatDate(saved, "YYYY-MM-DD hh:mm")`): what a Load menu shows for when each slot was saved.

## Sequences: cutscenes on a timeline

A sequence asset is a timeline that drives several entities at once: tracks of keys on any
reflected property or the transform, or on the scene's own settings (the environment's light and
sky, the post-process), events, and markers, some of which hold the playhead. It names
its cast ("Mentor", "Actor"), and whoever plays it fills each name with an entity. `scene.Sequences`
plays them:

- `scene.Sequences.Play(sequence)` starts the sequence asset `sequence` (its id) and returns a
  `SequencePlay`, already at time 0. `Play(sequence, finish)` ends it as `"release"` (the default:
  what it moved stays where it is), `"hold"` (everything stays as its last frame left it until
  `Stop()`) or `"restore"` (every value it changed goes back).
- A sequence with parts to fill is made, bound, then started: `scene.Sequences.Make(sequence)` (or
  `Make(sequence, finish)`) returns its play, not started; `Bind(name, entity)` fills each part;
  `Start()` starts it at time 0 with them filled. `Play()` is `Make` and `Start` at once, for a
  sequence with no parts, since a part bound after the start misses time 0 (and is warned of).
- `scene.Sequences.PlayPath(path)` and `MakePath(path)` (each with `finish` too) do the same for
  the sequence at its content path (`"Cutscenes/Intro"`), as the project names it. A path that
  names no sequence gives an ended play and is warned of once. An export that keeps only what
  scenes reach ships a sequence named only by its path when it is flagged Always Export.
- On the play: `Bind(name, entity)` fills a name, during the play too (an actor spawned for the
  scene); `Start()` (again from the start, on a play under way); `Pause()`, `Resume()` (also what lets a hold go), `Seek(time)`, `SetSpeed(speed)`,
  `Stop()`, `Time()`, `Duration()`, `IsPlaying()`, `IsHeld()`, and `Id()`. A play that has ended,
  or whose scene is gone, is harmless: its calls do nothing and `IsPlaying()` is false.
- `scene.Sequences.StopAll()` ends every play in the scene (a skip).
- What a play reports reaches behaviours at the next scene tick as `onSequenceEvent(notice)` (an
  event key passed: its `Name` and `Value`), `onSequenceHeld(notice)` (the playhead stopped at the
  hold marker `Name`; call `Resume()` when the game is ready, the way a line of dialogue waits for a
  press) and `onSequenceFinished(notice)`. Every scene in the run hears these, so `notice.Play` says
  which play it is: compare it with your play's `Id()`. The handler takes a `SequenceNotice` by
  value, and a notice kept past the handler still reads.
- An event track bound to an actor posts to that actor instead, as an entity event:
  `onSequenceEvent(string name, string value)`.
- A Sequence component plays a sequence from an entity: its cast is picked in the inspector (an
  entity per name, or "This Entity"), it starts by itself unless Autoplay is off, and it stops when
  its entity is destroyed or disabled. `SequenceComponent::of(entity).Play()` starts it again from
  the beginning, `Stop()` stops it, and `scene.Sequences.Of(entity)` is its running play. What its
  play reports reaches that entity's behaviours as entity events: `onSequenceEvent(string name,
  string value)`, `onSequenceHeld(string marker)` and `onSequenceFinished()`.

The sequence advances right after the behaviours each frame, on the scene's clock, so a play started
or resumed in `onUpdate` moves in the same frame.

`Gui` is the run's screen tier on the engine GUI: `Gui.Root()` is its root node, the gamekit's
screens and prompts sit on it, and the GUI's data values (`GetNumber`, `SetText`, `TweenData`
and the rest) are what a document's `{{name}}` bindings read. The old UI's `Ui` service and its
`UIView` handles are gone with Engine.UI.

`Input.Rumble(low, high, seconds)` runs the gamepad's two motors, `low` the heavy one and
`high` the light one, each 0 to 1 (a crash 0.8, 0.4, 0.25; a footstep 0, 0.2, 0.05);
`Input.Rumble(gamepad, low, high, seconds)` picks the pad, and `Input.StopRumble()` stops them
all. It reaches only the calling run's pad (a Game tab's, the player's), and the run's end
stops it.

`Input.LockPointer(true)` locks the pointer for mouse look: hidden and held in place, so only its
movement is read (bind a MouseDelta to a look action); `Input.LockPointer(false)` frees it, and
`Input.PointerLocked()` says whether it is locked now. Like rumble, the ask waits for the run's
next input update and reaches that run's own mouse: the window in the player, the editor's window
from a Game tab, where the tab keeps the mouse however far the hidden pointer drifts. A browser
grants a lock only on a click, so on the web the lock takes effect at the next click on the
canvas; its Escape ends it, `PointerLocked()` then reads false (a game shows its pause) and the
next click locks it again until the game frees it. The run's end frees a pointer its game locked.

`Input.Pointer()` is where the pointer is over the game's view, 0 to 1 across and down from its
top left, the first finger on a touch screen. It goes through the same fit as the game's screens,
so it is right in a letterboxed or turned view, and outside 0 to 1 over a bar. `Input.HasPointer()`
is false when there is nothing to read: no finger down and the mouse locked for mouse look.

- `scene.Render.ViewRay(point)` is the world ray under that point (`Origin`, `Direction`,
  `PointAt(distance)`), through the scene's camera as it last drew, so it needs no view size.
- `scene.Render.Pick(point)` is the entity whose drawn surface is under it, nearest first: a
  `SurfaceHit` with `Hit`, `Entity`, `Distance`, `Position` and `Normal`. It meets the triangles of
  visible meshes and needs no physics.
- For what physics sees, cast the same ray: `Ray ray = scene.Render.ViewRay(Input.Pointer());
  PhysicsHit hit = scene.Physics.RayCast(ray.Origin, ray.Direction, 100.0f);`.
On a touch screen, a Touch drag binding on a 2D action reads how far a finger that came down in
its region moved each frame, the mouse movement's counterpart.

An input map's sets switch from a script: `Input.PushSet("Menu")` makes that set modal, so only
its actions read while a menu is up and gameplay hears nothing, and `Input.PopSet()` takes it off
again. What is held across either needs a fresh press, so a held Jump neither confirms the menu
that opened nor fires as it closes. `Input.EnableSet(name, enabled)` turns a set on or off
outside that stack.

Text that tells the player what to press names the control, never the action: an action's name
("Interact") is the game's word, the control ("F", or "Pad South" once a pad is picked up) is the
player's, and it changes with their rebinding. On a screen, put a `Prompt` beside the words
(`<Prompt action="Interact"/><Label text="open the door"/>`): it follows the device in hand by
itself, and a sheet can draw it as a glyph (`prompt[binding="pad-south"]`). In a sentence a script
builds, `Input.Describe(action)` (or `Input.Describe(action, set)`) gives the same control's name
for the device in hand, "" when the action has no binding: `"Hold " + Input.Describe("Interact") +
": pick the lock"`. Build such a sentence when it is shown, not once, so it follows a pad picked up.

A player can change what they press for an action, and the change is kept in the game's save:

- `Input.Rebind("Jump")` waits for the player's next press on the device in hand (the keyboard and
  mouse, or a pad) and makes it Jump's control for that device; the other device keeps its own.
  Every action reads released while it waits. Escape, or the pad's Back, cancels;
  `Input.CancelRebind()` does from a script. `Input.IsRebinding()` is true until then, and
  `Input.Describe("Jump")` names the new control after. It works on button actions.
- `Input.SetBinding("Jump", "Key.Space")` sets it by name: `Key.<key>`, `Mouse.<button>`,
  `Pad.<button>` or `PadAxis.<axis>`, named as the engine spells them (`Key.LeftShift`,
  `Pad.South`, `PadAxis.RightTrigger`). False for a name or action it does not know.
- `Input.ResetBinding("Jump")` gives the action the game's own controls back;
  `Input.ResetAllBindings()` does it for every action.
- Each takes the action's set as a last argument when the name is in more than one; without it,
  the set the action is read from now.

`Audio` plays a clip or a cue by its asset id (`Audio.PlayOneShot(id)`, `PlayCue`, `PlayMusic`),
or by its content path as the project names it: `Audio.PlayOneShotPath("Audio/Jump")`,
`PlayOneShot3DPath(path, position)`, `PlayCuePath(path)`, `PlayMusicPath(path, fadeSeconds)`. A
path resolves by type, a cue to one of its variants; a path that names nothing plays nothing
and does not fault. A bus is named as a settings screen names it: `SetNamedBusVolume("music",
0.5)`, `SetNamedBusMuted`, `NamedBusVolume`, `NamedBusMuted` take the four fixed buses (master,
effects, music, ui, any case) and the bus layout's own named buses; an unknown bus reads full
volume and unmuted.

An entity's place, turn and size in the world, every ancestor's included, are
`entity.GetWorldPosition()`, `GetWorldRotation()` and `GetWorldScale()` (identity and one for an
invalid entity); `GetLocalTransform()` is its own. A lantern on a guard aims along
`RotateVector(lantern.GetWorldRotation(), Float3(0, 0, -1))` whatever the guard's parent is.

A world-space GUI component (`GuiCanvasComponent`, `GuiBillboardComponent`,
`GuiWorldPanelComponent`) hands a script its tree as `Root()`, a node of the GUI's.

`scene.Physics.RayCast(...)` answers a `PhysicsHit`: whether it hit, the entity, the distance,
position and normal, the struck face's `Surface` slot on a cooked mesh, and the `Material` of the
struck body (its rigid body's physical material, nil without one): what is underfoot, for a
step's sound.

A body's motion from a script: `scene.Physics.ApplyImpulse(entity, impulse)` for a kick,
`SetVelocity(entity, velocity)` to set its speed now (a launch, a dash, a stop) and `Velocity(entity)`
to read it, and `SetForce(entity, force)` for a steady push in newtons: thrust, wind. A force is
held, added before every physics step until set again (zero lets go), so it acts the same at any
frame rate; a push repeated each frame would not. An impulse or a velocity given to a body
spawned this frame waits for its body to be built.

`scene.Animation` drives what an entity's animator plays, whether a single clip
(`SkeletalAnimationComponent`) or a state-machine graph (`AnimationGraphComponent`):

- `PlayOneShot(entity, clip)` plays `clip` once over whatever the entity is animating, blending in
  and out over 0.2 s, whatever the clip's own looping; the entity then carries on with its own
  animation, by then wherever it has got to (its idle, its graph's state), so there is no clip to
  return to. `PlayOneShot(entity, clip, speed, blendIn, blendOut, loops)` sets the speed, the
  blend times and how many more times it plays (`-1`: until stopped). One already playing gives
  way to a new one without a snap. A one-shot drives the whole body and moves no root: a look laid
  over the character, not its locomotion; inverse kinematics still applies after it.
- `StopOneShot(entity)` (or with a blend-out time) blends it out; `IsPlayingOneShot(entity)` is
  true from the call until it has blended out.
- When a one-shot ends (played out or stopped), the entity's behaviours get
  `void onAnimationFinished(Guid clip)` at a later scene tick, as physics contacts arrive.
- When an entity's animation passes one of its clip's events (a marker authored on the clip's
  page: a footstep, the moment a swing lands), its behaviours get `void onAnimationEvent(string
  name)` at a later scene tick, in the order passed.
- `ClipLength(clip)` is a clip's length in seconds (0 for no clip).
- `SetClip(entity, clip, blendSeconds)` swaps an animator's clip easing from the pose shown now
  into the new clip, instead of the snap of `SetClip(entity, clip)`.

`scene.Render.LightAt(position)` answers how much light reaches a place, linear RGB: every
enabled light by the renderer's own range falloff and spot cone, plus the environment's
ambient. A light that casts shadows is stopped by what stands between (a ray through the
scene's solid surfaces; `LightAt(position, groupMask)` picks the collision groups), by its
shadow strength; one without shadows shines through walls, as it does on screen. It is a CPU
estimate for a light meter or a guard's eye, not a read of the frame (the sky's image-based
light is not in it). Ask from a point off any surface, a character's chest say: a ray that
starts inside a wall is stopped by it.

`scene.Render.SetMaterialFloat(entity, slot, name, value)` and `SetMaterialFloat4(...)` set one
of a mesh's material properties for it alone: a glow, a tint, a flash, or a value faded over
time, every other mesh using that material unchanged. The name is the property's as the
material editor shows it (`Roughness`, `BaseColor`, `EmissiveColor`), the slot the mesh's
material slot (0 for a single material). A colour goes as authored, sRGB rgba, and an HDR
colour (`EmissiveColor`) sRGB rgb with its intensity in w. `ClearMaterialProperty(entity, slot,
name)` puts it back to the material's own value. They are runtime state, not saved with the
scene; a name the material does not have, or a value wider than the property, changes
nothing. Such a mesh draws on its own rather than batched with its twins, so set them on the
few meshes that need them.

The scene's environment and post processing are a script's to tune live:
`scene.Render.GetEnvironment()` gives the ambient, sky, fog and shadow settings in effect, and
`SetEnvironment(settings)` puts them back; `GetPostProcess()` / `SetPostProcess(settings)` do the
same for exposure, tonemapping, bloom and anti aliasing. Read, change, set:
`EnvironmentSettings env = scene.Render.GetEnvironment(); env.AmbientIntensity = 0.2f;
scene.Render.SetEnvironment(env);`. While the scene uses a profile the edit changes the profile,
so every scene using it changes too, as an edit in the editor does. A script sets values, not
assets: the profile and the sky texture keep theirs. Runtime only, not saved with the scene.

The facades are the stable verbs and the first place to look; a component is the direct route
to its data (see Components). `script_api` lists both.

## Dialogue: conversations (the dialogue plugin)

A project that enables the dialogue plugin writes its conversations as text in dialogue files, and
plays them from script through `Dialogue`. A dialogue file is an asset, reached by its id as any
asset is: a property tagged `"asset:DialogueResource"`.

- `Dialogue.Play(dialogue)` plays the file's first conversation, `Play(dialogue, "gate")` the one
  named; false when one is already playing or there is no such conversation. One plays at a time.
- A line waits for `Dialogue.Advance()`, a choice for `Dialogue.Choose(i)` (from 0), and a command
  that waits for `Dialogue.Done()`. `Stop()` ends it; `IsPlaying()` says whether one plays.
- Flags are what `if`, `set` and `clear` read and write: `Dialogue.Flag(name)` and
  `SetFlag(name, on)`. They live in the store the game gives (`UseSave`, below; under the `flag.`
  prefix the plugin's settings give), so they last between runs.
- `Dialogue.UseSave(store)` keeps the flags and a conversation's place in a store the game holds:
  the slot it opened, or `Saves.Global()` for a game with one save. Until it is given one they last
  the run only (with a warning), so give it the store before the first conversation.
- `Dialogue.Bind(speaker, entity)` plays a speaker as an entity (a `play`, a `sound` at them, the
  parts of a `sequence` named for them); without one, the level entity the cast names.
- `Dialogue.Resume()` goes on with the conversation the save holds a place in: after a load, or
  back from a command that left (a fight).
- What a conversation tells the game reaches behaviours at the next scene tick:
  `onDialogueLine(DialogueLineNotice@ notice)` (its `Speaker`, `ShownName`, `Mood`, `Portrait`,
  `Text` with each `{Action}` filled with the player's control for it, `LineId`),
  `onDialogueChoice(DialogueChoiceNotice@ notice)` (`AnswerCount()`, `Answer(i)`),
  `onDialogueCommand(DialogueCommandNotice@ notice)` (its `Name`, `Waits`, `Leaves`, and its
  arguments by name: `Text(name)`, `Number(name)`, `Asset(name)`, `Entity(name)`, `Has(name)`) and
  `onDialogueEnded(DialogueEndedNotice@ notice)` (`Conversation`, `Stopped`, `Left`; a line a
  sequence showed ends with no `Conversation`, so a game that acts on a conversation's end checks
  it).
- A notice lasts as long as its handler: keep what you need from it (its text, an answer), not the
  notice. A notice kept past its handler reads as gone (`IsValid()` is false).
- A script outside every run (an editor tool) finds a `Dialogue` that refuses every call.

## Components

Components are script types too, as data with a few verbs. Every component a script reaches
has three static methods on its type:

- `of(entity)` - the entity's component, a handle: `CharacterComponent@ character =
  CharacterComponent::of(self);`, then read and set its fields and call its verbs
  (`character.Move(vx, vz)`, `character.Jump(speed)`). It is null when the entity has none, so
  `if (character !is null)` is the test where it may not.
- `addTo(entity)` - gives the entity the component, default-made, when it has none, and returns
  it either way, ready to set up: `RigidBodyComponent@ b = RigidBodyComponent::addTo(self);
  b.Shape = ShapeKind::Capsule;`. Its systems take it up as they take up one placed in the
  editor: it initializes at the next frame's start, and physics builds its body at its next
  step. Null when the entity is gone.
- `removeFrom(entity)` - takes it off and says whether there was one. During a frame it is gone
  at once to every lookup (`of` is null, `removeFrom` again says none) and leaves at the end of
  that step, so the systems walking those components never see it move; `addTo` before then
  gives it back as it was. What it held goes with it: a body leaves the physics world, a voice
  stops.

The handle holds the entity, so it reaches the component the entity has now. A handle kept
after its component has gone answers `IsValid` false; any other use fails the handler with
"the object is gone". A handle kept after its whole scene has gone (a Game member across a
level load) answers `IsValid` false too, and every other use does nothing: reads are zero or
empty, writes are dropped. An asset field takes the asset's guid (`sprite.TextureAsset`).

A prefab is still the way to make something with many parts at once (`scene.Prefabs.Spawn`);
`addTo` is for one component on an entity that is already there.

Components with nothing for gameplay code are not script types: the behavior component itself
(use `scene.Behaviors`), the networked transform (replication drives it), and a navigation
zone's bake settings. A network identity is one, read only. A navigation agent reports why it
is or is not moving, read only: `CrowdState` (walking, off the mesh, or not in a crowd),
`CrowdTargetState` (where its move request has got to: requesting, valid, failed),
`CrowdDesiredSpeed`, and `PathCorners`, the corners left on its path.

## Networking

The `Net` service is the run's networking. A game's menu hosts with `Net.StartServer(port)`
(or `Net.StartDedicatedServer(port)`, which does not play), joins with
`Net.Connect(host, port)` and leaves with `Net.Disconnect()`; `Net.IsServer`, `Net.IsClient`,
`Net.PeerCount`, `Net.NetworkTick` and `Net.NetworkTimeMs` say where it stands, and
`Net.CanHost` whether this build can host at all (a browser cannot), so a title offers Host only
where it works. A web build
joins the same port: the host opens a browser gateway one port above it. An address with a
scheme, `Net.Connect("wss://play.example.com", 7000)` or `ws://...`, joins that gateway from any
build (at the port above, unless the address names its own), wss through the run's TLS, checking
the host's certificate against the system's trusted roots. Messages go by
name: `Net.Rpc("ready")`, `Net.RpcNumber("score", 12)` or `Net.RpcText("chat", "hi")` from a
client reach the host, and from the host every client. A script receives one with
`Net.On("ready", NetHandler(this.onReady))`, `Net.OnNumber("score", NetNumberHandler(this.onScore))`
or `Net.OnText("chat", NetTextHandler(this.onChat))`: the handler gets the sender's id first
(on the host the client that sent it, on a client the host), then the number or the text.
Register before hosting or joining too; a later registration of a name replaces it, and a
message of another kind than its handler takes is dropped. The host puts a networked prefab
into the game with `Net.Spawn(prefab, position)`: it spawns in the replicated scene with a
network id, so every client builds its own copy (a player who joins later too); the prefab's
root needs a networked transform for its movement to follow. A client's call spawns nothing.
Players are named by id: nought is the host, a client the id the host's welcome gives it.
`Net.LocalPlayer` is this game's own (-1 offline, or on a client before the welcome);
`Net.OnJoin(NetHandler(this.onJoin))` and `Net.OnLeave(...)` hear players come and go (on a
client, its own join once welcomed, and the host leaving as player nought). The host sends to
one player with `Net.RpcTo`, `Net.RpcNumberTo` and `Net.RpcTextTo`, and spawns a prefab a
player owns with `Net.SpawnFor(player, prefab, position)`; `Net.IsMine(entity)` says whether
an entity is this game's own. On a client every message's sender is the host, nought.
A joiner that loads the host's map after connecting can wait for it: the host calls
`Net.WaitForReady(true)` once hosting, and a client then hears no state, only messages (the
host's welcome naming the map), until it calls `Net.Ready()`; its first state is then the
whole snapshot. Off by default: state flows at once.
`Net.SetRelevanceRadius(radius)` on the host sends each player only the networked entities
within `radius` of the one it owns (its own always, and everything to a player that owns none);
nought, the default, sends everything. Set before hosting too.
Offline every call does nothing.

## Saving

A game keeps values between runs in stores: a best time, an unlocked level, its own options, a
playthrough's progress. A store is a `SaveStore` the script holds, a value like a `SequencePlay` (a
copy is the same store), with typed values (int, float, bool, string, a list of floats) keyed by
any string:

```
SaveStore save = Saves.Global();
save.SetInt("best.level2", 4210);
int best = save.GetInt("best.level2", 0);   // the fallback when there is none yet
```

`Saves` hands the stores out:

- **`Saves.Global()`**, the global store: always there, one per game. A game with one save keeps
  everything in it; a game with save slots keeps in it what every slot shares (options, a best
  time over every playthrough).
- **`Saves.OpenSlot(name)`**, a slot: one playthrough's values, opened for writing (one at a time;
  opening another writes the first and lets it go). A new name makes the slot at once, empty and
  never saved. `Saves.OpenSlot(name, SlotWrites::AtSavePoints)` opens one written only by its own
  `Flush()`, so quitting without saving loses what changed since, as save-point games intend.
- **`Saves.ReadSlot(name)`**, a slot as it is on disk, read only: a Load menu's summary of each
  slot without opening it. A snapshot: it does not follow later writes.
- `Saves.Slots(names)` fills an `array<string>` with the slots, the one saved last first (Continue
  opens `names[0]`; a slot never saved comes last); `HasSlot`, `DeleteSlot`, `CopySlot(from, to)`
  (a backup, keeping the source's time; refused onto the open slot), `CloseSlot`, and
  `SlotTime(name)`, when it was last saved in Unix seconds, shown against `UnixNow()` ("2 hours
  ago") or with `FormatDate(seconds, "YYYY-MM-DD hh:mm")`. Slot names are 1 to 32 letters,
  digits, `-` and `_`, and case does not count, so they are not for showing: keep a name the
  player gave as a value.
- **`Saves.SetPlayer(key)`**, a game with player profiles: the slot calls then reach that
  player's slots alone, in a folder of their own; the global store stays the one every player
  shares, where the game keeps its list of players. The key is the game's own for the player, by
  the slot names' rule (a GUID without its dashes fits; a server's ids do not belong in it), and
  `""` returns to the slots outside any player. A switch writes the open slot and lets go of every
  slot store and read, so nothing of one player's reaches another's menu. It answers false, and
  keeps the player it had, when the saves folder is too deep for the player's files to open
  (Windows' 260 characters), so the game can say so when the profile is chosen. `Player()` is the
  key set now, `Players(names)` fills an `array<string>` with every player with slots,
  `DeletePlayer(key)` removes one (never the one set), and `CopySlotFromPlayer(fromPlayer, from,
  to)` takes a slot into the player set now (`""` for a slot made before the game had players).
- Two copies of the game running at once (two play-in-editor instances) share the global store: a
  write keeps the values the other copy changed since. A slot is one playthrough's and is written
  whole; a copy that saves over a slot another copy saved since warns.

A store handed out is the game's to hand on: the dialogue plugin keeps its flags in the store it
is given (`Dialogue.UseSave(store)`), never one it picks. A store held after its slot is closed,
deleted or replaced reaches nothing (`IsValid()` is false): its reads give their fallbacks and its
writes go nowhere.

- `Has`, `Remove` and `Clear` do what they say on the store. A value read as another kind than it
  was written answers the fallback, except that an int reads as a float.
- A list of numbers (a recorded run, a ghost) is saved and read whole:
  `save.SetFloats("ghost.Course1", samples)` and `save.GetFloats("ghost.Course1", samples)`,
  which fills the array and answers false, leaving it empty, when there is no list under that
  key. A list does not read as a number through `GetFloat`.
- The run writes what changed when it ends and when the application goes to the background. Call
  `Flush()` on a store (or `Saves.Flush()` for all of them) at the moment that matters (a level
  clear, leaving a settings screen) so a crash or a forced quit loses nothing.
- The player keeps the game's saves (a `<project>.saves` folder: `global.save.xml` and a file per
  slot) in the user's data directory; a Game tab keeps its own in the project's ignored `Editor/`
  folder, so testing never touches a player's saves.
- The player's control bindings and audio bus volumes are kept by the engine; a game does not
  need to save them.

## Web requests

The `Http` service reaches web services: a leaderboard, a news feed, the game's own server. A
request answers by calling its handler on the game's thread a frame or more later, with the
status, the body text, and an error (empty when a response came):

```
void onScores(int status, const string &in body, const string &in error) { ... }
Http.Get("https://example.com/scores", HttpHandler(this.onScores));
Http.Post("https://example.com/scores", "application/json", "{\"score\":9}", HttpHandler(this.onSaved));
```

- `Http.Request(method, url, headers, body, handler)` takes any method; `headers` is
  `"Name: value"` lines. Each call returns an id for `Http.Cancel(id)`, whose handler is then
  never called.
- A 404 or a 500 is a response (status set, `error` empty). Status 0 means none came, and
  `error` says why: no network, a timeout (30 s), a certificate not trusted.
- `https` checks the server's certificate against the system's trusted roots. Bodies are text.
- In a browser build the browser makes the request: a server on another origin must send CORS
  headers, or the request fails without a reason the game can see.
- Requests stop with the run: a handler is never called after its script has stopped.

## Graphics quality

The `RenderQuality` service is an options menu's graphics setting: the quality levels the game
offers (its project's Render Quality assets, in the project's order), the one it plays at, and a
switch:

```
for (int i = 0; i < RenderQuality.Count(); i++) addStep(RenderQuality.Label(i));
string current = RenderQuality.Current();
RenderQuality.Set("Low"); // false for a label the game does not offer
```

- A level is named by its asset's `label`. `Current()` is empty when the game plays at the
  engine's own level (it lists none).
- `Set` switches at once, and the player keeps the choice: the next run starts at it, ahead of
  the export preset's level and the project's. A level the project no longer lists is ignored
  then. A game does not need to save it.
- In the editor's Game tab, `Set` picks the level in the tab's quality dropdown, for the session.

## Frame rate

The `Display` service is an options menu's frame rate setting: the present modes the window takes,
by name (`vsync`, which waits for the display, then `mailbox` and `immediate`, which do not; with
`immediate` the picture may tear), the one it presents in, and a switch:

```
array<string> modes;
Display.PresentModes(modes);
string current = Display.PresentMode();
Display.SetPresentMode("mailbox"); // false for a mode not offered, or one the window refused
```

- The game starts in the project's Present mode (Project Settings, Display), and `SetPresentMode`
  switches at once. The player keeps the choice: the next run starts in it. A game does not need to
  save it.
- In the editor's Game tab a choice lasts the session; nothing presents in it, since the tab draws
  in the editor's windows, which present as the editor's Preferences say.
- A run that offers none lists none, reads an empty name and refuses a set.

## Editor properties

A property is a field with an annotation, `[default, "description"]` in front of its
declaration; a field without one is plain state, whatever its access. The editor shows each
property with its description as the tooltip and saves per instance values over the default.

```
[4.0, "Units per second"]            float speed;
[3, "Lives at the start"]            int lives;
[true]                               bool armed;
["Hero", "Shown over the head"]      string title;
[(1, 0, 0, 1)]                       Color tint;
[(0, 1.5, 0), "Where to aim"]        Float3 aimOffset;
[null, "What to follow"]             Entity target;
["asset:AudioClip", "Played on a hit"] Guid hitSound;
```

- The first token is the default: a number, `true` or `false`, a quoted string, a
  `(r, g, b[, a])` or `(x, y, z)` list, or `null`. A quoted second token is the description.
- Types: float, int, bool, string, Color, Float3, Entity, and Guid tagged `"asset:<Type>"`
  for a reference to an asset of that type. An annotated field of any other type fails the
  cook, naming the field.
- The annotation's default is what applies, so leave the field without an initialiser.
- A bare `replicated` after the default and description keeps the property the same on
  every peer of a networked game: `[0, "What the guest is doing", replicated] int activity;`.
  The host sends a networked entity's live value and clients write it in. Any other bare
  word fails the cook, as does a replicated Entity or asset reference (it means nothing on
  another machine).

## Behaviors in native code

A behavior can be Beef code in a plugin of the project (its Engine part), with no script language
at all. The class derives from `RunBehavior`, `SceneBehavior` or `EntityBehavior`
(`Sedulous.Engine.Behavior`), is marked `[NativeBehavior]` and has a constructor taking nothing.
Its handlers are its methods named as a script's are with the first letter raised (`OnStart`,
`OnUpdate`, `OnHit` for the `Hit` event, `OnPing` for the `Ping` message), and its properties the
fields it marks `[BehaviorProperty]`, named as a script's with the first letter lowered (`Height`
is `height`). Numbers reach a handler as the types it declares.

```
[NativeBehavior]
class Bobber : EntityBehavior
{
	[BehaviorProperty, Description("Metres from the middle to either end")]
	public float Height = 0.25f;

	public void OnUpdate(float deltaTime)
	{
		var local = Scene.GetLocalTransform(Entity);
		// ... move it
		Scene.SetLocalTransform(Entity, local);
	}
}
```

- A property's type is a number, a bool, a String, a Color, a Float3, an EntityHandle, or a Guid
  naming an asset of the type it gives (`[BehaviorProperty("AudioClip")] public Guid HitSound;`);
  `[BehaviorProperty("", true)]` replicates it. A marked field of another type fails the cook,
  naming it. A field without the mark is the class's own: never written from outside.
- An entity behavior reads its entity and its scene (`Entity`, `Scene`), a scene behavior its
  scene. `FindService<T>()` reaches the run's services, as a script reaches a facade.
  `Fault(reason)` disables it as a script error disables a script's, the reason logged.
- The project's code provides it once its plugin is built in: it is picked for an entity, a scene
  or the project as a script is, by its full name (`MyGame.Bobber`).
- Two differences from a script: the plugins are built into the editor and the player, so a
  changed class needs them rebuilt, and a crash in one is a crash, though the report names it
  (`In: Bobber.onUpdate on 'cube'`). Scripts do not see native classes by name; they reach them
  through messages and events.

## Working through the MCP tools

- `script_api`: the live bound API. Read it before writing code.
- `script_create` seeds the starter of a kind of behavior (`kind`: entity, scene or run);
  `script_validate` is the loop; scripts are
  project assets, imported and cooked like any other (see Assets.md).
- Coroutines: a handler may `yield()` and continue on a later tick.
- A scene page's Simulate (`simulate_start`) runs that scene's behaviors and scene behavior as a
  run of its own, one per page: their own runtime, coroutine clock and `Gui` root. What they push
  on screen draws over the page's viewport (and so in `viewport_screenshot`), and goes when the
  Simulate stops. It runs no run behavior and has no save of its own; test those with play in
  editor.

## Gotchas

- `script_validate` compiles; it does not run, and neither does the cook. A global variable's
  initialiser runs when the game loads the script, so one that faults fails that load, not the
  cook; keep it to plain values.
- A call into script (a handler, a constructor, a coroutine's run between its waits, a global's
  initialiser) that runs past 5 s is stopped with an error that fails that call, not the game,
  and recursion that never ends fails its call at 20000 nested calls ("Stack overflow").
- `#include "<path>"` resolves against the file that includes it (`#include "Lib/Math.as"` in
  `Scripts/Player.as` is `Scripts/Lib/Math.as`), and never outside the project's sources. An
  included file is part of every script that includes it: editing it recooks them, and an error
  in it names it.
- A plain field is not a property: if the inspector does not show a field, it has no
  annotation.
- Some engine fields are read only on purpose (a network identity's `Authority` and `Id`):
  a script reads them, and an assignment fails to compile, since no setter exists.
- A struct-valued field or property (a light's `Color`, a `Float3`) reads as a copy, as a C#
  struct does: `light.Color = c` writes the light, and `light.Color.R = 0.5f` does not compile,
  since it would change the copy. Copy, change and write back: `Color c = light.Color; c.R =
  0.5f; light.Color = c;`. A local declared from one is a copy and stays apart.
