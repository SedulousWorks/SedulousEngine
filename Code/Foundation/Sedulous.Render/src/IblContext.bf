using System;
using Sedulous.Core;
using Sedulous.RHI;
using Sedulous.RenderGraph;

namespace Sedulous.Render;

/// ONE SCENE's image based lighting products, and the sky state they were built from.
///
/// A frame can render several scenes side by side, each with its own authored sky, so the
/// products are pooled by scene identity rather than held once on the system. Every view binds
/// its own scene's.
///
/// The fields are owned by the image based lighting system, which creates, rebuilds and
/// evicts them; a consumer reads the products and the handles.
class IblContext
{
	/// The scene this belongs to, which is the pool's key. Borrowed, and compared by identity.
	public Object Scene = null;
	/// Stamped at creation and never reused, so a cache that keys on the environment view can
	/// pair the two and notice an address that came back around after an eviction.
	public uint64 Uid = 0;
	public uint64 LastUsedFrame = 0;

	/// The source radiance, whose first level is written from the scene's sky and whose
	/// remaining levels are box downsampled for the prefilter to sample.
	public TextureHandle EnvCube = .Invalid;
	public TextureViewHandle EnvView = .Invalid;
	/// One single level view of each environment level, bound as the source when writing the
	/// next: the read then covers only that level, never the one being written.
	public TextureViewHandle[IBLSystem.cEnvMips] EnvMipViews;

	/// The prefiltered specular, one level per roughness.
	public TextureHandle PrefilterCube = .Invalid;
	public TextureViewHandle PrefilterView = .Invalid;
	/// The size the prefiltered cube was made at.
	public uint32 PrefilterResolution = 0;
	/// The nine spherical harmonic coefficients of the diffuse irradiance.
	public BufferHandle ShBuffer = .Invalid;

	public BindGroupHandle EnvBindGroup = .Invalid;
	public BindGroupHandle[IBLSystem.cEnvMips] EnvMipBindGroups;
	public BindGroupHandle ShBindGroup = .Invalid;

	/// Groups over the scene's OWN sky texture, which the context does not own.
	public BindGroupHandle ExternalEquirectBindGroup = .Invalid;
	public BindGroupHandle ExternalCubeBindGroup = .Invalid;
	public uint64 ExternalUid = 0;

	public ResourceState EnvState = .Undefined;
	public ResourceState PrefilterState = .Undefined;

	/// This frame's handles, valid once prepared. The forward reads them, so the graph orders
	/// any rebuild before the shading and puts the barriers in.
	public RGHandle PrefilterHandle = .Invalid;
	public RGHandle ShHandle = .Invalid;
	public RGHandle EnvHandle = .Invalid;

	public SkySnapshot Sky = .();
	/// The sun now.
	public Float3 SunDir = .(0.0f, -1.0f, 0.0f);
	/// The sun the products were baked with.
	public Float3 BakedSunDir = .(0.0f, -1.0f, 0.0f);
	public bool Dirty = true;

	/// From ONE system wide counter, so a value never collides across contexts and a
	/// downstream cache can key on it alone.
	public uint64 Generation = 0;
	/// The tick of the last programmatic source change this context saw.
	public uint64 SourceStamp = 0;

	/// The sky pass draws a crisp analytic disc for the untextured skies. A textured
	/// environment carries its own sun, so drawing one over it would double it.
	public bool HasSunDisc => (Sky.Mode != .HDREquirect) && (Sky.Mode != .Cubemap);
}
