using System;
using Sedulous.Core;
using Sedulous.Core.Serialization;

namespace Particles;

/// Texture sheet animation: which cell of a grid a particle shows.
///
/// Sedulous carried the vertex fields for this and never populated them, so this is the half
/// that was missing rather than a new idea.
[Reflect(.Type | .NonStaticFields | .DefaultConstructor)]
struct FlipbookSettings
{
	public bool Enabled = false;
	[Range(1, 64, 1)]
	public int32 Columns = 1;
	[Range(1, 64, 1)]
	public int32 Rows = 1;
	/// Frames per second, when the sheet is NOT swept over the lifetime.
	[DisplayName("Frame Rate"), VisibleWhen("OverLifetime=0")]
	public float Fps = 0.0f;
	/// Whether the whole sheet is swept once across the particle's life, rather than looped
	/// at a rate. Sweeping is what an explosion wants; looping is what a flame wants.
	[Description("The whole sheet once over a particle's life; off, at its frame rate")]
	public bool OverLifetime = true;
	public int32 StartFrame = 0;
	/// Whether each particle starts on a cell of its own, at random, counted on from StartFrame:
	/// a field of flames that do not flicker in step.
	[DisplayName("Random Start"), Description("Each particle starts on a random cell")]
	public bool RandomStart = false;

	public this() {}

	public int32 FrameCount => Columns * Rows;

	/// A single frame is not an animation, so it is not active.
	public bool IsActive => Enabled && (FrameCount > 1);

	/// The sub rectangle for a particle: the corner in the first two components and the size
	/// in the last two. `start` is the particle's own start, as a share of the sheet in [0, 1)
	/// (nought without RandomStart).
	public Float4 FrameUV(float lifeRatio, float age, float start = 0.0f)
	{
		let count = FrameCount;
		var frame = OverLifetime ? (int32)(lifeRatio * (float)count) : (int32)(age * Fps);
		frame += StartFrame + (int32)(start * (float)count);
		// Twice, so a negative start frame wraps forward rather than staying negative.
		frame = ((frame % count) + count) % count;

		let column = frame % Columns;
		let row = frame / Columns;
		let sx = 1.0f / (float)Columns;
		let sy = 1.0f / (float)Rows;
		return .((float)column * sx, (float)row * sy, sx, sy);
	}

	/// In the effect's `layout` (ParticleEffectSerialization.cLayout): RandomStart from 7.
	public void Serialize(ISerializer ar, uint32 layout = ParticleEffectSerialization.cLayout) mut
	{
		SerializeValue(ar, "enabled", ref Enabled);
		SerializeValue(ar, "columns", ref Columns);
		SerializeValue(ar, "rows", ref Rows);
		SerializeValue(ar, "fps", ref Fps);
		SerializeValue(ar, "overLifetime", ref OverLifetime);
		SerializeValue(ar, "startFrame", ref StartFrame);
		if (layout >= 7)
			SerializeValue(ar, "randomStart", ref RandomStart);
	}
}
