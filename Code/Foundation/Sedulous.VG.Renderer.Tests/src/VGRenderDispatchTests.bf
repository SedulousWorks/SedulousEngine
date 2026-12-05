using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Image;
using Sedulous.RHI;
using Sedulous.VG;
using Sedulous.VG.Renderer;

namespace Sedulous.VG.Renderer.Tests;

/// Dispatching a slice into a pass, and the cases where a command must be skipped rather
/// than drawn with the wrong pipeline.
class VGRenderDispatchTests
{
	private static ImageData White(uint8[4]* pixel) => new OwnedImageData(1, 1, .RGBA8,
		.(&(*pixel)[0], 4), .Linear);

	/// One quad, with a caller supplied command.
	private static void FillBatch(VGBatch batch, ImageData white, VGCommand command)
	{
		batch.Textures.Add(white);
		batch.Vertices.Add(VGVertex.Solid(.(0, 0), .Red));
		batch.Vertices.Add(VGVertex.Solid(.(10, 0), .Red));
		batch.Vertices.Add(VGVertex.Solid(.(10, 10), .Red));
		batch.Vertices.Add(VGVertex.Solid(.(0, 10), .Red));
		for (let index in scope uint32[](0, 1, 2, 0, 2, 3))
			batch.Indices.Add(index);

		var withGeometry = command;
		withGeometry.StartIndex = 0;
		withGeometry.IndexCount = 6;
		batch.Commands.Add(withGeometry);
	}

	/// Runs a prepared batch through a real pass encoder. What is being checked is that
	/// every command resolves to something drawable and nothing faults on the way.
	private static void Dispatch(RendererFixture fixture, VGBatch batch)
	{
		fixture.Renderer.BeginFrame(0);
		let slice = fixture.Renderer.Prepare(batch, 0, 800, 600);

		Test.Assert(fixture.Device.CreateCommandPool(.Graphics) case .Ok(var pool));
		defer fixture.Device.DestroyCommandPool(ref pool);
		Test.Assert(pool.CreateEncoder() case .Ok(let encoder));

		let pass = encoder.BeginRenderPass(.());
		fixture.Renderer.Render(pass, 800, 600, 0, slice);
		pass.End();
	}

	[Test]
	public static void AnOrdinaryBatchDispatches()
	{
		let fixture = scope RendererFixture();
		uint8[4] pixel = .(255, 255, 255, 255);
		let white = White(&pixel);
		defer delete white;

		let batch = scope VGBatch();
		FillBatch(batch, white, .());
		Dispatch(fixture, batch);
	}

	/// An invalid slice draws nothing rather than dispatching a zero length range.
	[Test]
	public static void AnInvalidSliceDrawsNothing()
	{
		let fixture = scope RendererFixture();

		Test.Assert(fixture.Device.CreateCommandPool(.Graphics) case .Ok(var pool));
		defer fixture.Device.DestroyCommandPool(ref pool);
		Test.Assert(pool.CreateEncoder() case .Ok(let encoder));

		let pass = encoder.BeginRenderPass(.());
		fixture.Renderer.Render(pass, 800, 600, 0, .());
		pass.End();
	}

	/// Every blend mode and draw mode resolves to a pipeline. A blend variant is built on
	/// first use, so this is also what exercises that path.
	[Test]
	public static void EveryModeResolvesToAPipeline()
	{
		let fixture = scope RendererFixture(false, true);
		uint8[4] pixel = .(255, 255, 255, 255);
		let white = White(&pixel);
		defer delete white;

		for (let blend in scope VGBlendMode[](.Normal, .Additive, .Multiply, .Screen))
		{
			for (let draw in scope VGDrawMode[](
				.Default, .DistanceField, .GradientRadial, .GradientConic, .BoxShadow))
			{
				var command = VGCommand();
				command.BlendMode = blend;
				command.DrawMode = draw;

				let batch = scope VGBatch();
				FillBatch(batch, white, command);
				Dispatch(fixture, batch);
			}
		}
	}

	/// WITHOUT the optional shaders, a distance field or gradient command falls back to the
	/// default pipeline rather than being dropped: the text would look wrong, but it draws.
	[Test]
	public static void AMissingOptionalPipelineFallsBackToTheDefault()
	{
		let fixture = scope RendererFixture();
		uint8[4] pixel = .(255, 255, 255, 255);
		let white = White(&pixel);
		defer delete white;

		var command = VGCommand();
		command.DrawMode = .DistanceField;

		let batch = scope VGBatch();
		FillBatch(batch, white, command);
		Dispatch(fixture, batch);
	}

	/// A box shadow with NO shadow shader is SKIPPED rather than falling back, which is
	/// where it differs from a distance field or a gradient.
	///
	/// The fallback is wrong here in a way it is not there: the default shader has no notion
	/// of the distance operand the quadrant quads carry, so it would paint them as flat
	/// colour over everything around the box. A missing shadow is better than a black square.
	[Test]
	public static void ABoxShadowWithoutItsShaderIsSkipped()
	{
		let fixture = scope RendererFixture();
		uint8[4] pixel = .(255, 255, 255, 255);
		let white = White(&pixel);
		defer delete white;

		var command = VGCommand();
		command.DrawMode = .BoxShadow;

		let batch = scope VGBatch();
		FillBatch(batch, white, command);
		Dispatch(fixture, batch);

		Test.Assert(fixture.Renderer.LastRenderStats.Skipped == 1);
		Test.Assert(fixture.Renderer.LastRenderStats.Drawn == 0);
	}

	/// WITH the shader it dispatches like anything else, in every blend mode.
	[Test]
	public static void ABoxShadowWithItsShaderDraws()
	{
		let fixture = scope RendererFixture(false, true);
		uint8[4] pixel = .(255, 255, 255, 255);
		let white = White(&pixel);
		defer delete white;

		for (let blend in scope VGBlendMode[](.Normal, .Additive, .Multiply, .Screen))
		{
			var command = VGCommand();
			command.DrawMode = .BoxShadow;
			command.BlendMode = blend;

			let batch = scope VGBatch();
			FillBatch(batch, white, command);
			Dispatch(fixture, batch);

			Test.Assert(fixture.Renderer.LastRenderStats.Drawn == 1);
			Test.Assert(fixture.Renderer.LastRenderStats.Skipped == 0);
		}
	}

	/// One analytic box: six box vertices and the Box command drawing them.
	private static void FillBoxBatch(VGBatch batch, ImageData white, VGCommand command)
	{
		batch.Textures.Add(white);
		for (int i < 6)
			batch.BoxVertices.Add(.());
		var withGeometry = command;
		withGeometry.DrawMode = .Box;
		withGeometry.StartIndex = 0;
		withGeometry.IndexCount = 6;
		batch.Commands.Add(withGeometry);
	}

	/// A box with NO box shaders is SKIPPED: its vertices are not VG vertices, so no other
	/// pipeline can read them.
	[Test]
	public static void ABoxWithoutItsShadersIsSkipped()
	{
		let fixture = scope RendererFixture();
		uint8[4] pixel = .(255, 255, 255, 255);
		let white = White(&pixel);
		defer delete white;

		let batch = scope VGBatch();
		FillBoxBatch(batch, white, .());
		Dispatch(fixture, batch);

		Test.Assert(fixture.Renderer.LastRenderStats.Skipped == 1);
		Test.Assert(fixture.Renderer.LastRenderStats.Drawn == 0);
	}

	/// WITH them a box draws in every blend mode, plain and inside a clip path. Boxes are the
	/// last pipeline kind, so a variant table one kind short shows here.
	[Test]
	public static void ABoxDrawsInEveryBlendModePlainAndClipped()
	{
		let fixture = scope RendererFixture(true, true);
		uint8[4] pixel = .(255, 255, 255, 255);
		let white = White(&pixel);
		defer delete white;

		for (let blend in scope VGBlendMode[](.Normal, .Additive, .Multiply, .Screen))
		{
			for (let clipped in scope bool[](false, true))
			{
				var command = VGCommand();
				command.BlendMode = blend;
				command.ClipMode = clipped ? .Stencil : .None;

				let batch = scope VGBatch();
				FillBoxBatch(batch, white, command);
				Dispatch(fixture, batch);

				Test.Assert(fixture.Renderer.LastRenderStats.Drawn == 1);
				Test.Assert(fixture.Renderer.LastRenderStats.Skipped == 0);
			}
		}
	}

	/// A stencil phase command with NO stencil pipelines is skipped entirely. A context
	/// should not emit one, but a stale batch must not draw its winding fans as colour.
	[Test]
	public static void AStencilCommandWithoutStencilSupportIsSkipped()
	{
		let fixture = scope RendererFixture();
		uint8[4] pixel = .(255, 255, 255, 255);
		let white = White(&pixel);
		defer delete white;

		for (let phase in scope VGFillPhase[](
			.StencilWrite, .StencilCover, .ClipApply, .ClipClear))
		{
			var command = VGCommand();
			command.FillPhase = phase;

			let batch = scope VGBatch();
			FillBatch(batch, white, command);
			Dispatch(fixture, batch);

			Test.Assert(fixture.Renderer.LastRenderStats.Skipped == 1);
			Test.Assert(fixture.Renderer.LastRenderStats.Drawn == 0);
		}
	}

	/// With a stencil attachment every phase and rule resolves.
	[Test]
	public static void EveryStencilPhaseResolvesWithAnAttachment()
	{
		let fixture = scope RendererFixture(true, true);
		uint8[4] pixel = .(255, 255, 255, 255);
		let white = White(&pixel);
		defer delete white;

		for (let phase in scope VGFillPhase[](
			.Direct, .StencilWrite, .StencilCover, .ClipApply, .ClipClear))
		{
			for (let rule in scope FillRule[](.NonZero, .EvenOdd))
			{
				for (let clipped in scope bool[](false, true))
				{
					var command = VGCommand();
					command.FillPhase = phase;
					command.FillRule = rule;
					command.ClipMode = clipped ? .Stencil : .None;

					let batch = scope VGBatch();
					FillBatch(batch, white, command);
					Dispatch(fixture, batch);
				}
			}
		}
	}

	/// A gradient cover keeps its own per pixel shader, so a complex shape and a simple one
	/// are shaded identically.
	[Test]
	public static void AGradientCoverResolvesToItsOwnPipeline()
	{
		let fixture = scope RendererFixture(true, true);
		uint8[4] pixel = .(255, 255, 255, 255);
		let white = White(&pixel);
		defer delete white;

		for (let draw in scope VGDrawMode[](.GradientRadial, .GradientConic))
		{
			var command = VGCommand();
			command.FillPhase = .StencilCover;
			command.DrawMode = draw;

			let batch = scope VGBatch();
			FillBatch(batch, white, command);
			Dispatch(fixture, batch);
		}
	}

	/// Every gradient spread resolves to its own sampler and therefore its own bind group, which
	/// the draw binds.
	[Test]
	public static void EverySpreadResolvesToABindGroup()
	{
		let fixture = scope RendererFixture();
		uint8[4] pixel = .(255, 255, 255, 255);
		let white = White(&pixel);
		defer delete white;

		for (let spread in scope VGGradientSpread[](.Pad, .Repeat, .Reflect))
		{
			var command = VGCommand();
			command.GradientSpread = spread;

			let batch = scope VGBatch();
			FillBatch(batch, white, command);
			let binds = fixture.Device.Counters().BindGroupBinds;
			Dispatch(fixture, batch);
			Test.Assert(fixture.Device.Counters().BindGroupBinds > binds, "the texture's group is bound");
		}
	}

	/// A scissor clipped command, an empty clip, and an unclipped one all dispatch.
	[Test]
	public static void EveryClipModeDispatches()
	{
		let fixture = scope RendererFixture();
		uint8[4] pixel = .(255, 255, 255, 255);
		let white = White(&pixel);
		defer delete white;

		for (let clip in scope Rectangle[](.(10, 10, 100, 100), .(0, 0, 0, 0)))
		{
			var command = VGCommand();
			command.ClipMode = .Scissor;
			command.ClipRect = clip;

			let batch = scope VGBatch();
			FillBatch(batch, white, command);
			Dispatch(fixture, batch);
		}
	}

	/// A command with no indices contributes nothing and is skipped before any state is
	/// touched.
	[Test]
	public static void AnEmptyCommandIsSkipped()
	{
		let fixture = scope RendererFixture();
		uint8[4] pixel = .(255, 255, 255, 255);
		let white = White(&pixel);
		defer delete white;

		let batch = scope VGBatch();
		FillBatch(batch, white, .());
		// A second command covering nothing.
		batch.Commands.Add(.());

		Dispatch(fixture, batch);
	}

	/// The cache guards against ADDRESS REUSE with the source's instance id: a deleted
	/// image and a new one at the same address are the same reference and different ids.
	[Test]
	public static void TheCacheDetectsAddressReuse()
	{
		let fixture = scope RendererFixture();
		uint8[4] pixel = .(255, 255, 255, 255);

		var first = White(&pixel);
		let firstAddress = Internal.UnsafeCastToPtr(first);

		let batch = scope VGBatch();
		FillBatch(batch, first, .());
		fixture.Renderer.BeginFrame(0);
		fixture.Renderer.Prepare(batch, 0, 800, 600);
		Test.Assert(fixture.Renderer.CachedTextureCount == 1);

		delete first;

		// The allocator commonly hands the next allocation the same address. When it does,
		// the id is what tells the two apart.
		var second = White(&pixel);
		defer delete second;

		if (Internal.UnsafeCastToPtr(second) != firstAddress)
			return; // No reuse this run: nothing to check.

		Test.Assert(second.InstanceId != 0);

		let texturesBefore = fixture.LiveTextures;
		let reused = scope VGBatch();
		FillBatch(reused, second, .());
		fixture.Renderer.BeginFrame(1);
		fixture.Renderer.Prepare(reused, 1, 800, 600);

		// The stale entry was disposed of and a fresh one built, rather than the new image
		// silently sampling the dead one's texture.
		Test.Assert(fixture.Renderer.CachedTextureCount == 1);
		Test.Assert(fixture.LiveTextures == texturesBefore, "the stale texture went, a fresh one came");
	}

	/// The same address reused on purpose: an image scoped to one pass of a loop is gone by the
	/// next, whose image takes its stack slot. The second is another image with another id, so it
	/// gets a fresh entry (the first's texture goes) rather than the dead image's texture.
	[Test]
	public static void AnImageAtADeadImagesAddressGetsItsOwnTexture()
	{
		let fixture = scope RendererFixture();
		uint8[4] pixel = .(255, 255, 255, 255);
		void* firstAddress = null;
		uint64 firstId = 0;
		var texturesAfterFirst = 0U;
		uint64 firstUpload = 0;
		for (int32 pass < 2)
		{
			let image = scope OwnedImageData(1, 1, .RGBA8, .(&pixel[0], 4), .Linear);
			let batch = scope VGBatch();
			FillBatch(batch, image, .());
			let transferred = fixture.Device.Counters().TransferBytes;
			fixture.Renderer.BeginFrame(pass);
			fixture.Renderer.Prepare(batch, pass, 800, 600);
			let upload = fixture.Device.Counters().TransferBytes - transferred;
			if (pass == 0)
			{
				firstAddress = Internal.UnsafeCastToPtr(image);
				firstId = image.InstanceId;
				texturesAfterFirst = fixture.LiveTextures;
				firstUpload = upload;
				continue;
			}
			Test.Assert(Internal.UnsafeCastToPtr(image) == firstAddress, "the loop's scope reuses its slot");
			Test.Assert(image.InstanceId != firstId);
			Test.Assert(fixture.Renderer.CachedTextureCount == 1, "one entry for the address");
			Test.Assert(fixture.LiveTextures == texturesAfterFirst, "the dead image's texture went, a fresh one came");
			Test.Assert(upload == firstUpload, "its pixels were uploaded as the first's were");
		}
	}

	/// An asset browser's worth of thumbnails, enough that the cache grows well past any initial
	/// capacity: each image keeps one entry across frames, the same images next frame find theirs,
	/// and evicting one takes exactly its entry.
	[Test]
	public static void HundredsOfImagesKeepOneCacheEntryEachAcrossFramesAndEvictions()
	{
		let fixture = scope RendererFixture();
		const int cImages = 300;
		uint8[4 * 4 * 4] pixels = default;
		let images = scope List<ImageData>();
		defer { ClearAndDeleteItems!(images); }
		for (int i < cImages)
			images.Add(new OwnedImageData(4, 4, .RGBA8, .(&pixels[0], pixels.Count), .Linear));

		// One image first: the count then holds it and the batch's own sources.
		let context = scope VGContext();
		context.DrawImage(images[0], Float2(0, 0));
		fixture.Renderer.BeginFrame(0);
		fixture.Renderer.Prepare(context.GetBatch(), 0, 100, 100);
		let baseline = fixture.Renderer.CachedTextureCount - 1;

		context.Clear();
		for (let image in images)
			context.DrawImage(image, Float2(0, 0));
		fixture.Renderer.BeginFrame(0);
		fixture.Renderer.Prepare(context.GetBatch(), 0, 100, 100);
		Test.Assert(fixture.Renderer.CachedTextureCount == baseline + cImages);

		// The same images next frame find their entries: nothing is added.
		fixture.Renderer.BeginFrame(0);
		fixture.Renderer.Prepare(context.GetBatch(), 0, 100, 100);
		Test.Assert(fixture.Renderer.CachedTextureCount == baseline + cImages);

		// Evicting one image takes exactly its entry; drawing them all again recreates only it.
		let eviction = scope VGBatch();
		eviction.EvictedTextures.Add(images[cImages / 2]);
		fixture.Renderer.BeginFrame(0);
		fixture.Renderer.Prepare(eviction, 0, 100, 100);
		Test.Assert(fixture.Renderer.CachedTextureCount == baseline + cImages - 1);
		fixture.Renderer.BeginFrame(0);
		fixture.Renderer.Prepare(context.GetBatch(), 0, 100, 100);
		Test.Assert(fixture.Renderer.CachedTextureCount == baseline + cImages);
	}

	/// A command under an empty clip (a collapsed panel) or one wholly off the target is not
	/// drawn: an empty scissor under a non empty viewport is a validation warning on D3D12.
	[Test]
	public static void ACommandUnderAClipThatLeavesNothingOfTheTargetIsNotDrawn()
	{
		let fixture = scope RendererFixture();
		let context = scope VGContext();
		context.FillRect(.(4, 4, 20, 20), .(1.0f, 0.0f, 0.0f, 1.0f)); // drawn
		context.PushClipRect(.(10, 10, 0, 0)); // an empty clip (a collapsed panel)
		context.FillRect(.(4, 4, 20, 20), .(0.0f, 1.0f, 0.0f, 1.0f));
		context.PopClip();
		context.PushClipRect(.(200, 200, 30, 30)); // wholly off the 64 x 64 target
		context.FillRect(.(200, 200, 20, 20), .(0.0f, 0.0f, 1.0f, 1.0f));
		context.PopClip();
		context.PushClipRect(.(8, 8, 16, 16)); // a clip with something in it
		context.FillRect(.(4, 4, 20, 20), .(1.0f, 1.0f, 0.0f, 1.0f));
		context.PopClip();
		let batch = context.GetBatch();
		int32 live = 0;
		for (let command in batch.Commands)
			live += (command.IndexCount > 0) ? 1 : 0;

		fixture.Renderer.BeginFrame(0);
		let slice = fixture.Renderer.Prepare(batch, 0, 64, 64);
		Test.Assert(fixture.Device.CreateCommandPool(.Graphics) case .Ok(var pool));
		defer fixture.Device.DestroyCommandPool(ref pool);
		Test.Assert(pool.CreateEncoder() case .Ok(let encoder));
		let pass = encoder.BeginRenderPass(.());
		fixture.Renderer.Render(pass, 64, 64, 0, slice);
		pass.End();

		// Whatever the context kept of the two clipped out fills, none of it is drawn.
		let stats = fixture.Renderer.LastRenderStats;
		Test.Assert(stats.Drawn == 2, scope $"{stats.Drawn} drawn");
		Test.Assert(stats.ClippedOut == live - 2, scope $"{stats.ClippedOut} clipped out of {live}");
		Test.Assert(stats.Skipped == 0);
	}
}
