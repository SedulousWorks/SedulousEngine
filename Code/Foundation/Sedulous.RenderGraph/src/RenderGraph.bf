using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Profiler;
using Sedulous.RHI;
using internal Sedulous.RenderGraph;

namespace Sedulous.RenderGraph;

/// The orchestrator.
///
/// Work is DECLARED as passes with their resource accesses; the graph then works out the
/// dependencies from those declarations, culls whatever nothing consumes, sorts what is left,
/// allocates and pools the transient resources, inserts the barriers, and runs the pass
/// bodies into a command encoder.
///
/// Compile works with NO ENCODER, which is what makes the whole of the graph's logic testable
/// headless: culling, ordering and allocation are decided before a single command is recorded.
class RenderGraph
{
	private IDevice mDevice;
	private RenderGraphConfig mConfig;

	private List<RenderGraphResource> mResources = new .() ~ delete _;
	/// Names the resources; a handle's slot is its resource's place in mResources.
	private HandlePool<RGResourceTag, RenderGraphResource> mHandles = new .() ~ delete _;
	private List<RenderGraphPass> mPasses = new .() ~ delete _;
	private List<int32> mExecutionOrder = new .() ~ delete _;
	/// Per resource: the execution position it takes its final state after, or -1.
	private List<int32> mFinalAfter = new .() ~ delete _;
	private bool mIsCompiled = false;

	// What compiling works in, kept between frames: a graph is compiled every frame, and lists made
	// anew each time would be allocated and freed every frame.
	/// Per pass: what it reads, and what it writes.
	private List<List<RGResourceAccess>> mInputs = new .() ~ DeleteContainerAndItems!(_);
	private List<List<RGResourceAccess>> mOutputs = new .() ~ DeleteContainerAndItems!(_);
	private ReadCoverage mCoverage = new .() ~ delete _;
	/// Per pass: the passes that wait for it, and how many it still waits for.
	private List<List<int32>> mDependents = new .() ~ DeleteContainerAndItems!(_);
	private List<int32> mWaitingFor = new .() ~ delete _;
	private List<int32> mReady = new .() ~ delete _;
	/// The per pass lists compiling has made, for as long as the graph lives.
	internal int CompileListsMade { get; private set; }

	private BarrierSolver mBarrierSolver = new .() ~ delete _;
	private TransientTexturePool mTexturePool = null ~ delete _;
	private TransientBufferPool mBufferPool = null ~ delete _;
	/// The records of the passes and resources a reset lets go, for the next frame's: a graph is
	/// declared anew every frame, and records made anew each time were allocated every frame.
	private List<RenderGraphPass> mFreePasses = new .() ~ DeleteContainerAndItems!(_);
	private List<RenderGraphResource> mFreeResources = new .() ~ DeleteContainerAndItems!(_);
	/// A bundle pass's bundles, while it records. The pass's owner keeps the bundles themselves.
	private List<IRenderBundle> mBundles = new .() ~ delete _;
	/// The pass and resource records made, for as long as the graph lives.
	internal int PassRecordsMade { get; private set; }
	internal int ResourceRecordsMade { get; private set; }
	/// The barrier solver's state trackers made, for as long as the graph lives.
	internal int TrackersMade => mBarrierSolver.TrackersMade;
	/// The transient buffers kept for reuse, between frames.
	internal int PooledBufferCount => (mBufferPool != null) ? mBufferPool.Count : 0;
	/// One list per buffering slot: a deletion waits a whole cycle before it happens.
	private List<List<DeferredDeletion>> mDeferredDeletions = new .() ~ DeleteContainerAndItems!(_);
	/// The per subresource views made this frame, which live only as long as the pass that
	/// wanted them.
	private List<TextureViewHandle> mSubresourceViews = new .() ~ delete _;

	/// Made the first frame the profiler is armed; never, where the device has no timestamps.
	private GraphProfiler mGpuProfiler = null ~ delete _;
	private bool mGpuProfilerUnavailable = false;
	/// Pass names as the profiler's ids, interned once each (a graph names the same passes every
	/// frame), for the profiler they were interned in. Keys owned.
	private Dictionary<String, uint32> mProfileNames = new .() ~ DeleteDictionaryAndKeys!(_);
	private Sedulous.Profiler.Profiler mProfileNamesOwner = null;

	private int32 mFrameIndex = 0;
	private uint32 mOutputWidth = 1920;
	private uint32 mOutputHeight = 1080;
	/// Stamped on each freshly created transient texture, so a consumer can tell one physical
	/// texture from the next even when the address comes back around.
	private uint64 mNextTransientGeneration = 0;

	/// The device is BORROWED and may be null, which is the headless path: everything
	/// compiles and nothing is allocated.
	public this(IDevice device, RenderGraphConfig config = .())
	{
		mDevice = device;
		mConfig = config;

		if (device != null)
		{
			mTexturePool = new TransientTexturePool(device);
			mBufferPool = new TransientBufferPool(device);
		}

		let slots = (config.FrameBufferCount > 0) ? config.FrameBufferCount : 1;
		for (int32 i = 0; i < slots; i++)
			mDeferredDeletions.Add(new List<DeferredDeletion>());
	}

	public ~this()
	{
		for (let list in mDeferredDeletions)
		{
			for (var deletion in ref list)
				deletion.Execute(mDevice);
		}

		ClearAndDeleteItems!(mPasses);
		for (let resource in mResources)
		{
			if (resource != null)
				delete resource;
		}
	}

	// ---- the output size, which the relative size modes resolve against ----

	public void SetOutputSize(uint32 width, uint32 height)
	{
		mOutputWidth = width;
		mOutputHeight = height;
	}

	public uint32 OutputWidth => mOutputWidth;
	public uint32 OutputHeight => mOutputHeight;

	// ---- the frame ----

	public void BeginFrame(int32 frameIndex)
	{
		mFrameIndex = frameIndex;
		FlushDeferred(frameIndex);
		ClearPasses();
		RecycleNonPersistent();
		mIsCompiled = false;
	}

	/// Culls, orders and allocates. Safe with NO encoder, which is how the tests reach it.
	public Result<void> Compile()
	{
		if (mPasses.IsEmpty)
			return .Ok;

		BuildResourceReferences();
		GatherAccesses();
		CullPasses();
		BuildDependencies();
		if (TopologicalSort() case .Err)
			return .Err;

		AllocateTransientResources();
		mIsCompiled = true;
		return .Ok;
	}

	/// Compiles if it has not been, then records into the encoder. A null encoder compiles
	/// and stops.
	public Result<void> Execute(ICommandEncoder encoder)
	{
		if (!mIsCompiled)
		{
			if (Compile() case .Err)
				return .Err;
		}

		if (encoder == null)
			return .Ok;

		mBarrierSolver.Reset(ResourceSpan());

#if !SHIPPING
		// While the profiler is armed, every executed pass is a CPU scope (its recording) and,
		// where the device has timestamps, a GPU pass of this frame (GraphProfiler).
		let cpuProfiler = GlobalProfiler();
		let profiling = (cpuProfiler != null) && cpuProfiler.Armed;
		let gpuProfiler = BeginGpuProfiling(encoder, cpuProfiler);
#endif

		// Where each imported texture with a final state is used for the last time, as a
		// position in the execution order: it takes its final state right after that pass.
		mFinalAfter.Clear();
		mFinalAfter.Resize(mResources.Count);
		for (int i < mFinalAfter.Count)
			mFinalAfter[i] = -1;
		for (int position < mExecutionOrder.Count)
		{
			let pass = mPasses[mExecutionOrder[position]];
			if (pass.IsCulled)
				continue;
			for (let access in pass.Accesses)
			{
				if (access.Handle.IsValid && (access.Handle.Index < (uint32)mFinalAfter.Count))
					mFinalAfter[(int)access.Handle.Index] = (int32)position;
			}
		}

		for (int position < mExecutionOrder.Count)
		{
			let pass = mPasses[mExecutionOrder[position]];
			if (pass.IsCulled)
				continue;
			if ((pass.Condition != null) && !pass.Condition())
				continue;

			// A pass's CPU cost (barriers and record or execute, any bundle build or wait included)
			// as a scope under its name: the graph's execute is often CPU bound while the GPU is
			// idle.
#if !SHIPPING
			var passScope = false;
			if (profiling)
			{
				let passName = ProfileNameFor(cpuProfiler, pass.Name);
				passScope = cpuProfiler.BeginScope(passName);
				if (gpuProfiler != null)
					gpuProfiler.BeginPass(encoder, passName);
			}
#endif
			encoder.BeginDebugLabel(pass.Name);

			mBarrierSolver.EmitBarriers(pass, ResourceSpan(), encoder);

			switch (pass.Type)
			{
			case .Render: ExecuteRenderPass(pass, encoder);
			case .Compute: ExecuteComputePass(pass, encoder);
			case .Copy: ExecuteCopyPass(pass, encoder);
			}

			mBarrierSolver.EmitReadableAfterWriteBarriers(pass, ResourceSpan(), encoder);
			for (let access in pass.Accesses)
			{
				if (access.Handle.IsValid && (access.Handle.Index < (uint32)mFinalAfter.Count)
					&& (mFinalAfter[(int)access.Handle.Index] == (int32)position))
				{
					mBarrierSolver.EmitFinalTransition((int32)access.Handle.Index, ResourceSpan(), encoder);
					mFinalAfter[(int)access.Handle.Index] = -1; // once, however many accesses
				}
			}
			encoder.EndDebugLabel();
#if !SHIPPING
			if (gpuProfiler != null)
				gpuProfiler.EndPass(encoder);
			if (passScope)
				cpuProfiler.EndScope();
#endif
		}

#if !SHIPPING
		if (gpuProfiler != null)
			gpuProfiler.EndFrame(encoder);
#endif

		mBarrierSolver.EmitFinalTransitions(ResourceSpan(), encoder);
		mBarrierSolver.UpdatePersistentStates(ResourceSpan());

		// The per subresource views made this frame go on the deferred list: the commands
		// that reference them have not run yet.
		if (!mSubresourceViews.IsEmpty)
		{
			let deletions = DeferredSlot();
			for (let view in mSubresourceViews)
			{
				var deletion = DeferredDeletion();
				deletion.View = view;
				deletions.Add(deletion);
			}
			mSubresourceViews.Clear();
		}

		ReturnTransientResources();
		return .Ok;
	}

	public void EndFrame()
	{
		mIsCompiled = false;
		if (mTexturePool != null)
			mTexturePool.EndFrame();
		if (mBufferPool != null)
			mBufferPool.EndFrame();
	}

	/// Clears the passes while KEEPING the persistent resources' state, which is what a
	/// second view rendered in the same frame needs.
	public void Reset()
	{
		ReturnTransientResources();
		ClearPasses();
		RecycleNonPersistent();
		mIsCompiled = false;
	}

	// ---- declaring resources ----

	public RGHandle CreateTransient(StringView name, RGTextureDesc desc)
	{
		let resource = NewResource(name, .Texture, .Transient);
		var resolved = desc;
		resolved.Resolve(mOutputWidth, mOutputHeight);
		resource.TextureDesc = resolved;
		return AddResource(resource);
	}

	public RGHandle CreateTransientBuffer(StringView name, RGBufferDesc desc)
	{
		let resource = NewResource(name, .Buffer, .Transient);
		resource.BufferDesc = desc;
		return AddResource(resource);
	}

	/// Registers a texture that survives frames. NOT OWNED: the caller made it and keeps it.
	public RGHandle RegisterPersistent(StringView name, TextureHandle texture, TextureViewHandle view)
	{
		let resource = NewResource(name, .Texture, .Persistent);
		resource.Texture = texture;
		resource.TakeExtent(mDevice);
		resource.TextureView = view;
		resource.PersistentData = new PersistentResource(texture, view);
		return AddResource(resource);
	}

	/// The ping pong variant, which is what a temporal effect reads its history out of.
	public RGHandle RegisterPersistentPingPong(StringView name, TextureHandle first, TextureHandle second,
		TextureViewHandle firstView, TextureViewHandle secondView)
	{
		let resource = NewResource(name, .Texture, .Persistent);
		resource.Texture = first;
		resource.TakeExtent(mDevice);
		resource.TextureView = firstView;
		resource.PersistentData = new PersistentResource(first, second, firstView, secondView);
		return AddResource(resource);
	}

	/// Imports a texture the caller owns, such as the swap chain's image.
	///
	/// The CURRENT state says what it is in now, and without one the texture's own initial
	/// state is assumed; the FINAL state is what the graph leaves it in, which is how a
	/// presentable image is handed back ready to present.
	public RGHandle ImportTarget(StringView name, TextureHandle texture, TextureViewHandle view,
		ResourceState? finalState = null, ResourceState? currentState = null)
	{
		let resource = NewResource(name, .Texture, .Imported);
		resource.Texture = texture;
		resource.TakeExtent(mDevice);
		resource.TextureView = view;
		resource.FinalState = finalState;
		resource.LastKnownState = (currentState != null) ? currentState.Value : .Undefined;
		return AddResource(resource);
	}

	/// The depth variant, carrying the depth only view a sampler needs.
	public RGHandle ImportTarget(StringView name, TextureHandle texture, TextureViewHandle view,
		TextureViewHandle depthOnlyView, ResourceState? finalState = null,
		ResourceState? currentState = null)
	{
		let handle = ImportTarget(name, texture, view, finalState, currentState);
		if (Resolve(handle) case .Ok(let resource))
			resource.DepthOnlyView = depthOnlyView;
		return handle;
	}

	/// Gives an imported target the view of it in its sRGB or UNORM twin format, which only its
	/// owner can make (a swap chain's image, a viewport's colour), so a pass can draw through it
	/// (PassBuilder.SetColorTarget's alternateView).
	public void SetAlternateView(RGHandle handle, TextureViewHandle view)
	{
		if (Resolve(handle) case .Ok(let resource))
			resource.AlternateView = view;
	}

	/// Whether a pass can draw into this texture through its sRGB or UNORM twin view: an
	/// imported target given one, or a transient made with an AlternateViewFormat.
	public bool HasAlternateView(RGHandle handle)
	{
		if (!(Resolve(handle) case .Ok(let resource)))
			return false;
		return resource.AlternateView.IsValid
			|| ((resource.Lifetime == .Transient) && (resource.TextureDesc.AlternateViewFormat != .Undefined));
	}

	public RGHandle ImportBuffer(StringView name, BufferHandle buffer)
	{
		let resource = NewResource(name, .Buffer, .Imported);
		resource.Buffer = buffer;
		return AddResource(resource);
	}

	/// Asks that this resource end up readable by a shader after whatever writes it, so
	/// something OUTSIDE the graph can sample it without knowing the graph's business.
	public void RequireReadableAfterWrite(RGHandle handle)
	{
		if (Resolve(handle) case .Ok(let resource))
			resource.ReadableAfterWrite = true;
	}

	// ---- declaring passes ----

	/// The setup delegate is called IMMEDIATELY with the builder and is not retained, so a
	/// scoped one is fine.
	public PassHandle AddRenderPass(StringView name, delegate void(PassBuilder) setup) =>
		AddPassOfType(name, .Render, setup);

	public PassHandle AddComputePass(StringView name, delegate void(PassBuilder) setup) =>
		AddPassOfType(name, .Compute, setup);

	public PassHandle AddCopyPass(StringView name, delegate void(PassBuilder) setup) =>
		AddPassOfType(name, .Copy, setup);

	// ---- reaching resources, which is what an execute body does ----

	public TextureHandle GetTexture(RGHandle handle)
	{
		if (!(ResolveChecked(handle) case .Ok(let resource)))
			return .Invalid;
		return (resource.PersistentData != null) ? resource.PersistentData.CurrentTexture : resource.Texture;
	}

	public TextureViewHandle GetTextureView(RGHandle handle)
	{
		if (!(ResolveChecked(handle) case .Ok(let resource)))
			return .Invalid;
		return (resource.PersistentData != null) ? resource.PersistentData.CurrentView : resource.TextureView;
	}

	/// The texture viewed in its sRGB or UNORM twin, or an invalid view when it has none. A
	/// transient's is made the first time it is asked for in a frame and lives for the frame.
	public TextureViewHandle GetAlternateView(RGHandle handle)
	{
		if (!(ResolveChecked(handle) case .Ok(let resource)))
			return .Invalid;
		if (resource.AlternateView.IsValid || (mDevice == null) || (resource.Lifetime != .Transient)
			|| (resource.TextureDesc.AlternateViewFormat == .Undefined) || !resource.Texture.IsValid)
			return resource.AlternateView;

		var desc = TextureViewDesc();
		desc.Format = resource.TextureDesc.AlternateViewFormat;
		desc.Label = "RGAlternateView";
		if (mDevice.CreateTextureView(resource.Texture, desc) case .Ok(let view))
		{
			mSubresourceViews.Add(view);
			resource.AlternateView = view;
		}
		return resource.AlternateView;
	}

	/// The identity of whatever physically backs this handle now.
	///
	/// For a transient it CHANGES when the graph allocates a different texture, on a resize
	/// say, even if the new view reuses a freed address. A bind group cache over the view has
	/// to key on this as well, or it serves a stale, destroyed texture. Zero when unresolved.
	public uint64 GetTextureGeneration(RGHandle handle)
	{
		if (ResolveChecked(handle) case .Ok(let resource))
			return resource.TextureGeneration;
		return 0;
	}

	public TextureViewHandle GetDepthOnlyTextureView(RGHandle handle)
	{
		if (ResolveChecked(handle) case .Ok(let resource))
			return resource.DepthOnlyView;
		return .Invalid;
	}

	public BufferHandle GetBuffer(RGHandle handle)
	{
		if (ResolveChecked(handle) case .Ok(let resource))
			return resource.Buffer;
		return .Invalid;
	}

	/// Swaps a ping pong resource's slots, so what was written last frame is now the history.
	public void SwapPingPong(RGHandle handle)
	{
		if (!(Resolve(handle) case .Ok(let resource)))
			return;
		if (resource.PersistentData == null)
			return;

		resource.PersistentData.Swap();
		resource.Texture = resource.PersistentData.CurrentTexture;
		resource.TakeExtent(mDevice);
		resource.TextureView = resource.PersistentData.CurrentView;
	}

	// ---- queries ----

	public int PassCount => mPasses.Count;

	public int ResourceCount
	{
		get
		{
			var count = 0;
			for (let resource in mResources)
			{
				if (resource != null)
					count++;
			}
			return count;
		}
	}

	public int CulledPassCount
	{
		get
		{
			var count = 0;
			for (let pass in mPasses)
			{
				if (pass.IsCulled)
					count++;
			}
			return count;
		}
	}

	public RGHandle GetResource(StringView name)
	{
		for (int i < mResources.Count)
		{
			let resource = mResources[i];
			if ((resource != null) && (resource.Name == name))
				return resource.Handle;
		}
		return .Invalid;
	}

	public ResourceState GetResourceState(RGHandle handle)
	{
		if (ResolveChecked(handle) case .Ok(let resource))
			return resource.LastKnownState;
		return .Undefined;
	}

	public Span<int32> ExecutionOrder => .(mExecutionOrder.Ptr, mExecutionOrder.Count);
	public Span<RenderGraphPass> Passes => .(mPasses.Ptr, mPasses.Count);
	public Span<RenderGraphResource> Resources => ResourceSpan();

	// ---- internals ----

	private Span<RenderGraphResource> ResourceSpan() => .(mResources.Ptr, mResources.Count);

	/// This frame's GPU profiler, made when first needed; null when nothing is measured. The slot
	/// the frame's queries go in is the frame's own (the deferred deletions' slot), so a slot's
	/// results are read when it comes round, its GPU work done.
	private GraphProfiler BeginGpuProfiling(ICommandEncoder encoder, Sedulous.Profiler.Profiler profiler)
	{
		if (mGpuProfiler == null)
		{
			if (mGpuProfilerUnavailable || (mDevice == null) || (profiler == null) || !profiler.Armed)
				return null;
			mGpuProfiler = new GraphProfiler();
			if (mGpuProfiler.Init(mDevice, (uint32)mDeferredDeletions.Count) case .Err)
			{
				DeleteAndNullify!(mGpuProfiler);
				mGpuProfilerUnavailable = true; // no timestamps here (a browser): CPU scopes only
				return null;
			}
		}
		let slot = (uint32)mFrameIndex % (uint32)mDeferredDeletions.Count;
		return mGpuProfiler.BeginFrame(encoder, slot, profiler) ? mGpuProfiler : null;
	}

	/// A pass name's id in `profiler`, interned once.
	private uint32 ProfileNameFor(Sedulous.Profiler.Profiler profiler, StringView name)
	{
		if (mProfileNamesOwner != profiler)
		{
			for (let key in mProfileNames.Keys)
				delete key;
			mProfileNames.Clear();
			mProfileNamesOwner = profiler;
		}
		if (mProfileNames.TryGetValueAlt(name, let known))
			return known;
		let id = profiler.InternName(name);
		mProfileNames[new String(name)] = id;
		return id;
	}

	private List<DeferredDeletion> DeferredSlot() =>
		mDeferredDeletions[mFrameIndex % mDeferredDeletions.Count];

	private void FlushDeferred(int32 frameIndex)
	{
		let deletions = mDeferredDeletions[frameIndex % mDeferredDeletions.Count];
		for (var deletion in ref deletions)
			deletion.Execute(mDevice);
		deletions.Clear();
	}

	/// Through the pool, which is what tells a live handle from one whose slot has since been
	/// reused, or another graph's.
	private Result<RenderGraphResource> ResolveChecked(RGHandle handle)
	{
		let resource = mHandles.Get(handle);
		if (resource == null)
			return .Err;
		return .Ok(*resource);
	}

	/// Bounds only, for the mutators: a caller changing a resource it just declared should not
	/// have to have kept the generation straight.
	private Result<RenderGraphResource> Resolve(RGHandle handle)
	{
		if (!handle.IsValid || (handle.Index >= (uint32)mResources.Count))
			return .Err;

		let resource = mResources[(int)handle.Index];
		if (resource == null)
			return .Err;

		return .Ok(resource);
	}

	/// The pool names the resource; its slot is the resource's place in mResources, so the compile
	/// walks a dense list and a handle kept past a recycle resolves to nothing.
	private RGHandle AddResource(RenderGraphResource resource)
	{
		let handle = mHandles.Allocate(resource);
		if (!handle.IsValid)
		{
			// Every slot taken: the declaration fails as a missing resource does.
			delete resource;
			return .Invalid;
		}
		while (mResources.Count <= (int)handle.Index)
			mResources.Add(null);
		mResources[(int)handle.Index] = resource;
		resource.Handle = handle;
		return handle;
	}

	/// A record for a new resource: one a reset let go, begun again, or a fresh one.
	private RenderGraphResource NewResource(StringView name, RGResourceType type, RGResourceLifetime lifetime)
	{
		if (mFreeResources.IsEmpty)
		{
			ResourceRecordsMade++;
			return new RenderGraphResource(name, type, lifetime);
		}
		let resource = mFreeResources.PopBack();
		resource.Begin(name, type, lifetime);
		return resource;
	}

	private PassHandle AddPassOfType(StringView name, RGPassType type,
		delegate void(PassBuilder) setup)
	{
		RenderGraphPass pass;
		if (mFreePasses.IsEmpty)
		{
			PassRecordsMade++;
			pass = new RenderGraphPass(name, type);
		}
		else
		{
			pass = mFreePasses.PopBack();
			pass.Begin(name, type);
		}
		let builder = scope PassBuilder(pass);
		setup(builder);

		let index = (uint32)mPasses.Count;
		mPasses.Add(pass);
		return .(index);
	}

	/// Keeps the pass records for the next frame's passes, their callbacks let go.
	private void ClearPasses()
	{
		for (let pass in mPasses)
		{
			pass.Release();
			mFreePasses.Add(pass);
		}
		mPasses.Clear();
		mExecutionOrder.Clear();
	}

	/// Frees everything but the persistent resources, whose slots and state carry over.
	private void RecycleNonPersistent()
	{
		for (int i < mResources.Count)
		{
			let resource = mResources[i];
			if (resource == null)
				continue;

			if (resource.Lifetime != .Persistent)
			{
				mHandles.Free(resource.Handle);
				DeleteAndNullify!(resource.PersistentData);
				mFreeResources.Add(resource);
				mResources[i] = null;
				continue;
			}

			resource.ResetTracking();
		}
	}

	// ---- compilation ----

	/// Counts the references and works out each resource's live range, which is what culling
	/// and allocation both read.
	private void BuildResourceReferences()
	{
		for (int passIndex < mPasses.Count)
		{
			let pass = mPasses[passIndex];
			let passHandle = PassHandle((uint32)passIndex);

			for (let access in pass.Accesses)
			{
				if (!access.Handle.IsValid || (access.Handle.Index >= (uint32)mResources.Count))
					continue;

				let resource = mResources[(int)access.Handle.Index];
				if (resource == null)
					continue;

				resource.RefCount++;
				if ((resource.FirstUsePass < 0) || ((int32)passIndex < resource.FirstUsePass))
					resource.FirstUsePass = (int32)passIndex;
				if ((int32)passIndex > resource.LastUsePass)
					resource.LastUsePass = (int32)passIndex;

				if (access.IsWrite)
					resource.FirstWriter = passHandle;
				if (access.IsRead)
					resource.LastReader = passHandle;
			}
		}
	}

	/// Culls everything, then keeps what has to live: passes that said so, passes writing an
	/// imported resource with a final state, and then everything a live pass reads from,
	/// propagated backward until it settles.
	/// Each pass's reads and writes, gathered once for the culling and the ordering.
	private void GatherAccesses()
	{
		ClearEach(mInputs, mPasses.Count);
		ClearEach(mOutputs, mPasses.Count);
		for (int i < mPasses.Count)
		{
			mPasses[i].GetInputs(mInputs[i]);
			mPasses[i].GetOutputs(mOutputs[i]);
		}
	}

	/// Empties the first `count` lists, adding those missing; each keeps its capacity.
	private void ClearEach<T>(List<List<T>> lists, int count)
	{
		while (lists.Count < count)
		{
			lists.Add(new List<T>());
			CompileListsMade++;
		}
		for (int i < count)
			lists[i].Clear();
	}

	private void CullPasses()
	{
		for (let pass in mPasses)
			pass.IsCulled = true;

		for (let pass in mPasses)
		{
			if (pass.ShouldSurviveCulling)
				pass.IsCulled = false;
		}

		// A pass writing an imported resource that was promised a final state stays: the
		// promise is to whoever owns that resource, not to the graph.
		for (int passIndex < mPasses.Count)
		{
			let pass = mPasses[passIndex];
			if (!pass.IsCulled)
				continue;

			for (let output in mOutputs[passIndex])
			{
				if (!output.Handle.IsValid || (output.Handle.Index >= (uint32)mResources.Count))
					continue;

				let resource = mResources[(int)output.Handle.Index];
				if ((resource != null) && (resource.FinalState != null))
				{
					pass.IsCulled = false;
					break;
				}
			}
		}

		// Backward propagation: a live pass keeps alive whichever upstream writers produced
		// what it reads, and those keep their own upstreams, until nothing changes.
		var changed = true;
		while (changed)
		{
			changed = false;
			for (int passIndex < mPasses.Count)
			{
				if (mPasses[passIndex].IsCulled)
					continue;

				for (let input in mInputs[passIndex])
				{
					if (!input.Handle.IsValid || (input.Handle.Index >= (uint32)mResources.Count))
						continue;

					for (int i = mPasses.Count - 1; i >= 0; i--)
					{
						let candidate = mPasses[i];
						if (!candidate.IsCulled)
							continue;

						// The resource's own mip and layer counts: a range's count of 0 means "to the
						// end", which the default of one mip read as nothing past mip 0.
						if (AnyOverlap(mOutputs[i], input))
						{
							candidate.IsCulled = false;
							changed = true;
						}
					}
				}
			}
		}
	}

	/// Turns the declared accesses into edges, so each pass waits for what it must follow on every
	/// resource it touches: a read waits for every earlier writer that last wrote some part of
	/// what it reads, nearest first (read after write); a write waits for the nearest earlier writer (write after write) and for
	/// every earlier reader since that writer (write after read). Edges only point back in
	/// declaration order, so the declared order always satisfies them: the sort may move
	/// independent passes, never one hazard past another.
	private void BuildDependencies()
	{
		let passCount = mPasses.Count;
		// Each pass's accesses (GatherAccesses); a culled pass's are never read here.
		let inputs = mInputs;
		let outputs = mOutputs;
		let coverage = mCoverage;

		for (int passIndex < passCount)
		{
			let pass = mPasses[passIndex];
			if (pass.IsCulled)
				continue;

			for (let read in inputs[passIndex])
			{
				if (!IsTrackedAccess(read))
					continue;
				// Every writer it reads from, nearest first, until each subresource it reads has
				// its last one: a range written in parts by several passes (a cascade per layer, a
				// mip each) orders the reader after all of them, not after the nearest alone.
				CoverageOf(read, coverage);
				for (int j = passIndex - 1; (j >= 0) && (coverage.Left > 0); j--)
				{
					if (!mPasses[j].IsCulled && Cover(coverage, outputs[j], read))
						AddDependencyIfNew(pass, .((uint32)j));
				}
			}

			for (let write in outputs[passIndex])
			{
				if (!IsTrackedAccess(write))
					continue;
				for (int j = passIndex - 1; j >= 0; j--)
				{
					if (mPasses[j].IsCulled)
						continue;
					let wrote = AnyOverlap(outputs[j], write);
					if (wrote || AnyOverlap(inputs[j], write))
						AddDependencyIfNew(pass, .((uint32)j));
					// Readers before it are ordered before it already.
					if (wrote)
						break;
				}
			}
		}
	}

	private bool IsTrackedAccess(RGResourceAccess access) =>
		access.Handle.IsValid && (access.Handle.Index < (uint32)mResources.Count);

	/// The (mip, layer) cells a read covers, and which of them have no writer found yet.
	private class ReadCoverage
	{
		public uint32 BaseMip;
		public uint32 Mips;
		public uint32 BaseLayer;
		public uint32 Layers;
		/// One per cell, mip major: true while no writer covers it.
		public List<bool> Open = new .() ~ delete _;
		public int Left;
	}

	/// Sets `outCoverage` to the cells `read` covers, every one still open.
	private void CoverageOf(RGResourceAccess read, ReadCoverage outCoverage)
	{
		let resource = mResources[(int)read.Handle.Index];
		let totalMips = (resource != null) ? resource.TotalMipLevels : 1;
		let totalLayers = (resource != null) ? resource.TotalArrayLayers : 1;
		let range = read.Subresource;
		outCoverage.BaseMip = range.BaseMipLevel;
		outCoverage.Mips = (range.MipLevelCount != 0) ? range.MipLevelCount
			: ((totalMips > range.BaseMipLevel) ? (uint32)(totalMips - range.BaseMipLevel) : 1);
		outCoverage.BaseLayer = range.BaseArrayLayer;
		outCoverage.Layers = (range.ArrayLayerCount != 0) ? range.ArrayLayerCount
			: ((totalLayers > range.BaseArrayLayer) ? (uint32)(totalLayers - range.BaseArrayLayer) : 1);
		outCoverage.Left = (int)outCoverage.Mips * (int)outCoverage.Layers;
		outCoverage.Open.Clear();
		for (int i < outCoverage.Left)
			outCoverage.Open.Add(true);
	}

	/// Marks the cells of `coverage` that `outputs` write (the read's resource); true when it
	/// found any still open, that is, this pass is the last writer of some of what is read.
	private bool Cover(ReadCoverage coverage, List<RGResourceAccess> outputs, RGResourceAccess read)
	{
		let resource = mResources[(int)read.Handle.Index];
		let totalMips = (resource != null) ? resource.TotalMipLevels : 1;
		let totalLayers = (resource != null) ? resource.TotalArrayLayers : 1;
		var any = false;
		for (let written in outputs)
		{
			if (written.Handle != read.Handle)
				continue;
			let range = written.Subresource;
			let mipEnd = (range.MipLevelCount == 0) ? totalMips : (range.BaseMipLevel + range.MipLevelCount);
			let layerEnd = (range.ArrayLayerCount == 0) ? totalLayers : (range.BaseArrayLayer + range.ArrayLayerCount);
			let all = range.IsAll;
			for (uint32 m < coverage.Mips)
			{
				let mip = coverage.BaseMip + m;
				if (!all && ((mip < range.BaseMipLevel) || (mip >= mipEnd)))
					continue;
				for (uint32 l < coverage.Layers)
				{
					let layer = coverage.BaseLayer + l;
					if (!all && ((layer < range.BaseArrayLayer) || (layer >= layerEnd)))
						continue;
					let cell = (int)m * (int)coverage.Layers + (int)l;
					if (coverage.Open[cell])
					{
						coverage.Open[cell] = false;
						coverage.Left--;
						any = true;
					}
				}
			}
		}
		return any;
	}

	/// Whether any of `accesses` touches the resource and subresources `access` does.
	private bool AnyOverlap(List<RGResourceAccess> accesses, RGResourceAccess access)
	{
		let resource = mResources[(int)access.Handle.Index];
		let totalMips = (resource != null) ? resource.TotalMipLevels : 1;
		let totalLayers = (resource != null) ? resource.TotalArrayLayers : 1;
		for (let other in accesses)
		{
			if (other.Handle != access.Handle)
				continue;
			if (access.Subresource.IsAll || other.Subresource.IsAll
				|| access.Subresource.Overlaps(other.Subresource, totalMips, totalLayers))
				return true;
		}
		return false;
	}

	private static void AddDependencyIfNew(RenderGraphPass pass, PassHandle dependency)
	{
		for (let existing in pass.Dependencies)
		{
			if (existing == dependency)
				return;
		}
		pass.Dependencies.Add(dependency);
	}

	/// Kahn's algorithm over the live passes. An order shorter than the live pass count means
	/// a CYCLE, which is a declaration error rather than something to run anyway.
	private Result<void> TopologicalSort()
	{
		mExecutionOrder.Clear();
		let passCount = mPasses.Count;

		ClearEach(mDependents, passCount);
		mWaitingFor.Clear();
		mWaitingFor.Resize(passCount, 0);

		for (int i < passCount)
		{
			let pass = mPasses[i];
			if (pass.IsCulled)
				continue;

			for (let dependency in pass.Dependencies)
			{
				if (dependency.IsValid && (dependency.Index < (uint32)passCount))
				{
					mDependents[(int)dependency.Index].Add((int32)i);
					mWaitingFor[i]++;
				}
			}
		}

		mReady.Clear();
		for (int i < passCount)
		{
			if (!mPasses[i].IsCulled && (mWaitingFor[i] == 0))
				mReady.Add((int32)i);
		}

		while (!mReady.IsEmpty)
		{
			let node = mReady[0];
			mReady.RemoveAt(0);

			mExecutionOrder.Add(node);
			mPasses[node].ExecutionOrder = (int32)mExecutionOrder.Count - 1;

			for (let neighbour in mDependents[node])
			{
				if (--mWaitingFor[neighbour] == 0)
					mReady.Add(neighbour);
			}
		}

		var liveCount = 0;
		for (let pass in mPasses)
		{
			if (!pass.IsCulled)
				liveCount++;
		}

		return (mExecutionOrder.Count == liveCount) ? .Ok : .Err;
	}

	/// Allocates whatever the live passes actually reference, out of the pool where it can be.
	private void AllocateTransientResources()
	{
		var allocationFailures = 0;
		String firstFailure = null;

		for (let resource in mResources)
		{
			if ((resource == null) || (resource.Lifetime != .Transient) || (resource.RefCount == 0))
				continue;
			if (mDevice == null)
				continue;

			if (resource.ResourceType == .Texture)
			{
				let desc = resource.TextureDesc.ToTextureDesc(resource.Name);

				if ((mTexturePool != null)
					&& mTexturePool.TryAcquire(desc, let texture, let view, let generation))
				{
					resource.Texture = texture;
					resource.TakeExtent(mDevice);
					resource.TextureView = view;
					// A reused physical texture keeps the identity it had.
					resource.TextureGeneration = generation;
					CreateDepthOnlyView(resource);
					continue;
				}

				if (resource.AllocateTexture(mDevice) case .Err)
				{
					allocationFailures++;
					if (firstFailure == null)
						firstFailure = resource.Name;
				}
				// Freshly created, so a new identity whatever address it landed on.
				resource.TextureGeneration = ++mNextTransientGeneration;
			}
			else if (resource.ResourceType == .Buffer)
			{
				if ((mBufferPool != null) && mBufferPool.TryAcquire(resource.BufferDesc, let buffer))
				{
					resource.Buffer = buffer;
					resource.LastKnownState = .Undefined;
					continue;
				}
				resource.AllocateBuffer(mDevice).IgnoreError();
			}
		}

		// One line per frame that had any failure. Sustained firing is a GPU memory leak
		// somewhere rather than a graph that asked for too much this once.
		if (allocationFailures > 0)
		{
			Console.Error.WriteLine(scope $"RenderGraph: {allocationFailures} transient texture allocation(s) failed, first '{firstFailure}'");
		}
	}

	/// The depth ONLY view of a pooled combined format texture, which the pool does not carry.
	private void CreateDepthOnlyView(RenderGraphResource resource)
	{
		if (!TextureFormats.IsDepthFormat(resource.TextureDesc.Format)
			|| !TextureFormats.HasStencil(resource.TextureDesc.Format))
			return;

		var desc = TextureViewDesc();
		desc.Aspect = .DepthOnly;
		desc.Label = "RGDepthOnlyView";
		if (mDevice.CreateTextureView(resource.Texture, desc) case .Ok(let view))
			resource.DepthOnlyView = view;
	}

	/// Hands the transient textures back to the pool, or to the deferred deletions.
	///
	/// ONLY A FULLY VALID texture is pooled. One with a null view, which is a partial or
	/// failed allocation, must never re-enter: a later acquire would hand it out, the render
	/// pass would drop that attachment, and the pass signature would then disagree with the
	/// pipelines recorded against it, permanently and keyed by size.
	private void ReturnTransientResources()
	{
		let deletions = DeferredSlot();

		for (let resource in mResources)
		{
			if ((resource == null) || (resource.Lifetime != .Transient))
				continue;

			if ((resource.ResourceType == .Texture) && (resource.Texture.IsValid))
			{
				if ((mTexturePool != null) && (resource.TextureView.IsValid))
				{
					let desc = resource.TextureDesc.ToTextureDesc(resource.Name);
					mTexturePool.ReturnToPool(desc, resource.Texture, resource.TextureView,
						resource.TextureGeneration);

					// The depth only view is not pooled with it: the next acquirer makes its
					// own from whichever format it asked for.
					if (resource.DepthOnlyView.IsValid)
					{
						var deletion = DeferredDeletion();
						deletion.View = resource.DepthOnlyView;
						deletions.Add(deletion);
					}
				}
				else
				{
					var deletion = DeferredDeletion();
					deletion.Texture = resource.Texture;
					deletion.View = resource.TextureView;
					deletion.SecondView = resource.DepthOnlyView;
					deletions.Add(deletion);
				}

				resource.Texture = .Invalid;
				resource.TextureView = .Invalid;
				resource.DepthOnlyView = .Invalid;
			}
			else if ((resource.ResourceType == .Buffer) && (resource.Buffer.IsValid))
			{
				if (mBufferPool != null)
				{
					mBufferPool.ReturnToPool(resource.BufferDesc, resource.Buffer);
				}
				else
				{
					var deletion = DeferredDeletion();
					deletion.Buffer = resource.Buffer;
					deletions.Add(deletion);
				}
				resource.Buffer = .Invalid;
			}
		}
	}

	// ---- executing ----

	/// The view a colour target draws through: the texture's own, or its twin.
	private TextureViewHandle TargetView(RGColorTarget target) =>
		target.AlternateView ? GetAlternateView(target.Handle) : GetTextureView(target.Handle);

	/// A view of one slice of a texture, for an attachment that named a subresource. It lives
	/// for the frame and is then deferred like anything else.
	private TextureViewHandle CreateSubresourceView(RGHandle handle, RGSubresourceRange subresource)
	{
		if (mDevice == null)
			return .Invalid;

		let texture = GetTexture(handle);
		if (!texture.IsValid)
			return .Invalid;

		var desc = TextureViewDesc();
		desc.BaseMipLevel = subresource.BaseMipLevel;
		desc.MipLevelCount = (subresource.MipLevelCount == 0) ? 1 : subresource.MipLevelCount;
		desc.BaseArrayLayer = subresource.BaseArrayLayer;
		desc.ArrayLayerCount = (subresource.ArrayLayerCount == 0) ? 1 : subresource.ArrayLayerCount;
		desc.Dimension = (desc.ArrayLayerCount == 1) ? .Texture2D : .Texture2DArray;

		if (!(mDevice.CreateTextureView(texture, desc) case .Ok(let view)))
			return .Invalid;

		mSubresourceViews.Add(view);
		return view;
	}

	/// The full render area of a pass, from whichever attachment can say.
	///
	/// Bundles INHERIT the viewport and scissor from the pass they run in, since neither
	/// backend lets a bundle set them, so the pass has to.
	private bool PassRenderArea(RenderGraphPass pass, out uint32 outWidth, out uint32 outHeight)
	{
		for (let target in pass.ColorTargets)
		{
			if (AreaOf(target.Handle, out outWidth, out outHeight))
				return true;
		}

		if (pass.DepthTarget != null)
		{
			if (AreaOf(pass.DepthTarget.Value.Handle, out outWidth, out outHeight))
				return true;
		}

		outWidth = 0;
		outHeight = 0;
		return false;
	}

	/// The declared size first, then the backing texture's: a transient knows its dimensions
	/// before anything is allocated.
	private bool AreaOf(RGHandle handle, out uint32 outWidth, out uint32 outHeight)
	{
		outWidth = 0;
		outHeight = 0;

		if (Resolve(handle) case .Ok(let resource))
		{
			if ((resource.TextureDesc.Width > 0) && (resource.TextureDesc.Height > 0))
			{
				outWidth = resource.TextureDesc.Width;
				outHeight = resource.TextureDesc.Height;
				return true;
			}
		}

		let view = GetTextureView(handle);
		let desc = view.IsValid ? mDevice.Describe(mDevice.TextureOf(view)) : null;
		if ((desc == null) || (desc.Width == 0) || (desc.Height == 0))
			return false;

		outWidth = desc.Width;
		outHeight = desc.Height;
		return true;
	}

	private void ExecuteRenderPass(RenderGraphPass pass, ICommandEncoder encoder)
	{
		let hasBundles = (pass.BundleCallback != null);
		if ((pass.ExecuteCallback == null) && !hasBundles)
			return;

		// If ANY declared attachment failed to resolve to a view, which a transient
		// allocation failure during a rapid resize produces, the WHOLE PASS is skipped.
		// Beginning it with only the survivors would change the attachment count and formats
		// away from the fixed signature the pipelines and bundles were recorded against.
		// Dropping one frame's pass beats corrupting every frame after it.
		for (let target in pass.ColorTargets)
		{
			if (!TargetView(target).IsValid)
				return;
		}
		if ((pass.DepthTarget != null) && !GetTextureView(pass.DepthTarget.Value.Handle).IsValid)
			return;

		// A bundle pass records its bundles NOW, while the encoder is still recording and
		// before the pass begins, because that is the only time a bundle can be made.
		let bundles = mBundles;
		bundles.Clear();
		if (hasBundles)
			pass.BundleCallback(encoder, bundles);

		var desc = RenderPassDesc();
		desc.Label = pass.Name;
		if (hasBundles)
			desc.Contents = .SecondaryCommandBuffers;

		for (let target in pass.ColorTargets)
		{
			var view = TargetView(target);
			if (!view.IsValid)
				continue;

			if (!target.Subresource.IsAll)
			{
				let subView = CreateSubresourceView(target.Handle, target.Subresource);
				if (subView.IsValid)
					view = subView;
			}

			var attachment = ColorAttachment();
			attachment.View = view;
			attachment.LoadOp = target.LoadOp;
			attachment.StoreOp = target.StoreOp;
			attachment.ClearValue = target.ClearValue;

			// The hardware resolve, over the whole subresource: resolving a slice is not
			// something the scene pass needs.
			if (target.ResolveHandle.IsValid)
			{
				let resolveView = GetTextureView(target.ResolveHandle);
				if (resolveView.IsValid)
					attachment.ResolveTarget = resolveView;
			}

			desc.ColorAttachments.Add(attachment);
		}

		if (pass.DepthTarget != null)
		{
			let depth = pass.DepthTarget.Value;
			var view = GetTextureView(depth.Handle);
			if (view.IsValid)
			{
				if (!depth.Subresource.IsAll)
				{
					let subView = CreateSubresourceView(depth.Handle, depth.Subresource);
					if (subView.IsValid)
						view = subView;
				}

				var attachment = DepthStencilAttachment();
				attachment.View = view;
				attachment.DepthLoadOp = depth.DepthLoadOp;
				attachment.DepthStoreOp = depth.DepthStoreOp;
				attachment.DepthClearValue = depth.DepthClearValue;
				attachment.DepthReadOnly = depth.ReadOnly;
				attachment.StencilLoadOp = depth.StencilLoadOp;
				attachment.StencilStoreOp = depth.StencilStoreOp;
				attachment.StencilClearValue = depth.StencilClearValue;
				desc.DepthStencilAttachment = attachment;
			}
		}

		let renderPass = encoder.BeginRenderPass(desc);

		// The pass's own viewport if it set one, else the whole attachment.
		var viewportX = (int32)0;
		var viewportY = (int32)0;
		var viewportWidth = (uint32)0;
		var viewportHeight = (uint32)0;
		if (pass.HasViewport)
		{
			viewportX = pass.ViewportX;
			viewportY = pass.ViewportY;
			viewportWidth = pass.ViewportWidth;
			viewportHeight = pass.ViewportHeight;
		}
		else
		{
			PassRenderArea(pass, out viewportWidth, out viewportHeight);
		}

		if ((viewportWidth > 0) && (viewportHeight > 0))
		{
			renderPass.SetViewport((float)viewportX, (float)viewportY, (float)viewportWidth,
				(float)viewportHeight);
			renderPass.SetScissor(viewportX, viewportY, viewportWidth, viewportHeight);
		}

		if (hasBundles)
		{
			if (!bundles.IsEmpty)
				renderPass.ExecuteBundles(.(bundles.Ptr, bundles.Count));
			bundles.Clear(); // the pass's owner keeps them, not this list
		}
		else
		{
			pass.ExecuteCallback(renderPass);
		}

		renderPass.End();
	}

	private void ExecuteComputePass(RenderGraphPass pass, ICommandEncoder encoder)
	{
		if (pass.ComputeCallback == null)
			return;

		let computePass = encoder.BeginComputePass(pass.Name);
		pass.ComputeCallback(computePass);
		computePass.End();
	}

	/// A copy pass records straight into the encoder: there is no pass to begin.
	private void ExecuteCopyPass(RenderGraphPass pass, ICommandEncoder encoder)
	{
		if (pass.CopyCallback == null)
			return;

		pass.CopyCallback(encoder);
	}
}
