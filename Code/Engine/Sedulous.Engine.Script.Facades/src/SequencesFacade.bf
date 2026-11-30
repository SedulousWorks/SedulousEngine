using System;
using Sedulous.Core;
using Sedulous.Scene;
using Sedulous.Script;
using Sedulous.Engine.Sequence;

namespace Sedulous.Engine.Script.Facades;

/// `scene.Sequences`: starting the scene's sequences.
[Scriptable, SceneFacade("Sequences")]
class SequencesFacade : SceneFacade
{
	private SequenceSystem System => Scene.GetSystem<SequenceSystem>();

	/// Starts the sequence asset `sequence` and returns its play, already at time 0; it ends as
	/// "release" (what it moved stays where it is). For a sequence with no parts to fill: a part
	/// bound after the start misses time 0, so one with parts is made, bound, then started (Make).
	[Scriptable]
	public SequencePlay Play(Guid sequence) => Play(sequence, "release");

	/// The same, ending as `finish`: "release", "hold" (everything stays as its last frame left it
	/// until Stop()) or "restore" (every value it changed goes back).
	[Scriptable]
	public SequencePlay Play(Guid sequence, StringView finish)
	{
		let system = System;
		if (system == null)
			return .();
		let play = Make(sequence, finish);
		play.Start();
		return play;
	}

	/// Makes a play of the sequence asset `sequence` that waits for its parts: Bind them, then
	/// Start() starts it at time 0 with them filled. It ends as "release".
	[Scriptable]
	public SequencePlay Make(Guid sequence) => Make(sequence, "release");

	/// The same, ending as `finish` ("release", "hold" or "restore").
	[Scriptable]
	public SequencePlay Make(Guid sequence, StringView finish)
	{
		let system = System;
		if (system == null)
			return .();
		return .(Scene, system.Make(sequence, SequenceSystem.ParseFinish(finish)));
	}

	/// The play `entity`'s Sequence component is running, or an ended one when it runs none.
	[Scriptable]
	public SequencePlay Of(EntityHandle entity)
	{
		let components = Scene.GetSystem<SequenceComponentManager>();
		let component = (components != null) ? components.Get(entity) : null;
		if ((component == null) || (component.PlayId == 0))
			return .();
		return .(Scene, component.PlayId);
	}

	/// Ends every play in the scene (a skip).
	[Scriptable]
	public void StopAll() => System?.StopAll();
}
