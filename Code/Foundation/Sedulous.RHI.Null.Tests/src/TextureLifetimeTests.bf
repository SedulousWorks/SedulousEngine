using System;
using Sedulous.Core;
using Sedulous.RHI;
using Sedulous.RHI.Null;

namespace Sedulous.RHI.Null.Tests;

/// Textures, views and samplers by handle, and when a destroyed one is really freed. A destroyed
/// one's handle is stale at once; the object waits, as a buffer does, for every recording begun
/// before the destroy (the null device's submissions complete as they are made).
class TextureLifetimeTests
{
	static IDevice MakeDevice(IBackend backend) => backend.EnumerateAdapters()[0].CreateDevice(.()).Value;

	static TextureHandle MakeTexture(IDevice device, uint32 size = 16)
	{
		var desc = TextureDesc();
		desc.Label = "TextureLifetimeTests";
		desc.Width = size;
		desc.Height = size;
		desc.Format = .RGBA8Unorm;
		desc.Usage = .Sampled;
		return device.CreateTexture(desc).Value;
	}

	static uint64 Textures(IDevice device) => device.Counters().Textures;

	[Test]
	public static void DestroyedTexturesViewsAndSamplersAreStaleAtOnceEveryCopyAndCallsOnThemDoNothing()
	{
		let backend = NullRhi.CreateBackend();
		defer delete backend;
		let device = MakeDevice(backend);
		var texture = MakeTexture(device, 32);
		var view = device.CreateTextureView(texture, .()).Value;
		var samplerDesc = SamplerDesc();
		samplerDesc.MaxAnisotropy = 4;
		var sampler = device.CreateSampler(samplerDesc).Value;
		Test.Assert(device.Describe(texture).Width == 32);
		Test.Assert(device.TextureOf(view) == texture);
		Test.Assert(device.Describe(sampler).MaxAnisotropy == 4);

		let textureCopy = texture;
		let viewCopy = view;
		let samplerCopy = sampler;
		device.DestroySampler(ref sampler);
		device.DestroyTextureView(ref view);
		device.DestroyTexture(ref texture);
		Test.Assert(!texture.IsValid); // the caller's own copies are cleared
		Test.Assert(!view.IsValid);
		Test.Assert(!sampler.IsValid);
		Test.Assert(device.Describe(textureCopy) == null);
		Test.Assert(device.Describe(viewCopy) == null);
		Test.Assert(!device.TextureOf(viewCopy).IsValid);
		Test.Assert(device.Describe(samplerCopy) == null);

		Test.Assert(device.CreateTextureView(textureCopy, .()) case .Err);
		var again = textureCopy;
		device.DestroyTexture(ref again); // destroying twice does nothing
		Test.Assert(!again.IsValid);

		// A new texture in the freed slot is another handle; the old one still names nothing.
		var next = MakeTexture(device, 8);
		Test.Assert(next.Index == textureCopy.Index);
		Test.Assert(next != textureCopy);
		Test.Assert(device.Describe(textureCopy) == null);
		Test.Assert(device.Describe(next).Width == 8);
		device.DestroyTexture(ref next);
	}

	/// Caches key on view handles: a view made where a destroyed one was must never compare equal
	/// to it, or a cached bind group built for the old view would be handed back.
	[Test]
	public static void AViewMadeInADestroyedOnesSlotHasADifferentHandle()
	{
		let backend = NullRhi.CreateBackend();
		defer delete backend;
		let device = MakeDevice(backend);
		var texture = MakeTexture(device);
		var first = device.CreateTextureView(texture, .()).Value;
		let oldFirst = first;
		var second = device.CreateTextureView(texture, .()).Value;
		Test.Assert(second != oldFirst);
		device.DestroyTextureView(ref first);
		var third = device.CreateTextureView(texture, .()).Value;
		Test.Assert(third.Index == oldFirst.Index); // the freed slot, taken again
		Test.Assert(third != oldFirst);
		Test.Assert(device.Describe(oldFirst) == null);
		Test.Assert(device.TextureOf(third) == texture);
		device.DestroyTextureView(ref second);
		device.DestroyTextureView(ref third);
		device.DestroyTexture(ref texture);
	}

	[Test]
	public static void AViewOutlivesItsTexturesDestroyAndThenNamesAStaleTexture()
	{
		let backend = NullRhi.CreateBackend();
		defer delete backend;
		let device = MakeDevice(backend);
		var texture = MakeTexture(device);
		var view = device.CreateTextureView(texture, .()).Value;
		let kept = texture;
		device.DestroyTexture(ref texture);
		Test.Assert(device.Describe(view) != null); // the view is still its own
		Test.Assert(device.TextureOf(view) == kept);
		Test.Assert(device.Describe(device.TextureOf(view)) == null);
		device.DestroyTextureView(ref view);
	}

	[Test]
	public static void ATextureDestroyedWhileARecordingMadeBeforeItIsOpenIsFreedAtThatRecordingsSubmit()
	{
		let backend = NullRhi.CreateBackend();
		defer delete backend;
		let device = MakeDevice(backend);
		let before = Textures(device);
		var texture = MakeTexture(device);
		Test.Assert(Textures(device) == before + 1);

		var pool = device.CreateCommandPool(.Graphics).Value;
		var encoder = pool.CreateEncoder().Value;
		device.DestroyTexture(ref texture);
		Test.Assert(Textures(device) == before + 1); // the open recording may name it
		let commandBuffer = encoder.Finish();
		pool.DestroyEncoder(ref encoder);
		Test.Assert(Textures(device) == before + 1); // finished, not submitted
		ICommandBuffer[1] commandBuffers = .(commandBuffer);
		device.GetQueue(.Graphics, 0).Submit(commandBuffers);
		Test.Assert(Textures(device) == before); // submitted and (here) complete: freed
		device.DestroyCommandPool(ref pool);
	}

	[Test]
	public static void ASwapChainsImageHandlesNameItsImagesWhileItLivesAndNothingAfter()
	{
		let backend = NullRhi.CreateBackend();
		defer delete backend;
		let device = MakeDevice(backend);
		var desc = SwapChainDesc();
		desc.Width = 64;
		desc.Height = 32;
		desc.Format = .BGRA8UnormSrgb;
		var swapChain = device.CreateSwapChain(null, desc).Value;
		Test.Assert(swapChain.AcquireNextImage() case .Ok);
		let image = swapChain.CurrentTexture;
		let imageView = swapChain.CurrentTextureView;
		Test.Assert(device.Describe(image) != null);
		Test.Assert(device.TextureOf(imageView) == image);
		Test.Assert(!swapChain.CurrentAlternateTextureView.IsValid); // none asked for
		device.DestroySwapChain(ref swapChain);
		Test.Assert(device.Describe(image) == null);
		Test.Assert(device.Describe(imageView) == null);
	}

	[Test]
	public static void ATextureHandleFromOneDeviceIsRefusedByAnother()
	{
		let backend = NullRhi.CreateBackend();
		defer delete backend;
		let a = MakeDevice(backend);
		let b = MakeDevice(backend);
		var fromA = MakeTexture(a, 4);
		var fromB = MakeTexture(b, 8);
		Test.Assert(fromA.Index == fromB.Index); // the same slot in each device's table
		Test.Assert(b.Describe(fromA) == null);
		Test.Assert(a.Describe(fromB) == null);
		Test.Assert(b.CreateTextureView(fromA, .()) case .Err);
		Test.Assert(a.Describe(fromA).Width == 4);
		a.DestroyTexture(ref fromA);
		b.DestroyTexture(ref fromB);
	}
}
