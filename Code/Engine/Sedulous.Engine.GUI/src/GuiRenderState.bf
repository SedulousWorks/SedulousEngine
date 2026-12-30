using System;
using System.Collections;
using Sedulous.GUI;
using Sedulous.Render;
using Sedulous.RHI;
using Sedulous.Scene;

namespace Sedulous.Engine.GUI;

/// The GUI's GPU side: the VG shaders from the data mount, the pass renderer that draws both
/// tiers, what PrepareOverlay recorded for the screen tier and for each scene view, and the textures
/// canvases and world panels draw into.
class GuiRenderState
{
	/// sRGB, as the window's: the shaders write linear light, the texture encodes it, the scene
	/// samples linear light back.
	public const TextureFormat cTextureFormat = .RGBA8UnormSrgb;

	/// BORROWED: whoever owns graphics outlives the subsystem's render state.
	public IDevice Device = null;
	/// Owns the shader modules the renderer draws with: it goes after the renderer.
	public VgShaderLibrary Shaders = new .();
	/// Null when the shaders did not resolve.
	public GuiPassRenderer Renderer = null;
	/// What PrepareOverlay recorded: the shared tier, and the drawn run's under it.
	public GuiPassRenderer.Prepared Screen = .();
	public GuiPassRenderer.Prepared RunScreen = .();
	public bool HasRunScreen = false;
	public ScreenOverlayView ScreenView = .();
	public bool ScreenPrepared = false;

	/// What PrepareOverlay recorded for a scene view, until its Render draws it.
	public struct ScenePrepared
	{
		public SceneOverlayView View;
		public GuiPassRenderer.Prepared Prepared;
	}

	/// One per scene view prepared this frame: several views' prepare steps may run before any
	/// of their draws.
	public List<ScenePrepared> Scenes = new .() ~ delete _;
	/// The textures canvases and world panels draw into, one per texture root.
	public List<GuiTextureTarget> Targets = new .() ~ DeleteContainerAndItems!(_);

	/// A preview's stencil attachment, for one size it draws at.
	public class PreviewStencil
	{
		public uint32 Width;
		public uint32 Height;
		public TextureHandle Texture = .Invalid;
		public TextureViewHandle View = .Invalid;
		public uint64 Used;
	}

	/// The previews' stencil attachments, single-sampled as the screen overlay's is, so a preview
	/// clips to rounded corners and fills complex paths as the game draws them. One per size a
	/// preview draws at (two previews of different sizes may draw in one frame, and an attachment
	/// must match its pass's size), the least recently used let go past cPreviewStencils.
	public List<PreviewStencil> PreviewStencils = new .() ~ DeleteContainerAndItems!(_);
	public const int cPreviewStencils = 4;
	public TextureFormat PreviewStencilFormat = .Undefined;
	private bool mPreviewStencilProbed = false;
	private uint64 mPreviewUses = 0;

	public ~this()
	{
		// The textures first (the GPU waited for: the scene may still sample them), then the
		// renderer (it waits for the GPU and lets its renderers go), then the modules it drew
		// with. No early return: the fields' own cleanups would be skipped.
		if ((Device != null) && (!Targets.IsEmpty || !PreviewStencils.IsEmpty))
		{
			Device.WaitIdle();
			for (let target in Targets)
				Release(target);
			for (let stencil in PreviewStencils)
				Release(stencil);
		}
		delete Renderer;
		delete Shaders;
	}

	/// `target`'s GPU objects let go; it stays, to be made again or deleted. Frames in flight may
	/// still sample or draw into them: the device keeps them until those frames are done.
	public void Release(GuiTextureTarget target)
	{
		target.Pass.Destroy();
		if (target.View.IsValid)
			Device.DestroyTextureView(ref target.View);
		if (target.Texture.IsValid)
			Device.DestroyTexture(ref target.Texture);
		target.View = .Invalid;
		target.Texture = .Invalid;
	}

	public void Release(PreviewStencil stencil)
	{
		if (stencil.View.IsValid)
			Device.DestroyTextureView(ref stencil.View);
		if (stencil.Texture.IsValid)
			Device.DestroyTexture(ref stencil.Texture);
		stencil.View = .Invalid;
		stencil.Texture = .Invalid;
	}

	/// The stencil attachment for a preview of `width` x `height`, made at first use of that size;
	/// null when the device takes no stencil format or makes no texture (the preview then draws the
	/// plain pass, its clip paths as scissors).
	public PreviewStencil EnsurePreviewStencil(uint32 width, uint32 height)
	{
		if (!mPreviewStencilProbed)
		{
			PreviewStencilFormat = StencilFormatProbe.PickStencilFormat(Device);
			mPreviewStencilProbed = true;
		}
		if (PreviewStencilFormat == .Undefined)
			return null;
		mPreviewUses++;
		for (let stencil in PreviewStencils)
		{
			if ((stencil.Width == width) && (stencil.Height == height))
			{
				stencil.Used = mPreviewUses;
				return stencil;
			}
		}
		if (PreviewStencils.Count >= cPreviewStencils)
		{
			// Frames in flight may still use the one let go: the device keeps it until they end.
			int oldest = 0;
			for (int i = 1; i < PreviewStencils.Count; i++)
			{
				if (PreviewStencils[i].Used < PreviewStencils[oldest].Used)
					oldest = i;
			}
			Release(PreviewStencils[oldest]);
			delete PreviewStencils[oldest];
			PreviewStencils.RemoveAt(oldest);
		}
		var desc = TextureDesc();
		desc.Dimension = .Texture2D;
		desc.Format = PreviewStencilFormat;
		desc.Width = width;
		desc.Height = height;
		desc.Depth = 1;
		desc.Usage = .DepthStencil;
		desc.Label = "GUI preview stencil";
		if (!(Device.CreateTexture(desc) case .Ok(let texture)))
			return null;
		let made = new PreviewStencil();
		made.Width = width;
		made.Height = height;
		made.Used = mPreviewUses;
		made.Texture = texture;
		if (!(Device.CreateTextureView(texture, .()) case .Ok(let view)))
		{
			Release(made);
			delete made;
			return null;
		}
		made.View = view;
		PreviewStencils.Add(made);
		return made;
	}

	/// `root`'s texture at `width` x `height`, made or made again at that size (the old one
	/// destroyed; the device keeps it while the scene's frames in flight sample it); null when
	/// the device makes none.
	public GuiTextureTarget EnsureTarget(SceneRoot root, Scene scene, EntityHandle entity, uint32 width, uint32 height)
	{
		GuiTextureTarget found = null;
		for (let target in Targets)
		{
			if (target.Root === root)
				found = target;
		}
		if (found == null)
		{
			found = new GuiTextureTarget();
			found.Root = root;
			found.Scene = scene;
			found.Entity = entity;
			Targets.Add(found);
		}
		found.Seen = true;
		if ((found.Texture.IsValid) && (found.Width == width) && (found.Height == height))
			return found;
		if (found.Texture.IsValid)
			Release(found);
		if (!(Device.CreateTexture(TextureDesc.RenderTarget(cTextureFormat, width, height, 1, "GUI texture")) case .Ok(let texture)))
		{
			found.Texture = .Invalid;
			return null;
		}
		found.Texture = texture;
		var viewDesc = TextureViewDesc();
		viewDesc.Format = cTextureFormat;
		if (!(Device.CreateTextureView(found.Texture, viewDesc) case .Ok(let view)))
		{
			Device.DestroyTexture(ref found.Texture);
			found.Texture = .Invalid;
			found.View = .Invalid;
			return null;
		}
		found.View = view;
		found.Pass.Configure(Device);
		found.Multisampled = found.Pass.Create(cTextureFormat, width, height);
		found.Width = width;
		found.Height = height;
		found.State = .Undefined;
		return found;
	}
}
