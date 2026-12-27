using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.Logging;
using Sedulous.Core.Serialization;
using Sedulous.Scene;

namespace Sedulous.Sequence;

/// The kinds that move a part without keying a property: show and hide it, turn it toward another
/// part, shake it on top of what else moves it. They play after the property tracks, so a look or
/// a shake lands on the place and turn the keys set, and before the camera cuts.
static class MotionTrackOrder
{
	public const int32 ShowHide = 100;
	public const int32 LookAt = 200;
	public const int32 Shake = 300;
}

/// The entity shown or hidden from a time on.
[Reflect(.All)]
class ShowHideKey
{
	[DisplayName("Time")]
	public float Time = 0.0f;
	[DisplayName("Shown")]
	public bool Shown = true;

	public this() {}

	public this(float time, bool shown)
	{
		Time = time;
		Shown = shown;
	}
}

/// Shows or hides its part (the entity's active flag) from each key's time on; before the first
/// key the entity is as it was. A restoring finish puts back what it was.
[DisplayName("Show/Hide")]
[Reflect(.All)]
class ShowHideSequenceTrack : SequenceTrack
{
	/// By time.
	[DisplayName("Keys")]
	public List<ShowHideKey> Keys = new .() ~ DeleteContainerAndItems!(_);

	public override float Duration => Keys.IsEmpty ? 0.0f : Keys.Back.Time;
	public override int32 Order => MotionTrackOrder.ShowHide;

	// === Editing: one channel of keys ===

	public override int KeyChannelCount => 1;

	public override void GetKeyChannelName(int channel, String outName) => outName.Append("shown");

	public override void GetKeyTimes(int channel, List<float> outTimes)
	{
		outTimes.Clear();
		for (let key in Keys)
			outTimes.Add(key.Time);
	}

	public override void MoveKeys(int channel, Span<int> keys, float delta, List<int> moved)
	{
		let times = scope List<float>();
		GetKeyTimes(channel, times);
		let order = scope List<int>();
		SequenceKeys.MoveInTime(times, keys, delta, order, moved);
		SequenceKeys.Reorder(Keys, order);
		for (int i < times.Count)
			Keys[i].Time = times[i];
	}

	public override void DeleteKeys(int channel, Span<int> keys)
	{
		for (int i = Keys.Count - 1; i >= 0; i--)
		{
			if (!SequenceKeys.Contains(keys, i))
				continue;
			delete Keys[i];
			Keys.RemoveAt(i);
		}
	}

	/// A new key flips what the keys say at its time, the first hiding, so keying twice hides then
	/// shows.
	public override int InsertKey(int channel, float time)
	{
		let at = Math.Max(0.0f, time);
		int index = 0;
		while ((index < Keys.Count) && (Keys[index].Time <= at))
			index++;
		let shown = (index != 0) && !Keys[index - 1].Shown;
		Keys.Insert(index, new .(at, shown));
		return index;
	}

	public override Object KeyFields(int channel, int key) => ((channel == 0) && (key >= 0) && (key < Keys.Count)) ? Keys[key] : null;

	/// What the keys say at `time`: -1 before the first, else 0 hidden or 1 shown.
	public int ShownAt(float time)
	{
		int shown = -1;
		for (let key in Keys)
		{
			if (key.Time > time)
				break;
			shown = key.Shown ? 1 : 0;
		}
		return shown;
	}

	public override SequenceTrackRunner Begin(SequenceTrackContext context)
	{
		if (context.Scene == null)
			return null;
		return new ShowHideRunner(this, context.Scene, context.Entity);
	}

	/// The keys as parallel lists (time, shown).
	public override void Serialize(ISerializer ar)
	{
		base.Serialize(ar);
		let reading = ar.Mode == .Read;
		let times = scope List<float>();
		let shown = scope List<bool>();
		if (!reading)
		{
			for (let key in Keys)
			{
				times.Add(key.Time);
				shown.Add(key.Shown);
			}
		}
		ar.Key("keyTime");
		SerializeList(ar, times);
		ar.Key("keyShown");
		SerializeList(ar, shown);
		if (reading)
		{
			ClearAndDeleteItems!(Keys);
			for (int i < Math.Min(times.Count, shown.Count))
				Keys.Add(new .(times[i], shown[i]));
		}
	}

	private class ShowHideRunner : SequenceTrackRunner
	{
		/// BORROWED, both.
		private ShowHideSequenceTrack mTrack;
		private Sedulous.Scene.Scene mScene;
		private EntityHandle mEntity;
		private bool mWas;
		private bool mWrote;

		public this(ShowHideSequenceTrack track, Sedulous.Scene.Scene scene, EntityHandle entity)
		{
			mTrack = track;
			mScene = scene;
			mEntity = entity;
			mWas = scene.IsActive(entity);
		}

		public override void Evaluate(SequenceStep step)
		{
			let shown = mTrack.ShownAt(step.Time);
			if ((shown < 0) && !mWrote)
				return;
			mScene.SetActive(mEntity, (shown < 0) ? mWas : (shown == 1));
			mWrote = true;
		}

		public override void Release(bool restore)
		{
			if (restore && mWrote && mScene.IsValid(mEntity))
				mScene.SetActive(mEntity, mWas);
		}
	}
}

/// A span in which a look-at track's part faces another part.
[Reflect(.All)]
class LookAtSection
{
	[DisplayName("Start")]
	public float Start = 0.0f;
	[DisplayName("Duration")]
	public float Duration = 1.0f;
	/// The part looked at, by its name in the sequence.
	[DisplayName("Target")]
	public String Target = new .() ~ delete _;

	public this() {}

	public this(float start, float duration, StringView target)
	{
		Start = start;
		Duration = duration;
		Target.Set(target);
	}
}

/// Turns its part to face another part of the sequence for each section: the entity's forward,
/// minus Z as a camera looks, toward the target's place, upright. Between sections the turn the
/// other tracks gave it stands; a restoring finish puts back the turn it had.
[DisplayName("Look At")]
[Reflect(.All)]
class LookAtSequenceTrack : SequenceTrack
{
	/// By start.
	[DisplayName("Sections")]
	public List<LookAtSection> Sections = new .() ~ DeleteContainerAndItems!(_);

	public override float Duration
	{
		get
		{
			var last = 0.0f;
			for (let section in Sections)
				last = Math.Max(last, section.Start + section.Duration);
			return last;
		}
	}

	public override int32 Order => MotionTrackOrder.LookAt;

	// === Editing: each look a section ===

	public override int SectionCount => Sections.Count;

	public override void GetSection(int index, out float start, out float length, String outLabel)
	{
		let valid = index < Sections.Count;
		start = valid ? Sections[index].Start : 0.0f;
		length = valid ? Sections[index].Duration : 0.0f;
		outLabel.Append("Look at");
		if (valid && !Sections[index].Target.IsEmpty)
			outLabel.AppendF(" {}", Sections[index].Target);
	}

	public override void SetSection(int index, float start, float length)
	{
		if (index >= Sections.Count)
			return;
		Sections[index].Start = Math.Max(0.0f, start);
		Sections[index].Duration = Math.Max(0.0f, length);
	}

	public override void RemoveSection(int index)
	{
		if (index >= Sections.Count)
			return;
		delete Sections[index];
		Sections.RemoveAt(index);
	}

	/// A second's look at `time`, at no one yet: the inspector names the target.
	public override int AddSection(float time)
	{
		int at = 0;
		while ((at < Sections.Count) && (Sections[at].Start <= time))
			at++;
		Sections.Insert(at, new .(Math.Max(0.0f, time), 1.0f, ""));
		return at;
	}

	/// The section running at `time`, its end included; null between sections.
	public LookAtSection SectionAt(float time)
	{
		for (let section in Sections)
		{
			if ((time >= section.Start) && (time <= section.Start + section.Duration))
				return section;
		}
		return null;
	}

	/// The turn whose forward (minus Z) points along `direction`, upright: yaw about Y, then pitch
	/// about X. Identity for no direction.
	public static Quaternion Facing(Float3 direction)
	{
		let length = Length(direction);
		if (length < 1e-6f)
			return .Identity;
		let d = direction / length;
		return FromYawPitchRoll(Atan2(-d.X, -d.Z), Asin(Clamp(d.Y, -1.0f, 1.0f)), 0.0f);
	}

	public override SequenceTrackRunner Begin(SequenceTrackContext context)
	{
		if ((context.Scene == null) || (context.Play == null))
			return null;
		return new LookAtRunner(this, context.Scene, context.Entity, context.Play);
	}

	/// The sections as parallel lists (start, duration, target).
	public override void Serialize(ISerializer ar)
	{
		base.Serialize(ar);
		let reading = ar.Mode == .Read;
		let starts = scope List<float>();
		let durations = scope List<float>();
		let targets = scope List<String>();
		defer { ClearAndDeleteItems!(targets); }
		if (!reading)
		{
			for (let section in Sections)
			{
				starts.Add(section.Start);
				durations.Add(section.Duration);
				targets.Add(new .(section.Target));
			}
		}
		ar.Key("sectionStart");
		SerializeList(ar, starts);
		ar.Key("sectionDuration");
		SerializeList(ar, durations);
		ar.Key("sectionTarget");
		SerializeList(ar, targets);
		if (reading)
		{
			ClearAndDeleteItems!(Sections);
			for (int i < Math.Min(starts.Count, Math.Min(durations.Count, targets.Count)))
				Sections.Add(new .(starts[i], durations[i], targets[i]));
		}
	}

	private class LookAtRunner : SequenceTrackRunner
	{
		/// BORROWED, all three.
		private LookAtSequenceTrack mTrack;
		private Sedulous.Scene.Scene mScene;
		private SequencePlay mPlay;
		private EntityHandle mEntity;
		private Quaternion mWas;
		/// The targets already said to be missing.
		private HashSet<String> mWarned = new .() ~ DeleteContainerAndItems!(_);
		private bool mWrote;

		public this(LookAtSequenceTrack track, Sedulous.Scene.Scene scene, EntityHandle entity, SequencePlay play)
		{
			mTrack = track;
			mScene = scene;
			mEntity = entity;
			mPlay = play;
			mWas = scene.GetLocalTransform(entity).Rotation;
		}

		public override void Evaluate(SequenceStep step)
		{
			let section = mTrack.SectionAt(step.Time);
			if (section == null)
				return;
			let target = mPlay.BoundEntity(section.Target);
			if (!target.IsAssigned || !mScene.IsValid(target))
			{
				if (!mWarned.ContainsAlt<StringView>(section.Target))
				{
					mWarned.Add(new .(section.Target));
					GlobalLog(.Warning, "Sequence: look-at track '{}' has no entity for '{}', so it turns nothing", mTrack.Name, section.Target);
				}
				return;
			}
			let world = Facing(mScene.GetWorldPosition(target) - mScene.GetWorldPosition(mEntity));
			let parent = mScene.GetParent(mEntity);
			var local = mScene.GetLocalTransform(mEntity);
			local.Rotation = parent.IsAssigned ? (Inverse(mScene.GetWorldRotation(parent)) * world) : world;
			mScene.SetLocalTransform(mEntity, local);
			mWrote = true;
		}

		public override void Release(bool restore)
		{
			if (!restore || !mWrote || !mScene.IsValid(mEntity))
				return;
			var local = mScene.GetLocalTransform(mEntity);
			local.Rotation = mWas;
			mScene.SetLocalTransform(mEntity, local);
		}
	}
}

/// A span of a shake: how far and how fast its part trembles.
[Reflect(.All)]
struct ShakeSection
{
	[DisplayName("Start")]
	public float Start = 0.0f;
	[DisplayName("Duration")]
	public float Duration = 0.5f;
	/// The largest move along each axis, in the parent's units.
	[DisplayName("Amplitude")]
	public Float3 Amplitude = .(0.1f, 0.1f, 0.0f);
	/// The largest turn about each axis.
	[DisplayName("Rotation (degrees)")]
	public Float3 RotationDegrees = .(1.0f, 1.0f, 0.5f);
	/// Trembles a second.
	[DisplayName("Frequency")]
	public float Frequency = 18.0f;

	public this() {}

	public this(float start, float duration, Float3 amplitude, Float3 rotationDegrees, float frequency)
	{
		Start = start;
		Duration = duration;
		Amplitude = amplitude;
		RotationDegrees = rotationDegrees;
		Frequency = frequency;
	}
}

/// Shakes its part (a camera, most often) for each section: a tremble on top of the place and turn
/// everything else gave it, strongest at the section's start and gone by its end. The shake is
/// taken off before the next one goes on, unless something else moved the part in between, so a
/// behavior or a keyed track keeps driving it underneath.
[DisplayName("Shake")]
[Reflect(.All)]
class ShakeSequenceTrack : SequenceTrack
{
	/// By start.
	[DisplayName("Sections")]
	public List<ShakeSection> Sections = new .() ~ delete _;

	public override float Duration
	{
		get
		{
			var last = 0.0f;
			for (let section in Sections)
				last = Math.Max(last, section.Start + section.Duration);
			return last;
		}
	}

	public override int32 Order => MotionTrackOrder.Shake;

	// === Editing: each shake a section ===

	public override int SectionCount => Sections.Count;

	public override void GetSection(int index, out float start, out float length, String outLabel)
	{
		let valid = index < Sections.Count;
		start = valid ? Sections[index].Start : 0.0f;
		length = valid ? Sections[index].Duration : 0.0f;
		outLabel.Append(Name.IsEmpty ? "Shake" : Name);
	}

	public override void SetSection(int index, float start, float length)
	{
		if (index >= Sections.Count)
			return;
		Sections[index].Start = Math.Max(0.0f, start);
		Sections[index].Duration = Math.Max(0.0f, length);
	}

	public override void RemoveSection(int index)
	{
		if (index < Sections.Count)
			Sections.RemoveAt(index);
	}

	/// A shake of the default strength at `time`.
	public override int AddSection(float time)
	{
		int at = 0;
		while ((at < Sections.Count) && (Sections[at].Start <= time))
			at++;
		var section = ShakeSection();
		section.Start = Math.Max(0.0f, time);
		Sections.Insert(at, section);
		return at;
	}

	/// Two sines a little apart, so the tremble never settles into a pattern.
	private static float Wave(float phase, float offset) => (Sin(phase + offset) + 0.5f * Sin(2.3f * phase + offset * 2.0f)) / 1.5f;

	/// The tremble at `time`: a move and a turn, none outside every section. Three waves a little
	/// apart per axis, faded from full at the section's start to none at its end.
	public void ShakeAt(float time, out Float3 move, out Quaternion turn)
	{
		move = .Zero;
		turn = .Identity;
		for (let section in Sections)
		{
			let into = time - section.Start;
			if ((into < 0.0f) || (into > section.Duration) || (section.Duration <= 0.0f))
				continue;
			let fade = 1.0f - into / section.Duration;
			let phase = TwoPi * section.Frequency * into;
			let wave = Float3(Wave(phase, 0.0f), Wave(phase * 1.13f, 1.7f), Wave(phase * 0.91f, 3.1f));
			move += section.Amplitude * wave * fade;
			turn = FromYawPitchRoll(DegreesToRadians(section.RotationDegrees.Y * wave.Z * fade),
				DegreesToRadians(section.RotationDegrees.X * wave.X * fade),
				DegreesToRadians(section.RotationDegrees.Z * wave.Y * fade)) * turn;
		}
	}

	public override SequenceTrackRunner Begin(SequenceTrackContext context)
	{
		if (context.Scene == null)
			return null;
		return new ShakeRunner(this, context.Scene, context.Entity);
	}

	/// The sections as parallel lists (start, duration, amplitude, rotation, frequency).
	public override void Serialize(ISerializer ar)
	{
		base.Serialize(ar);
		let reading = ar.Mode == .Read;
		let starts = scope List<float>();
		let durations = scope List<float>();
		let amplitudes = scope List<Float3>();
		let rotations = scope List<Float3>();
		let frequencies = scope List<float>();
		if (!reading)
		{
			for (let section in Sections)
			{
				starts.Add(section.Start);
				durations.Add(section.Duration);
				amplitudes.Add(section.Amplitude);
				rotations.Add(section.RotationDegrees);
				frequencies.Add(section.Frequency);
			}
		}
		ar.Key("sectionStart");
		SerializeList(ar, starts);
		ar.Key("sectionDuration");
		SerializeList(ar, durations);
		ar.Key("sectionAmplitude");
		SerializeList(ar, amplitudes);
		ar.Key("sectionRotation");
		SerializeList(ar, rotations);
		ar.Key("sectionFrequency");
		SerializeList(ar, frequencies);
		if (reading)
		{
			Sections.Clear();
			let count = Math.Min(Math.Min(starts.Count, durations.Count), Math.Min(amplitudes.Count, Math.Min(rotations.Count, frequencies.Count)));
			for (int i < count)
				Sections.Add(.(starts[i], durations[i], amplitudes[i], rotations[i], frequencies[i]));
		}
	}

	private class ShakeRunner : SequenceTrackRunner
	{
		/// BORROWED, both.
		private ShakeSequenceTrack mTrack;
		private Sedulous.Scene.Scene mScene;
		private EntityHandle mEntity;
		private bool mShaking;
		/// The part as this runner's shake left it, and the shake it put on.
		private Transform mLeft;
		private Float3 mMove;
		private Quaternion mTurn;

		public this(ShakeSequenceTrack track, Sedulous.Scene.Scene scene, EntityHandle entity)
		{
			mTrack = track;
			mScene = scene;
			mEntity = entity;
		}

		public override void Evaluate(SequenceStep step)
		{
			let under = TakeOff();
			mTrack.ShakeAt(step.Time, let move, let turn);
			if ((move == Float3.Zero) && SameRotation(turn, .Identity))
				return;
			var shaken = under;
			shaken.Position = under.Position + move;
			shaken.Rotation = turn * under.Rotation;
			mScene.SetLocalTransform(mEntity, shaken);
			mShaking = true;
			mLeft = shaken;
			mMove = move;
			mTurn = turn;
		}

		/// A shake leaves nothing behind, whatever the finish.
		public override void Release(bool restore)
		{
			if (mScene.IsValid(mEntity))
				TakeOff();
		}

		private static bool SameRotation(Quaternion a, Quaternion b) => (a.X == b.X) && (a.Y == b.Y) && (a.Z == b.Z) && (a.W == b.W);

		/// The part without this runner's shake: its place and its turn each put back when still as
		/// the shake left them, and as they are when something else has set them since, which wrote
		/// over the shake. Apart, so a behavior that sets only the place leaves the shake's turn to
		/// take off.
		private Transform TakeOff()
		{
			let now = mScene.GetLocalTransform(mEntity);
			if (!mShaking)
				return now;
			mShaking = false;
			var under = now;
			if (now.Position == mLeft.Position)
				under.Position = now.Position - mMove;
			if (SameRotation(now.Rotation, mLeft.Rotation))
				under.Rotation = Inverse(mTurn) * now.Rotation;
			mScene.SetLocalTransform(mEntity, under);
			return under;
		}
	}
}
