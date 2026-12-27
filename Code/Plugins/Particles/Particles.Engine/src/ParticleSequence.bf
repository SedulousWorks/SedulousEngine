using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.Logging;
using Sedulous.Core.Serialization;
using Sedulous.Scene;
using Sedulous.Sequence;

namespace Particles;

/// A span in which a particle track's effect plays.
[Reflect(.All)]
struct ParticleSequenceSection
{
	[DisplayName("Start")]
	public float Start;
	[DisplayName("Duration")]
	public float Duration;

	public this(float start, float duration)
	{
		Start = start;
		Duration = duration;
	}
}

/// Plays its part's particle effect for each section: started fresh as a section begins and
/// stopped as it ends, so what is alive then finishes out. A part with no particle effect is
/// skipped and said.
[DisplayName("Particles")]
[Reflect(.All)]
class ParticleSequenceTrack : SequenceTrack
{
	/// After the motion kinds (the effect starts where its part has been put), before the cuts.
	public const int32 cOrder = 400;

	/// By start.
	[DisplayName("Plays")]
	public List<ParticleSequenceSection> Sections = new .() ~ delete _;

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

	public override int32 Order => cOrder;

	// === Editing: each play a section ===

	public override int SectionCount => Sections.Count;

	public override void GetSection(int index, out float start, out float length, String outLabel)
	{
		start = (index < Sections.Count) ? Sections[index].Start : 0.0f;
		length = (index < Sections.Count) ? Sections[index].Duration : 0.0f;
		outLabel.Append(Name.IsEmpty ? "Particles" : Name);
	}

	public override void SetSection(int index, float start, float length)
	{
		if (index < Sections.Count)
			Sections[index] = .(Math.Max(0.0f, start), Math.Max(0.0f, length));
	}

	public override void RemoveSection(int index)
	{
		if (index < Sections.Count)
			Sections.RemoveAt(index);
	}

	/// A second's play at `time`.
	public override int AddSection(float time)
	{
		int at = 0;
		while ((at < Sections.Count) && (Sections[at].Start <= time))
			at++;
		Sections.Insert(at, ParticleSequenceSection(Math.Max(0.0f, time), 1.0f));
		return at;
	}

	/// The section running at `time`, its end excluded so back to back sections restart; -1
	/// between sections.
	public int SectionAt(float time)
	{
		for (int i < Sections.Count)
		{
			if ((time >= Sections[i].Start) && (time < Sections[i].Start + Sections[i].Duration))
				return i;
		}
		return -1;
	}

	public override SequenceTrackRunner Begin(SequenceTrackContext context)
	{
		let effects = (context.Scene != null) ? context.Scene.GetSystem<ParticleEffectComponentManager>() : null;
		if ((effects == null) || !effects.Has(context.Entity))
		{
			GlobalLog(.Warning, "Sequence: particle track '{}' is bound to an entity with no particle effect - skipped", Name);
			return null;
		}
		return new ParticleRunner(this, effects, context.Entity);
	}

	/// The sections as parallel lists (start, duration).
	public override void Serialize(ISerializer ar)
	{
		base.Serialize(ar);
		let reading = ar.Mode == .Read;
		let starts = scope List<float>();
		let durations = scope List<float>();
		if (!reading)
		{
			for (let section in Sections)
			{
				starts.Add(section.Start);
				durations.Add(section.Duration);
			}
		}
		ar.Key("sectionStart");
		SerializeList(ar, starts);
		ar.Key("sectionDuration");
		SerializeList(ar, durations);
		if (reading)
		{
			Sections.Clear();
			for (int i < Math.Min(starts.Count, durations.Count))
				Sections.Add(.(starts[i], durations[i]));
		}
	}

	/// Restarts the effect as a section begins and stops it as one ends.
	private class ParticleRunner : SequenceTrackRunner
	{
		/// BORROWED, both.
		private ParticleSequenceTrack mTrack;
		private ParticleEffectComponentManager mEffects;
		private EntityHandle mEntity;
		private int mPlaying = -1;

		public this(ParticleSequenceTrack track, ParticleEffectComponentManager effects, EntityHandle entity)
		{
			mTrack = track;
			mEffects = effects;
			mEntity = entity;
		}

		public override void Evaluate(SequenceStep step)
		{
			let section = mTrack.SectionAt(step.Time);
			if (section == mPlaying)
				return;
			if (section >= 0)
				mEffects.Restart(mEntity);
			else
				mEffects.Stop(mEntity);
			mPlaying = section;
		}

		/// An effect the play started stops, whatever the finish: what is alive finishes out.
		public override void Release(bool restore)
		{
			if ((mPlaying >= 0) && mEffects.Has(mEntity))
				mEffects.Stop(mEntity);
			mPlaying = -1;
		}
	}
}
