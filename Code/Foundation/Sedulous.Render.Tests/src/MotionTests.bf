using System;
using Sedulous.Materials;
using Sedulous.Render;
using Sedulous.Shaders;

namespace Sedulous.Render.Tests;

/// Motion vectors: the forward pipeline asks for its NO_MOTION variant when nothing in the view
/// reads them (no TAA, temporal SSR or SSGI), and always in the colour only transparent pass,
/// which writes none; the G-buffer pass of a view with a temporal effect keeps them.
class MotionTests
{
	private static bool NoMotion(Material material, bool needsMotion)
	{
		var context = RenderRecordContext();
		context.NeedsMotion = needsMotion;
		let item = scope MeshRenderData();
		item.Material = material;
		let config = MeshRenderer.ConfigFor(item, material, context);
		return config.ShaderFlags.HasFlag(.NoMotion);
	}

	[Test]
	public static void TheForwardPipelineWritesMotionOnlyForAViewThatReadsIt()
	{
		let opaque = MaterialPresets.CreatePbr("opaque");
		defer delete opaque;
		let masked = MaterialPresets.CreatePbr("masked");
		defer delete masked;
		masked.Pipeline.BlendMode = .Masked;
		let blended = MaterialPresets.CreatePbr("blended");
		defer delete blended;
		blended.Pipeline.BlendMode = .AlphaBlend;

		// A view with a temporal effect: the G-buffer pass writes motion; the transparent pass
		// has no motion target and never does.
		Test.Assert(!NoMotion(opaque, true));
		Test.Assert(!NoMotion(masked, true));
		Test.Assert(!NoMotion(null, true), "the built-in forward");
		Test.Assert(NoMotion(blended, true));

		// A view nothing reads motion in: none, in every pass.
		Test.Assert(NoMotion(opaque, false));
		Test.Assert(NoMotion(masked, false));
		Test.Assert(NoMotion(null, false));
		Test.Assert(NoMotion(blended, false));

		// The flag names its #define, so a stage's variants line can declare it.
		Test.Assert(ShaderFlagNames.FlagFromName("NO_MOTION") == .NoMotion);
	}
}
