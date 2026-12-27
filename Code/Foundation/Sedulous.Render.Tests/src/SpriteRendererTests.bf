using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.RHI;
using Sedulous.Render;

namespace Sedulous.Render.Tests;

/// The sprite renderer's view slots.
class SpriteRendererTests
{
	/// Every run of a view draws, however many the view resolves. Each Resolve took a view slot
	/// from a ring of eight a frame: transparent sprites interleaved with other renderers' draws
	/// resolve one run at a time, and past the eighth run of a frame the rest drew nothing.
	[Test]
	public static void EveryRunOfAViewDraws()
	{
		let fixture = scope RenderFrameFixture(64, 64);
		if (!fixture.Ready)
			return;

		var textureDesc = TextureDesc();
		textureDesc.Format = .RGBA8Unorm;
		textureDesc.Width = 4;
		textureDesc.Height = 4;
		textureDesc.Usage = .Sampled;
		var texture = fixture.Device.CreateTexture(textureDesc).Value;
		defer fixture.Device.DestroyTexture(ref texture);
		var viewDesc = TextureViewDesc();
		viewDesc.Format = .RGBA8Unorm;
		var textureView = fixture.Device.CreateTextureView(texture, viewDesc).Value;
		defer fixture.Device.DestroyTextureView(ref textureView);

		// The renderer, and its bind group over the texture, go before the texture.
		{
			let sprites = scope SpriteRenderer(fixture.Device, fixture.Shaders, 2);
			Test.Assert(sprites.Initialize() case .Ok);
			let sprite = scope SpriteRenderData();
			sprite.Texture = textureView;
			sprite.Category = RenderCategories.Transparent;
			var items = DrawItem[1](.(0, sprite));
			let context = RenderRecordContext();
			let draws = scope List<ResolvedDraw>();
			let runs = (uint32)12;
			sprites.PrepareFrame(runs, 0);
			for (uint32 run < runs)
				sprites.Resolve(context, .(&items[0], 1), draws);
			sprites.FinishFrame();
			Test.Assert(draws.Count == (int)runs);
			// One view, one slot.
			Test.Assert(sprites.ViewSlotsUsed == 1);
		}
	}

	/// Nearest for pixel art, as the sheet's asset sets it up: sprites of one texture but
	/// different samplers draw apart, and one with none takes the renderer's.
	[Test]
	public static void ASpriteSamplesWithItsTexturesOwnSampler()
	{
		let fixture = scope RenderFrameFixture(64, 64);
		if (!fixture.Ready)
			return;

		var textureDesc = TextureDesc();
		textureDesc.Format = .RGBA8Unorm;
		textureDesc.Width = 4;
		textureDesc.Height = 4;
		textureDesc.Usage = .Sampled;
		var texture = fixture.Device.CreateTexture(textureDesc).Value;
		defer fixture.Device.DestroyTexture(ref texture);
		var viewDesc = TextureViewDesc();
		viewDesc.Format = .RGBA8Unorm;
		var textureView = fixture.Device.CreateTextureView(texture, viewDesc).Value;
		defer fixture.Device.DestroyTextureView(ref textureView);
		var samplerDesc = SamplerDesc();
		samplerDesc.MinFilter = .Nearest;
		samplerDesc.MagFilter = .Nearest;
		var nearest = fixture.Device.CreateSampler(samplerDesc).Value;
		defer fixture.Device.DestroySampler(ref nearest);

		// The renderer, and its bind groups over the texture, go before the texture.
		{
			let sprites = scope SpriteRenderer(fixture.Device, fixture.Shaders, 2);
			Test.Assert(sprites.Initialize() case .Ok);
			let first = scope SpriteRenderData();
			let second = scope SpriteRenderData();
			let third = scope SpriteRenderData();
			for (let sprite in SpriteRenderData[3](first, second, third))
			{
				sprite.Texture = textureView;
				sprite.Category = RenderCategories.Transparent;
			}
			first.Sampler = nearest;
			second.Sampler = nearest;
			var items = DrawItem[3](.(0, first), .(0, second), .(0, third));
			let context = RenderRecordContext();
			let draws = scope List<ResolvedDraw>();
			sprites.PrepareFrame(3, 0);
			sprites.Resolve(context, .(&items[0], 3), draws);
			sprites.FinishFrame();
			// The two nearest sprites draw as one run, the third apart, each with its own group.
			Test.Assert(draws.Count == 2);
			Test.Assert((draws[0].InstanceCount == 2) && (draws[1].InstanceCount == 1));
			Test.Assert(draws[0].DrawSet != draws[1].DrawSet);
		}
	}
}
