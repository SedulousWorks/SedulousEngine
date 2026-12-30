using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.Logging;
using Sedulous.GUI;
using Sedulous.Render;
using Sedulous.RHI;

namespace Sedulous.Engine.GUI;

/// The two overlay roles through GUI.Hosting's GuiPassRenderer, the GPU bring-up, and an
/// editor's preview.
///
/// The scene tier draws each scene's root wherever that scene renders, laid out at the view's
/// viewport (a split screen's half lays out its own): recorded before the view's overlay pass, its
/// offscreen layers on the frame's encoder, then drawn in it. The screen tier draws once
/// per window target after everything else: recorded before the host's pass (PrepareOverlay, its
/// offscreen layers on the host's encoder), then drawn in it.
extension GuiSubsystem : ISceneOverlay, IScreenOverlay
{
	/// Above the engine's own overlays (0).
	public int32 OverlayOrder => 10;

	/// Whether the overlays draw: the renderer is up and its shaders resolved.
	public bool IsRenderReady => (mRenderState != null) && (mRenderState.Renderer != null) && mRenderState.Renderer.IsUsable;

	/// The GPU side, by whoever owns graphics (the application's startup): the VG shaders from the
	/// data mount, the renderer. IDEMPOTENT; without it the overlays draw nothing. The device is
	/// BORROWED and outlives the subsystem's shutdown, which waits for it. A texture that is
	/// removed or remade is destroyed through the device, which keeps it while a frame in flight
	/// still samples it.
	public void EnsureRenderReady(IDevice device, int32 frameCount)
	{
		if ((mRenderState != null) && (mRenderState.Device != null))
			return;
		delete mRenderState;
		mRenderState = new GuiRenderState();
		mRenderState.Device = device;
		if ((mDataFileSystem == null) || !mRenderState.Shaders.Load(device, mDataFileSystem))
		{
			GlobalLog(.Error, "GUI: no shader compiler and no shader pack: the GUI will not draw");
			return;
		}
		mRenderState.Renderer = new GuiPassRenderer(device, (uint32)Math.Max(frameCount, 1), Fonts, mRenderState.Shaders.Set);
		mContext.PictureBaker = mRenderState.Renderer.Baker;
		let renderer = mRenderState.Renderer;
		// OWNED by the provider from here; told at once of every key a texture backs now.
		mResources.SetTextureSink(new (key, view) =>
			{
				if (view.IsValid)
					renderer.RegisterTexture(key, view);
				else
					renderer.UnregisterTexture(key);
			});
	}

	/// The scene tier, before the view's pass: the view's scene root laid out at its viewport and
	/// recorded, its offscreen layers on the frame's encoder.
	public void PrepareOverlay(ICommandEncoder encoder, SceneOverlayView view)
	{
		if (!IsRenderReady)
			return;
		// A view prepared in an earlier frame and never drawn is dropped, as is this view's own.
		let scenes = mRenderState.Scenes;
		for (int i = scenes.Count - 1; i >= 0; i--)
		{
			if ((scenes[i].View.FrameIndex != view.FrameIndex) || SameView(scenes[i].View, view))
				scenes.RemoveAt(i);
		}
		if ((view.ViewportWidth == 0) || (view.ViewportHeight == 0))
			return;
		// The bakes before any pass samples them, once a frame.
		mRenderState.Renderer.RecordBakes(encoder, view.FrameIndex);
		let root = LayOutSceneTier(view);
		if (root == null)
			return;
		var prepared = GuiRenderState.ScenePrepared();
		prepared.View = view;
		prepared.Prepared = mRenderState.Renderer.Prepare(root, ScenePass(view), encoder);
		scenes.Add(prepared);
	}

	/// The scene tier: what PrepareOverlay recorded for this view, else the view's scene root laid
	/// out and recorded now, its layers drawn in place.
	public void Render(IRenderPassEncoder encoder, SceneOverlayView view)
	{
		if (!IsRenderReady || (view.ViewportWidth == 0) || (view.ViewportHeight == 0))
			return;
		let scenes = mRenderState.Scenes;
		for (int i < scenes.Count)
		{
			if (SameView(scenes[i].View, view))
			{
				mRenderState.Renderer.Draw(encoder, scenes[i].Prepared);
				scenes.RemoveAt(i);
				return;
			}
		}
		if (let root = LayOutSceneTier(view))
			mRenderState.Renderer.DrawInPass(root, encoder, ScenePass(view));
	}

	/// The view's scene root with its billboards placed through the view's camera and laid out at
	/// its viewport; null when the view's scene shows nothing of the GUI's.
	private SceneRoot LayOutSceneTier(SceneOverlayView view)
	{
		GuiSceneTier tier = null;
		for (let known in mSceneTiers)
		{
			if ((known.Scene != null) && (known.Scene.Key == view.SceneKey))
				tier = known;
		}
		// A scene's GUI draws while it shows a canvas or a billboard.
		if ((tier == null) || (tier.Root == null) || !HasContent(tier))
			return null;
		PlaceBillboards(tier, view);
		// Laid out at the viewport's size (a split screen's half lays out its own) and drawn there.
		StyleAndLayOut(tier.Root, .((float)view.ViewportWidth, (float)view.ViewportHeight));
		return tier.Root;
	}

	private static GuiPassView ScenePass(SceneOverlayView view)
	{
		var pass = GuiPassView();
		pass.X = view.ViewportX;
		pass.Y = view.ViewportY;
		pass.Width = view.ViewportWidth;
		pass.Height = view.ViewportHeight;
		pass.Format = view.TargetFormat;
		pass.DepthStencilFormat = view.DepthStencilFormat;
		pass.Encoded = view.EncodedTarget;
		pass.FrameIndex = view.FrameIndex;
		return pass;
	}

	private static bool SameView(SceneOverlayView a, SceneOverlayView b)
		=> (a.SceneKey == b.SceneKey) && (a.ViewportX == b.ViewportX) && (a.ViewportY == b.ViewportY)
			&& (a.ViewportWidth == b.ViewportWidth) && (a.ViewportHeight == b.ViewportHeight)
			&& (a.TargetFormat == b.TargetFormat) && (a.DepthStencilFormat == b.DepthStencilFormat)
			&& (a.EncodedTarget == b.EncodedTarget) && (a.FrameIndex == b.FrameIndex);

	/// The screen tier, before the pass: the frame's bakes, then the drawn run's tier and the
	/// shared one recorded, their offscreen layers on the host's encoder.
	public void PrepareOverlay(ICommandEncoder encoder, ScreenOverlayView view)
	{
		if (!IsRenderReady)
			return;
		mRenderState.ScreenPrepared = false;
		// The bakes before any pass samples them, once a frame.
		mRenderState.Renderer.RecordBakes(encoder, view.FrameIndex);
		if ((mScreen.Root == null) || (view.Width == 0) || (view.Height == 0))
			return;
		// The drawn run's own screens (its Game tab), then the shared tier above them.
		let run = mRunScreens ? FindRunTier(mRenderRun) : null;
		mRenderState.HasRunScreen = run != null;
		if (run != null)
			mRenderState.RunScreen = PrepareScreenTier(run, view, encoder);
		mRenderState.Screen = PrepareScreenTier(mScreen, view, encoder);
		mRenderState.ScreenView = view;
		mRenderState.ScreenPrepared = true;
	}

	/// The screen tier: what PrepareOverlay recorded for this view, else recorded now, its layers
	/// drawn in place.
	public void Render(IRenderPassEncoder encoder, ScreenOverlayView view)
	{
		if (!IsRenderReady || (mScreen.Root == null) || (view.Width == 0) || (view.Height == 0))
			return;
		let prepared = mRenderState.ScreenPrepared && SameView(mRenderState.ScreenView, view);
		mRenderState.ScreenPrepared = false;
		let renderer = mRenderState.Renderer;
		if (prepared)
		{
			if (mRenderState.HasRunScreen)
				renderer.Draw(encoder, mRenderState.RunScreen);
			renderer.Draw(encoder, mRenderState.Screen);
			return;
		}
		if (let run = mRunScreens ? FindRunTier(mRenderRun) : null)
			renderer.Draw(encoder, PrepareScreenTier(run, view, null));
		renderer.Draw(encoder, PrepareScreenTier(mScreen, view, null));
	}

	private static GuiPassView ScreenPass(ScreenOverlayView view)
	{
		var pass = GuiPassView();
		pass.Width = view.Width;
		pass.Height = view.Height;
		pass.Format = view.TargetFormat;
		pass.DepthStencilFormat = view.DepthStencilFormat;
		pass.Encoded = view.EncodedTarget;
		pass.FrameIndex = view.FrameIndex;
		return pass;
	}

	private static bool SameView(ScreenOverlayView a, ScreenOverlayView b)
		=> (a.Width == b.Width) && (a.Height == b.Height) && (a.TargetFormat == b.TargetFormat)
			&& (a.DepthStencilFormat == b.DepthStencilFormat) && (a.FrameIndex == b.FrameIndex)
			&& (a.EncodedTarget == b.EncodedTarget)
			&& (a.SafeArea.X == b.SafeArea.X) && (a.SafeArea.Y == b.SafeArea.Y)
			&& (a.SafeArea.Width == b.SafeArea.Width) && (a.SafeArea.Height == b.SafeArea.Height)
			&& (a.PreRotation == b.PreRotation);

	/// A screen tier placed on `view`'s target and recorded (its layers on `encoder` when given,
	/// else drawn in place): laid out at the game's resolution over its scale and drawn into the
	/// fitted rectangle, turned with the game's image, or at the target's own size over all of it.
	/// It is placed in the window's space, where the pointer is, then drawn onto the target turned
	/// with it when the window draws pre-rotated. A screen reference scales it further
	/// (SetScreenReference).
	private GuiPassRenderer.Prepared PrepareScreenTier(GuiScreenTier tier, ScreenOverlayView view, ICommandEncoder encoder)
	{
		let window = view.WindowSize;
		tier.TargetSize = window;
		tier.Area = view.SafeArea;
		let inWindow = PlaceScreen(tier.Resolution, tier.Fit, tier.Orientation, window, view.SafeArea);
		tier.Turn = inWindow.Turn;
		let place = PlaceOnTarget(inWindow, window, view.PreRotation);
		var pass = ScreenPass(view);
		var size = window;
		var scale = 1.0f;
		if (place.Fitted)
		{
			pass.X = (int32)place.Rect.X;
			pass.Y = (int32)place.Rect.Y;
			pass.Width = (uint32)Math.Max(place.Rect.Width, 1.0f);
			pass.Height = (uint32)Math.Max(place.Rect.Height, 1.0f);
			pass.Transform = place.Transform;
			size = place.DrawSize;
			scale = place.DpiScale;
		}
		scale *= ReferenceScale(mScreenReference, size, scale);
		if (tier.Root.DisplayScale != scale)
			tier.Root.DisplayScale = scale;
		StyleAndLayOut(tier.Root, size);
		return mRenderState.Renderer.Prepare(tier.Root, pass, encoder);
	}

	/// How many times `reference` fits a frame of `size` target pixels at `scale` of them per unit:
	/// the smaller of the two axes, so the reference stays whole on both. One with no reference.
	private static float ReferenceScale(Float2 reference, Float2 size, float scale)
	{
		if ((reference.X <= 0.0f) || (reference.Y <= 0.0f) || (scale <= 0.0f) || (size.X <= 0.0f) || (size.Y <= 0.0f))
			return 1.0f;
		return Math.Min(size.X / scale / reference.X, size.Y / scale / reference.Y);
	}

	// ==================== an editor's preview ====================

	/// `markup` built for an editor's page in the GUI's own context (the game's fonts, theme and
	/// sheets), in a root of its own that is never in a tier and takes no input; `css`, when given,
	/// a sheet over it alone (a sheet's page). What the loader dropped goes to `diagnostics`, which
	/// owns what is added. The root comes with a reference the CALLER releases; null when the
	/// markup does not build.
	public SceneRoot CreatePreview(StringView markup, StringView css = "", List<GuiDiagnostic> diagnostics = null)
	{
		if (markup.IsEmpty)
			return null;
		let loader = scope MarkupLoader(mContext.ElementSet, mResources, Fonts);
		loader.SetDataModel(mContext.Data);
		loader.SetDiagnostics(diagnostics);
		let tree = loader.LoadFromString(markup);
		if (tree == null)
			return null;
		let root = new SceneRoot(mContext);
		using (Node.StyleWriteScope(root))
		{
			root.EditLayoutStyle(scope (s) => { s.Kind = .Stack; }); // the document fills it
		}
		root.AddChild(tree);
		tree.ReleaseRef(); // the root holds it
		if (!css.IsEmpty)
		{
			// In a GUI by now (the root's): the sheet holds it weakly through its element table.
			let sheet = scope StyleSheet();
			CSSParser.Parse(css, "preview", sheet);
			mStyles.SetSubtreeSheet(tree, sheet);
		}
		return root;
	}

	/// `root` laid out at `width` x `height` and drawn into `target` (in RenderTarget state, and
	/// left so) in a pass of its own on `encoder`, over what is there.
	public void RenderPreview(SceneRoot root, ICommandEncoder encoder, TextureViewHandle target, TextureFormat format,
		uint32 width, uint32 height, uint32 frameIndex)
	{
		if (!IsRenderReady || (root == null) || (!target.IsValid) || (width == 0) || (height == 0))
			return;
		let renderer = mRenderState.Renderer;
		renderer.RecordBakes(encoder, frameIndex); // before the pass samples them, once a frame
		StyleAndLayOut(root, .((float)width, (float)height));
		// A stencil attachment as the game's screen overlay has, so the preview clips and fills as
		// the game does.
		let stencil = mRenderState.EnsurePreviewStencil(width, height);
		var view = GuiPassView();
		view.Width = width;
		view.Height = height;
		view.Format = format;
		view.DepthStencilFormat = (stencil != null) ? mRenderState.PreviewStencilFormat : .Undefined;
		view.FrameIndex = frameIndex;
		let prepared = renderer.Prepare(root, view, encoder);
		var color = ColorAttachment();
		color.View = target;
		color.LoadOp = .Load;
		color.StoreOp = .Store;
		var pass = RenderPassDesc();
		pass.ColorAttachments.Add(color);
		if (stencil != null)
		{
			// Cleared every time, as stencil-then-cover expects, so its old contents can go.
			encoder.TransitionTexture(stencil.Texture, .Undefined, .DepthStencilWrite);
			var ds = DepthStencilAttachment();
			ds.View = stencil.View;
			ds.DepthLoadOp = .Clear;
			ds.DepthStoreOp = .DontCare;
			ds.StencilLoadOp = .Clear;
			ds.StencilStoreOp = .DontCare;
			ds.StencilClearValue = 0;
			pass.DepthStencilAttachment = ds;
		}
		if (let passEncoder = encoder.BeginRenderPass(pass))
		{
			renderer.Draw(passEncoder, prepared);
			passEncoder.End();
		}
	}
}
