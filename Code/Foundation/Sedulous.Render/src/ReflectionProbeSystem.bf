using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.Logging;
using Sedulous.RHI;
using Sedulous.RenderGraph;
using Sedulous.Shaders;

namespace Sedulous.Render;

/// Reflection probes: local, parallax corrected cubemap reflections, each fragment blending the
/// view's probes whose boxes hold it.
///
/// Three resources. The captured array holds each probe's raw six face render of the scene.
/// The prefiltered array holds its convolved specular, one level per roughness, which is what
/// the forward samples. The metadata buffer carries each probe's centre, box, blend and slice,
/// which the forward reads per fragment to test and weigh it.
///
/// A probe keeps its slice from frame to frame, keyed on a stable per entity tag, so only a
/// probe that is new or has moved captures again. That static caching is the whole point: a
/// six face render per probe per frame would cost more than the reflections are worth.
class ReflectionProbeSystem
{
	/// ONE resolution for every probe, captured and prefiltered alike: they share one cube
	/// array, and its slices cannot differ (SetResolution).
	/// The roughness of a level is its index over the last.
	public const uint32 cPrefilterMips = 5;
	public const uint32 cMaxProbes = RenderLimits.MaxReflectionProbes;
	public const TextureFormat cCubeFormat = .RGBA16Float;

	/// The face cameras' planes, which have to cover the box's inside out to distant geometry
	/// and the sky.
	public const float cCaptureNear = 0.1f;
	public const float cCaptureFar = 1000.0f;

	private const uint32 cInvalidSlot = 0xFFFFFFFF;

	private struct SlotState
	{
		public uint64 ProbeKey;
		public uint64 Signature;
		/// A full cube has been captured and prefiltered at least once.
		public bool Captured;
		/// It needs capturing again this frame.
		public bool Dirty;
		/// The probe's capture request count when last seen.
		public uint32 CaptureRequest;
		/// The frame the probe was last assigned.
		public uint64 LastSeen;
	}

	/// One scene's run of records, appended in the order the scenes are assigned.
	private struct SceneRange
	{
		public ExtractedScene Scene;
		public uint32 Base;
		public uint32 Count;
	}

	private IDevice mDevice;
	private ShaderSystem mShaders;
	/// BORROWED. Null means a resize drains the device instead.
	private GpuRetireQueue mRetire = null;
	/// The arrays' size from now on, and the size they were made at.
	private uint32 mResolution = 128;
	private uint32 mArraysResolution = 0;

	// The captured into prefiltered blit, which corrects the horizontal mirror the face
	// cameras leave. Per face two dimensional views, so the filtering stays within a face and
	// a smooth gradient like the sky shows no seam across one.
	private BindGroupLayoutHandle mBlitLayout = .Invalid;
	private PipelineLayoutHandle mBlitPipelineLayout = .Invalid;
	private RenderPipelineHandle mBlitPipeline = .Invalid;
	private TextureViewHandle[cMaxProbes * 6] mCapturedFaceViews;
	private BindGroupHandle[cMaxProbes * 6] mBlitFaceBindGroups;

	// The roughness convolution, from the corrected first level into the rest.
	private BindGroupLayoutHandle mPrefilterLayout = .Invalid;
	private PipelineLayoutHandle mPrefilterPipelineLayout = .Invalid;
	private RenderPipelineHandle mPrefilterPipeline = .Invalid;
	private uint64 mPipelineShaderVersion = 0;
	private TextureViewHandle[cMaxProbes] mPrefilterSourceViews;
	private BindGroupHandle[cMaxProbes] mPrefilterSourceBindGroups;

	private TextureHandle mCapturedCube = .Invalid;
	private TextureViewHandle mCapturedArrayView = .Invalid;
	/// Persists ACROSS frames, since the resource is imported rather than transient.
	private ResourceState mCapturedState = .Undefined;
	private bool mLayoutsInitialised = false;

	private TextureHandle mPrefilterCube = .Invalid;
	private TextureViewHandle mPrefilterArrayView = .Invalid;
	private ResourceState mPrefilterState = .Undefined;

	private BufferHandle mProbeBuffer = .Invalid;
	private SamplerHandle mSampler = .Invalid;

	private List<ProbeCaptureTask> mCaptures = new .() ~ delete _;
	private List<SceneRange> mSceneRanges = new .() ~ delete _;

	private Dictionary<uint64, uint32> mSlots = new .() ~ delete _;
	private uint32 mNextSlot = 0;
	/// BeginFrame's count, for SlotState.LastSeen.
	private uint64 mFrame = 0;
	private SlotState[cMaxProbes] mSlotStates = .();
	private GpuProbe[cMaxProbes] mCpuProbes = .();
	private uint32 mActive = 0;

	public this(IDevice device, ShaderSystem shaders)
	{
		mDevice = device;
		mShaders = shaders;
	}

	public ~this()
	{
		DestroyResources();
	}

	public Result<void> Initialize()
	{
		if (!CreateResources())
			return .Err;
		if (!CreateBlitPipeline() || !CreatePrefilterPipeline())
			return .Err;
		mPipelineShaderVersion = ShaderVersion();
		return .Ok;
	}

	/// Wires the retire queue: a resize retires the old arrays and their views, rather than
	/// freeing them while a frame in flight may still sample them. Null drains instead.
	public void SetRetireQueue(GpuRetireQueue retire) => mRetire = retire;

	/// Every probe's face resolution from now on (a quality level's environment tier). At the
	/// next BeginFrame the arrays are remade at it, and every probe is captured once more.
	public void SetResolution(uint32 resolution) => mResolution = Math.Clamp(resolution, (uint32)32, (uint32)512);
	/// The arrays' size: BeginFrame keeps them at the one set.
	public uint32 Resolution => mResolution;

	/// Opens the frame, clearing the record accumulation. The slots and what has been captured
	/// persist; only this frame's ranges and capture list are per frame.
	public void BeginFrame()
	{
		// Another resolution (a quality level's environment tier): the arrays are remade at it,
		// and every probe is captured again, once (an uncaptured slot is dirty at its next
		// Assign).
		if ((mCapturedCube.IsValid) && (mArraysResolution != mResolution))
		{
			let previous = mArraysResolution;
			ReleaseArrays();
			if (!CreateArrays())
			{
				GlobalLog(.Error, "Render: reflection probes: the arrays did not remake at {}; back to {}", mResolution, previous);
				ReleaseArrays();
				mResolution = previous;
				CreateArrays();
			}
			for (var state in ref mSlotStates)
				state.Captured = false;
		}

		let shaderVersion = ShaderVersion();
		if (shaderVersion != mPipelineShaderVersion)
		{
			// The layouts and the cached groups survive a reload; only the pipelines rebuild.
			if (mBlitPipeline.IsValid)
				mDevice.DestroyRenderPipeline(ref mBlitPipeline);
			if (mPrefilterPipeline.IsValid)
				mDevice.DestroyRenderPipeline(ref mPrefilterPipeline);

			CreateBlitPipeline();
			CreatePrefilterPipeline();
			mPipelineShaderVersion = shaderVersion;
		}

		mFrame++;
		mActive = 0;
		mCaptures.Clear();
		mSceneRanges.Clear();
	}

	/// Maps ONE SCENE's probes onto their persistent slots and appends their records to this
	/// frame's buffer. Called once per extracted scene per frame; a scene assigned twice, which
	/// is what several views of one scene amount to, is a no op the second time.
	///
	/// A probe is marked for capture when it takes a new slot or its transform has changed.
	/// A slot passes to another probe only once its own was not assigned in a frame (SlotFor).
	/// Probes beyond the limit are dropped.
	public uint32 Assign(ExtractedScene scene, Span<ReflectionProbe> probes)
	{
		for (let existing in mSceneRanges)
		{
			// This frame's records for a scene are the same whichever view asks.
			if (existing.Scene == scene)
				return mActive;
		}

		var range = SceneRange();
		range.Scene = scene;
		range.Base = mActive;

		for (let probe in probes)
		{
			if (mActive >= cMaxProbes)
				break;

			let slot = SlotFor(probe.Key);
			if (slot == cInvalidSlot)
				continue;

			let boxMin = probe.Center - probe.HalfExtents;
			let boxMax = probe.Center + probe.HalfExtents;

			var record = GpuProbe();
			record.Center = probe.Center;
			record.Intensity = probe.Intensity;
			record.BoxMin = boxMin;
			record.BlendDistance = probe.BlendDistance;
			record.BoxMax = boxMax;
			record.Slice = (float)slot;
			record.MipCount = (float)cPrefilterMips;
			record.Priority = (float)probe.Priority;
			record.Parallax = probe.Parallax ? 1.0f : 0.0f;
			mCpuProbes[mActive] = record;

			let signature = TransformSignature(probe);
			if (!mSlotStates[slot].Captured || (mSlotStates[slot].Signature != signature)
				|| (probe.Update == .Realtime) || (mSlotStates[slot].CaptureRequest != probe.CaptureRequest))
				mSlotStates[slot].Dirty = true;

			mSlotStates[slot].Signature = signature;
			mSlotStates[slot].CaptureRequest = probe.CaptureRequest;
			mSlotStates[slot].ProbeKey = probe.Key;
			mSlotStates[slot].LastSeen = mFrame;

			if (mSlotStates[slot].Dirty)
			{
				// Deduplicated BY SLOT: a scene assigned twice, or a reused key, must not
				// queue the same capture again.
				var queued = false;
				for (let task in mCaptures)
				{
					if (task.Slot == slot)
					{
						queued = true;
						break;
					}
				}

				// The capture renders THIS probe's own scene, never another's geometry.
				if (!queued)
					mCaptures.Add(.(slot, probe.Center, scene));
			}

			mActive++;
		}

		range.Count = mActive - range.Base;
		mSceneRanges.Add(range);
		return mActive;
	}

	/// This frame's record range for a scene.
	public ProbeRange RangeFor(ExtractedScene scene)
	{
		for (let range in mSceneRanges)
		{
			if (range.Scene == scene)
				return .(range.Base, range.Count);
		}
		return .();
	}

	public uint32 ActiveCount => mActive;
	public Span<GpuProbe> CpuProbes => .(&mCpuProbes[0], (int)mActive);

	/// Copies this frame's records into the metadata buffer. Once per frame, after assigning.
	public void Upload()
	{
		if ((!mProbeBuffer.IsValid) || (mActive == 0))
			return;

		let mapped = mDevice.Map(mProbeBuffer);
		if (mapped != null)
		{
			Internal.MemCpy(mapped, &mCpuProbes[0], (int)mActive * sizeof(GpuProbe));
			mDevice.Unmap(mProbeBuffer);
		}
	}

	public Span<ProbeCaptureTask> Captures => mCaptures;
	public static uint32 LayerBase(uint32 slot) => slot * 6;

	public void MarkCaptured(uint32 slot)
	{
		if (slot < cMaxProbes)
		{
			mSlotStates[slot].Captured = true;
			mSlotStates[slot].Dirty = false;
		}
	}

	/// Puts the WHOLE captured array into a readable state once, outside the graph, so the
	/// slices no probe has claimed are not left undefined when the forward binds the array. It
	/// only does anything the first time.
	public void InitLayouts(ICommandEncoder encoder)
	{
		if (mLayoutsInitialised)
			return;

		encoder.TransitionTexture(mCapturedCube, .Undefined, .ShaderRead);
		encoder.TransitionTexture(mPrefilterCube, .Undefined, .ShaderRead);
		mCapturedState = .ShaderRead;
		mPrefilterState = .ShaderRead;
		mLayoutsInitialised = true;
	}

	/// Imports the captured array whole; the capture passes target individual layers through
	/// their own subresource ranges. Its state persists across frames, as the shadow atlas's
	/// does.
	public RGHandle ImportCaptured(RenderGraph graph)
	{
		let handle = graph.ImportTarget("probes.captured", mCapturedCube, mCapturedArrayView,
			ResourceState.ShaderRead, mCapturedState);
		mCapturedState = .ShaderRead;
		return handle;
	}

	/// Imports the prefiltered array, which is a SEPARATE texture from the captured one and
	/// never a capture target, so there is no read against write between the two.
	public RGHandle ImportPrefiltered(RenderGraph graph)
	{
		let handle = graph.ImportTarget("probes.prefilter", mPrefilterCube, mPrefilterArrayView,
			ResourceState.ShaderRead, mPrefilterState);
		mPrefilterState = .ShaderRead;
		return handle;
	}

	/// Bridges the captured faces into the prefiltered array's first level, correcting the
	/// horizontal mirror the face cameras leave. That level stays sharp, being roughness
	/// nought; the convolution below fills the rougher ones.
	public void DeclareBlit(RenderGraph graph, RGHandle captured, RGHandle prefiltered,
		uint32 slot)
	{
		// A shader broken mid reload: skip until it compiles again.
		if (!mBlitPipeline.IsValid)
			return;

		for (uint32 face = 0; face < 6; face++)
		{
			let faceBindGroup = EnsureFaceBlit(slot, face);
			if (!faceBindGroup.IsValid)
				continue;

			graph.AddRenderPass("probes.blit", scope (builder) =>
				{
					builder.SetColorTarget(0, prefiltered, .Clear, .Store, .Black,
						.(0, 0, slot * 6 + face, 1));
					builder.ReadTexture(captured);
					builder.SetViewport(0, 0, mArraysResolution, mArraysResolution);
					builder.NeverCull();

					builder.SetExecute(new (encoder) =>
						{
							encoder.SetPipeline(mBlitPipeline);
							encoder.SetBindGroup(0, faceBindGroup);
							encoder.Draw(3, 1, 0, 0);
						});
				});
		}
	}

	/// Convolves the prefiltered first level into the rougher ones. The graph orders it after
	/// the blit, which wrote that level, through the handle they share.
	public void DeclarePrefilter(RenderGraph graph, RGHandle prefiltered, uint32 slot)
	{
		if (!mPrefilterPipeline.IsValid)
			return;

		let sourceBindGroup = EnsurePrefilterSource(slot);
		if (!sourceBindGroup.IsValid)
			return;

		for (uint32 mip = 1; mip < cPrefilterMips; mip++)
		{
			let roughness = (float)mip / (float)(cPrefilterMips - 1);
			let resolution = Math.Max(mArraysResolution >> mip, 1);

			for (uint32 face = 0; face < 6; face++)
			{
				graph.AddRenderPass("probes.prefilter", scope (builder) =>
					{
						builder.ReadTexture(prefiltered, .(0, 1, slot * 6, 6));
						builder.SetColorTarget(0, prefiltered, .Clear, .Store, .Black,
							.(mip, 1, slot * 6 + face, 1));
						builder.SetViewport(0, 0, resolution, resolution);
						builder.NeverCull();

						builder.SetExecute(new (encoder) =>
							{
								var push = ProbePrefilterPush();
								push.FaceIndex = (int32)face;
								push.Roughness = roughness;

								encoder.SetPipeline(mPrefilterPipeline);
								encoder.SetBindGroup(0, sourceBindGroup);
								encoder.SetPushConstants(.Fragment, 0, sizeof(ProbePrefilterPush),
									&push);
								encoder.Draw(3, 1, 0, 0);
							});
					});
			}
		}
	}

	/// The captured array as a sample view, which the forward binds directly for its sharp
	/// first level. The same view the import uses, so there is one allocation of it.
	public TextureViewHandle CapturedSampleView => mCapturedArrayView;
	public TextureViewHandle PrefilterArrayView => mPrefilterArrayView;
	public BufferHandle ProbeBuffer => mProbeBuffer;
	public SamplerHandle Sampler => mSampler;

	private uint64 ShaderVersion()
	{
		return mShaders.Version("probe_blit_vs") + mShaders.Version("probe_blit_ps")
			+ mShaders.Version("probe_prefilter_ps");
	}

	/// The stable slot for a key: the one it already has, else the next never used, else the slot
	/// of the probe seen longest ago that no scene assigned this frame (a probe gone, or one in a
	/// scene no longer drawn, which captures again if it comes back). With every slot holding a
	/// probe of this frame, none.
	private uint32 SlotFor(uint64 key)
	{
		if (mSlots.TryGetValue(key, let existing))
			return existing;

		var slot = cInvalidSlot;
		if (mNextSlot < cMaxProbes)
		{
			slot = mNextSlot++;
		}
		else
		{
			for (uint32 i = 0; i < cMaxProbes; i++)
			{
				let lastSeen = mSlotStates[i].LastSeen;
				if ((lastSeen < mFrame) && ((slot == cInvalidSlot) || (lastSeen < mSlotStates[slot].LastSeen)))
					slot = i;
			}
			if (slot == cInvalidSlot)
				return cInvalidSlot;

			// Not captured: the new probe captures into it.
			mSlots.Remove(mSlotStates[slot].ProbeKey);
			mSlotStates[slot] = .();
		}

		mSlots[key] = slot;
		return slot;
	}

	/// A cheap signature over what a capture depends on. Exact equality is all that is wanted
	/// here: the question is only whether it changed since last frame.
	private static uint64 TransformSignature(ReflectionProbe probe)
	{
		var hash = FnvOffsetBasis;

		mixin Mix(float value)
		{
			var v = value;
			hash ^= (uint64)*(uint32*)&v;
			hash = hash &* FnvPrime;
		}

		Mix!(probe.Center.X);
		Mix!(probe.Center.Y);
		Mix!(probe.Center.Z);
		Mix!(probe.HalfExtents.X);
		Mix!(probe.HalfExtents.Y);
		Mix!(probe.HalfExtents.Z);
		return hash;
	}

	private bool CreateResources()
	{
		if (!CreateArrays())
			return false;

		// The metadata, host visible so the forward reads this frame's records directly. It is
		// small enough that streaming it through a staging buffer would cost more than it saves.
		var bufferDesc = BufferDesc();
		bufferDesc.Size = sizeof(GpuProbe) * cMaxProbes;
		bufferDesc.Usage = .StorageRead;
		bufferDesc.Memory = .CpuToGpu;
		bufferDesc.Label = "probes.meta";
		if (!(mDevice.CreateBuffer(bufferDesc) case .Ok(let probeBuffer)))
			return false;
		mProbeBuffer = probeBuffer;

		var samplerDesc = SamplerDesc();
		samplerDesc.MinFilter = .Linear;
		samplerDesc.MagFilter = .Linear;
		samplerDesc.MipmapFilter = .Linear;
		samplerDesc.AddressU = .ClampToEdge;
		samplerDesc.AddressV = .ClampToEdge;
		samplerDesc.AddressW = .ClampToEdge;
		samplerDesc.Label = "probes.sampler";
		if (!(mDevice.CreateSampler(samplerDesc) case .Ok(let sampler)))
			return false;
		mSampler = sampler;

		return true;
	}

	/// The captured and prefiltered cube arrays and their array views, at the current
	/// resolution.
	private bool CreateArrays()
	{
		let layers = cMaxProbes * 6;

		// The captured array: the raw six face render per probe, which the blit samples.
		var capturedDesc = TextureDesc();
		capturedDesc.Format = cCubeFormat;
		capturedDesc.Width = mResolution;
		capturedDesc.Height = mResolution;
		capturedDesc.ArrayLayerCount = layers;
		capturedDesc.MipLevelCount = 1;
		capturedDesc.Usage = .RenderTarget | .Sampled | .CopySrc;
		capturedDesc.Label = "probes.captured";
		if (!(mDevice.CreateTexture(capturedDesc) case .Ok(let capturedCube)))
			return false;
		mCapturedCube = capturedCube;

		var capturedViewDesc = TextureViewDesc();
		capturedViewDesc.Format = cCubeFormat;
		capturedViewDesc.Dimension = .TextureCubeArray;
		capturedViewDesc.ArrayLayerCount = layers;
		capturedViewDesc.MipLevelCount = 1;
		if (!(mDevice.CreateTextureView(capturedCube, capturedViewDesc) case .Ok(let capturedView)))
			return false;
		mCapturedArrayView = capturedView;

		// The prefiltered array, one level per roughness, which the forward samples.
		var prefilterDesc = TextureDesc();
		prefilterDesc.Format = cCubeFormat;
		prefilterDesc.Width = mResolution;
		prefilterDesc.Height = mResolution;
		prefilterDesc.ArrayLayerCount = layers;
		prefilterDesc.MipLevelCount = cPrefilterMips;
		prefilterDesc.Usage = .RenderTarget | .Sampled | .CopyDst;
		prefilterDesc.Label = "probes.prefilter";
		if (!(mDevice.CreateTexture(prefilterDesc) case .Ok(let prefilterCube)))
			return false;
		mPrefilterCube = prefilterCube;

		var prefilterViewDesc = TextureViewDesc();
		prefilterViewDesc.Format = cCubeFormat;
		prefilterViewDesc.Dimension = .TextureCubeArray;
		prefilterViewDesc.ArrayLayerCount = layers;
		prefilterViewDesc.MipLevelCount = cPrefilterMips;
		if (!(mDevice.CreateTextureView(prefilterCube, prefilterViewDesc) case .Ok(let preView)))
			return false;
		mPrefilterArrayView = preView;

		mArraysResolution = mResolution;
		// The new arrays start undefined: their layouts are set once more.
		mCapturedState = .Undefined;
		mPrefilterState = .Undefined;
		mLayoutsInitialised = false;
		return true;
	}

	/// The arrays and every slot's face views and bind groups over them: retired where a queue
	/// is wired (a frame in flight may still sample them), else after draining the device.
	private void ReleaseArrays()
	{
		if (mRetire == null)
			mDevice.WaitIdle();
		for (int i < cMaxProbes * 6)
		{
			DropGroup(ref mBlitFaceBindGroups[i]);
			DropView(ref mCapturedFaceViews[i]);
		}
		for (int i < cMaxProbes)
		{
			DropGroup(ref mPrefilterSourceBindGroups[i]);
			DropView(ref mPrefilterSourceViews[i]);
		}
		DropView(ref mPrefilterArrayView);
		DropTexture(ref mPrefilterCube);
		DropView(ref mCapturedArrayView);
		DropTexture(ref mCapturedCube);
		mArraysResolution = 0;
	}

	private void DropGroup(ref BindGroupHandle group)
	{
		if (!group.IsValid)
			return;
		if (mRetire != null)
			mRetire.Retire(group);
		else
			mDevice.DestroyBindGroup(ref group);
		group = .Invalid;
	}

	private void DropView(ref TextureViewHandle view)
	{
		if (!view.IsValid)
			return;
		if (mRetire != null)
			mRetire.Retire(view);
		else
			mDevice.DestroyTextureView(ref view);
		view = .Invalid;
	}

	private void DropTexture(ref TextureHandle texture)
	{
		if (!texture.IsValid)
			return;
		if (mRetire != null)
			mRetire.Retire(texture);
		else
			mDevice.DestroyTexture(ref texture);
		texture = .Invalid;
	}

	private bool CreateBlitPipeline()
	{
		let vertex = mShaders.GetVariant("probe_blit_vs", .Vertex, .None);
		let fragment = mShaders.GetVariant("probe_blit_ps", .Fragment, .None);
		if ((!vertex.IsValid) || (!fragment.IsValid))
			return false;

		// The layouts survive a shader reload.
		if (!mBlitLayout.IsValid)
		{
			// An ARRAY view, not a plain two dimensional one: the source is ONE LAYER of the
			// captured array, and a plain two dimensional view cannot address a layer other
			// than the first on every backend. The per face view carries the slice, and the
			// shader samples the first of it.
			var entries = BindGroupLayoutEntry[2](
				BindGroupLayoutEntry.SampledTexture(0, .Fragment, .Texture2DArray),
				BindGroupLayoutEntry.Sampler(0, .Fragment));

			var layoutDesc = BindGroupLayoutDesc();
			layoutDesc.Entries = .(&entries[0], 2);
			if (!(mDevice.CreateBindGroupLayout(layoutDesc) case .Ok(let layout)))
				return false;
			mBlitLayout = layout;

			var layouts = BindGroupLayoutHandle[1](mBlitLayout);
			var pipelineLayoutDesc = PipelineLayoutDesc();
			pipelineLayoutDesc.BindGroupLayouts = .(&layouts[0], 1);
			if (!(mDevice.CreatePipelineLayout(pipelineLayoutDesc) case .Ok(let pipelineLayout)))
				return false;
			mBlitPipelineLayout = pipelineLayout;
		}

		mBlitPipeline = MakeFullscreenPipeline(vertex, fragment, mBlitPipelineLayout,
			"probes.blit");
		return mBlitPipeline.IsValid;
	}

	/// The single face view and its group, built the first time a slot's face is blitted.
	/// Sampling the one layer keeps the filtering inside the face, so there are no seams.
	private BindGroupHandle EnsureFaceBlit(uint32 slot, uint32 face)
	{
		let index = (int)(slot * 6 + face);
		if (mBlitFaceBindGroups[index].IsValid)
			return mBlitFaceBindGroups[index];

		var viewDesc = TextureViewDesc();
		viewDesc.Format = cCubeFormat;
		viewDesc.Dimension = .Texture2DArray;
		viewDesc.BaseArrayLayer = (uint32)index;
		viewDesc.ArrayLayerCount = 1;
		viewDesc.MipLevelCount = 1;
		if (!(mDevice.CreateTextureView(mCapturedCube, viewDesc) case .Ok(let view)))
			return .Invalid;
		mCapturedFaceViews[index] = view;

		mBlitFaceBindGroups[index] = MakeSourceBindGroup(mBlitLayout, view);
		return mBlitFaceBindGroups[index];
	}

	private bool CreatePrefilterPipeline()
	{
		let vertex = mShaders.GetVariant("probe_blit_vs", .Vertex, .None);
		let fragment = mShaders.GetVariant("probe_prefilter_ps", .Fragment, .None);
		if ((!vertex.IsValid) || (!fragment.IsValid))
			return false;

		if (!mPrefilterLayout.IsValid)
		{
			// An ARRAY view for the same reason as the blit's: the source is ONE CUBE of the
			// array, and a plain cube view cannot address a first face other than nought.
			var entries = BindGroupLayoutEntry[2](
				BindGroupLayoutEntry.SampledTexture(0, .Fragment, .TextureCubeArray),
				BindGroupLayoutEntry.Sampler(0, .Fragment));

			var layoutDesc = BindGroupLayoutDesc();
			layoutDesc.Entries = .(&entries[0], 2);
			if (!(mDevice.CreateBindGroupLayout(layoutDesc) case .Ok(let layout)))
				return false;
			mPrefilterLayout = layout;

			var layouts = BindGroupLayoutHandle[1](mPrefilterLayout);
			var pushRange = PushConstantRange();
			pushRange.Stages = .Fragment;
			pushRange.Offset = 0;
			pushRange.Size = sizeof(ProbePrefilterPush);

			var pipelineLayoutDesc = PipelineLayoutDesc();
			pipelineLayoutDesc.BindGroupLayouts = .(&layouts[0], 1);
			pipelineLayoutDesc.PushConstantRanges = .(&pushRange, 1);
			if (!(mDevice.CreatePipelineLayout(pipelineLayoutDesc) case .Ok(let pipelineLayout)))
				return false;
			mPrefilterPipelineLayout = pipelineLayout;
		}

		mPrefilterPipeline = MakeFullscreenPipeline(vertex, fragment, mPrefilterPipelineLayout,
			"probes.prefilter");
		return mPrefilterPipeline.IsValid;
	}

	/// The slot's own cube view of the first level, which is the convolution's source.
	private BindGroupHandle EnsurePrefilterSource(uint32 slot)
	{
		if (mPrefilterSourceBindGroups[slot].IsValid)
			return mPrefilterSourceBindGroups[slot];

		var viewDesc = TextureViewDesc();
		viewDesc.Format = cCubeFormat;
		viewDesc.Dimension = .TextureCubeArray;
		viewDesc.BaseMipLevel = 0;
		viewDesc.MipLevelCount = 1;
		viewDesc.BaseArrayLayer = slot * 6;
		viewDesc.ArrayLayerCount = 6;
		if (!(mDevice.CreateTextureView(mPrefilterCube, viewDesc) case .Ok(let view)))
			return .Invalid;
		mPrefilterSourceViews[slot] = view;

		mPrefilterSourceBindGroups[slot] = MakeSourceBindGroup(mPrefilterLayout, view);
		return mPrefilterSourceBindGroups[slot];
	}

	private BindGroupHandle MakeSourceBindGroup(BindGroupLayoutHandle layout, TextureViewHandle view)
	{
		var entries = BindGroupEntry[2](
			BindGroupEntry.TextureEntry(view),
			BindGroupEntry.SamplerEntry(mSampler));

		var desc = BindGroupDesc();
		desc.Layout = layout;
		desc.Entries = .(&entries[0], 2);

		if (!(mDevice.CreateBindGroup(desc) case .Ok(let bindGroup)))
			return .Invalid;
		return bindGroup;
	}

	private RenderPipelineHandle MakeFullscreenPipeline(ShaderModuleHandle vertex, ShaderModuleHandle fragment,
		PipelineLayoutHandle layout, StringView label)
	{
		var color = ColorTargetState();
		color.Format = cCubeFormat;

		var fragmentState = FragmentState();
		fragmentState.Shader = .(fragment, .Fragment);
		fragmentState.Targets = .(&color, 1);

		var desc = RenderPipelineDesc();
		desc.Layout = layout;
		desc.Vertex.Shader = .(vertex, .Vertex);
		desc.Fragment = fragmentState;
		desc.Primitive.Topology = .TriangleList;
		desc.Primitive.CullMode = .None;
		desc.Label = label;

		if (!(mDevice.CreateRenderPipeline(desc) case .Ok(let pipeline)))
			return .Invalid;
		return pipeline;
	}

	private void DestroyResources()
	{
		if (mDevice == null)
			return;

		for (int i < cMaxProbes * 6)
		{
			if (mBlitFaceBindGroups[i].IsValid)
				mDevice.DestroyBindGroup(ref mBlitFaceBindGroups[i]);
			if (mCapturedFaceViews[i].IsValid)
				mDevice.DestroyTextureView(ref mCapturedFaceViews[i]);
		}

		for (int i < cMaxProbes)
		{
			if (mPrefilterSourceBindGroups[i].IsValid)
				mDevice.DestroyBindGroup(ref mPrefilterSourceBindGroups[i]);
			if (mPrefilterSourceViews[i].IsValid)
				mDevice.DestroyTextureView(ref mPrefilterSourceViews[i]);
		}

		if (mPrefilterPipeline.IsValid)
			mDevice.DestroyRenderPipeline(ref mPrefilterPipeline);
		if (mPrefilterPipelineLayout.IsValid)
			mDevice.DestroyPipelineLayout(ref mPrefilterPipelineLayout);
		if (mPrefilterLayout.IsValid)
			mDevice.DestroyBindGroupLayout(ref mPrefilterLayout);

		if (mBlitPipeline.IsValid)
			mDevice.DestroyRenderPipeline(ref mBlitPipeline);
		if (mBlitPipelineLayout.IsValid)
			mDevice.DestroyPipelineLayout(ref mBlitPipelineLayout);
		if (mBlitLayout.IsValid)
			mDevice.DestroyBindGroupLayout(ref mBlitLayout);

		if (mPrefilterArrayView.IsValid)
			mDevice.DestroyTextureView(ref mPrefilterArrayView);
		if (mPrefilterCube.IsValid)
			mDevice.DestroyTexture(ref mPrefilterCube);
		if (mCapturedArrayView.IsValid)
			mDevice.DestroyTextureView(ref mCapturedArrayView);
		if (mCapturedCube.IsValid)
			mDevice.DestroyTexture(ref mCapturedCube);
		if (mProbeBuffer.IsValid)
			mDevice.DestroyBuffer(ref mProbeBuffer);
		if (mSampler.IsValid)
			mDevice.DestroySampler(ref mSampler);
	}
}
