using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Geometry;
using Sedulous.Materials;
using Sedulous.Resource;
using Sedulous.Texture.Resource;

namespace Particles;

/// One emitter's worth of particles: the timing, the modules, the streams and the per frame
/// loop.
///
/// The system owns its modules and its streams. Module order MATTERS in both lists, so an
/// editor reordering them changes the result.
[Reflect(.Type | .NonStaticFields | .Methods)]
class ParticleSystem
{
	// Every authored field reflected, each row where it does something (VisibleWhen of the render
	// mode's raw value: 0 to 3 the billboards, 4 a mesh, 5 a trail, 6 a light): a texture for the
	// billboards and the trail, a flipbook for the billboards, a mesh and its materials for a mesh.
	// The references are bare ids naming what they bind (the resource factory binds them), by
	// full name, since this library sees none of those types.

	/// The cap on events reported in one frame. A bound rather than a growing list, because
	/// the events feed sub emitters and an unbounded burst of them is an unbounded burst of
	/// spawns.
	public const int32 MaxEventsPerFrame = 64;

	private const uint64 cDefaultSeed = 0x9E3779B97F4A7C15UL;

	public String Name = new .() ~ delete _;
	[DisplayName("Simulation")]
	public SimulationMode DesiredMode = .CPU;
	[DisplayName("Space")]
	public ParticleSpace SimulationSpace = .World;
	/// Where it emits from, in its entity's frame: a flash at chest height over a ring on the
	/// ground, in one effect. It turns with the entity as the shapes do.
	[Description("Where it emits from, relative to its entity")]
	public Float3 Offset = .(0, 0, 0);
	public ParticleBlendMode BlendMode = .Alpha;
	/// Where a distorting system's offset comes from. A trail reads its texture as an offset map
	/// whatever this says: a ribbon has no centre for a ring or a swirl.
	[Description("Where the offset comes from; a trail reads its texture"), VisibleWhen("BlendMode=4")]
	public DistortionShape DistortionShape = .Texture;
	/// How far the picture behind moves, in world units on the particle, at the shape's
	/// strongest; each particle's alpha scales it.
	[Range(-2.0f, 2.0f, 0.01f), Description("How far the picture behind moves, in world units on the particle"), VisibleWhen("BlendMode=4")]
	public float DistortionStrength = 0.1f;
	/// Texture coordinates per second the offset map slides by.
	[Description("Texture coordinates per second the offset map slides by"), VisibleWhen("BlendMode=4")]
	public Float2 DistortionScroll = .(0.0f, 0.0f);
	/// The ring's centre line, from the particle's centre (0) to its edge (1).
	[DisplayName("Ring Radius"), Range(0.0f, 1.0f, 0.01f), VisibleWhen("BlendMode=4")]
	public float DistortionRadius = 0.5f;
	/// The ring's width either side of its centre line.
	[DisplayName("Ring Width"), Range(0.01f, 1.0f, 0.01f), VisibleWhen("BlendMode=4")]
	public float DistortionWidth = 0.25f;
	public ParticleRenderMode RenderMode = .Billboard;

	/// The billboard sheet, bound where the effect loads (its factory, the editor's preview); the
	/// cook sets it from the texture an asset names. None is untextured (the soft dot).
	[DisplayName("Texture"), VisibleWhen("RenderMode=0,1,2,3,5")]
	public Ref<Texture> TextureRef = .(Guid());
	/// The per particle mesh for a mesh mode system. None leaves the component's mesh to draw.
	[DisplayName("Mesh"), VisibleWhen("RenderMode=4")]
	public Ref<StaticMesh> MeshRef = .(Guid());
	[VisibleWhen("RenderMode=4")]
	public float MeshScale = 1.0f;
	/// Per submesh materials for a mesh mode system, indexed by the submesh's material index.
	/// Slot nought doubles as the whole mesh material, so a single material mesh needs one
	/// entry.
	[DisplayName("Materials"), VisibleWhen("RenderMode=4")]
	[Description("By the mesh's material slots; the first the whole mesh's")]
	public List<Ref<Material>> MaterialRefs = new .() ~ delete _;

	public bool SortParticles = false;
	/// Fades a billboard where it approaches the surface behind it, over SoftDistance world
	/// units. Read every frame, so it toggles live.
	public bool SoftParticles = true;
	[Range(0, 10, 0.01f), VisibleWhen("SoftParticles")]
	public float SoftDistance = 0.6f;
	/// How far toward the camera a billboard is depth tested, in world units: an impact flash at a
	/// target shows in front of the target, while a wall nearer than that still hides it. Only its
	/// depth moves; where it draws on screen and its size do not.
	[Range(0, 10, 0.01f), VisibleWhen("RenderMode=0,1,2,3,6")]
	[Description("How far toward the camera it is depth tested, so it shows in front of what it hits")]
	public float DepthBias = 0.0f;
	/// How much a stretched billboard lengthens with speed: its length is its size times one plus
	/// its speed times this.
	[DisplayName("Stretch"), Range(0, 2, 0.01f), VisibleWhen("RenderMode=1")]
	[Description("Length added per unit of speed, as a share of the size")]
	public float StretchScale = 0.1f;

	[VisibleWhen("RenderMode=5")]
	public TrailSettings Trail = .Default();
	[VisibleWhen("RenderMode=0,1,2,3")]
	public FlipbookSettings Flipbook = .();

	/// Simulated once on the first update, so the effect starts already running rather than
	/// visibly filling up.
	[Description("Seconds run before it shows, so it starts full")]
	public float PrewarmTime = 0.0f;

	// Distance based rate falloff. Nought on both disables it.
	[DisplayName("Fewer From"), Description("Its rate falls from this distance; 0 never")]
	public float LodStartDistance = 0.0f;
	[DisplayName("Hidden From"), Description("Not drawn past this distance; 0 always drawn")]
	public float LodCullDistance = 0.0f;
	[DisplayName("Fewest"), Description("Its rate at its farthest, as a fraction"), Range(0, 1, 0.01f)]
	public float LodMinRate = 0.1f;

	// Where the emitter is, and where it was, which is what gives it a velocity.
	// Runtime state, not authored: no rows.
	[Hidden]
	public Float3 Position = .(0, 0, 0);
	[Hidden]
	public Float3 PrevPosition = .(0, 0, 0);
	/// Which way the emitter faces: a world-space spawn's shape and start velocity turn by it, so
	/// an effect authored once plays the same way whichever way its entity faces.
	[Hidden]
	public Quaternion Rotation = .Identity;

	public ParticleEmitter Emitter = new .() ~ delete _;

	/// Sub-emitters: on this system's particles' births or deaths, each spawns into the effect's
	/// system it names (a spark that leaves smoke, a shell that bursts).
	[DisplayName("Sub-emitters")]
	public List<SubEmitterLink> SubEmitters = new .() ~ delete _;

	private int32 mMaxParticles;
	private ParticleStreamContainer mStreams ~ delete _;
	// The modules, an editor's lists in place (its grid adds a module by type, removes and moves
	// them; DeclareModuleStreams after).
	[InspectorField, DisplayName("Initializers")]
	private List<ParticleInitializer> mInitializers = new .() ~ DeleteContainerAndItems!(_);
	[InspectorField, DisplayName("Behaviors")]
	private List<ParticleBehavior> mBehaviors = new .() ~ DeleteContainerAndItems!(_);
	private ParticleSimulator mSimulator = new CPUSimulator() ~ delete _;

	// Per particle trail state, parallel to the streams, and one flat ring buffer per
	// particle at [index * TrailMaxPoints + slot].
	private List<ParticleTrailState> mTrailStates = new .() ~ delete _;
	private List<TrailPoint> mTrailPoints = new .() ~ delete _;
	private int32 mTrailCapacityPoints = 0;

	private Sedulous.Core.Random mRandom;
	private uint64 mSeed = cDefaultSeed;
	private float mTotalTime = 0.0f;
	/// The last Step's delta time: the emitter velocity's divisor.
	private float mStepDeltaTime = 0.0f;
	private float mLodRateMultiplier = 1.0f;
	private bool mPrewarmed = false;
	/// False until the first step (and after a reset).
	private bool mHasPrevPosition = false;
	private SimulationMode mResolvedMode = .CPU;

	private ParticleEvent[MaxEventsPerFrame] mDeathEvents = .();
	private ParticleEvent[MaxEventsPerFrame] mBirthEvents = .();
	private int32 mDeathCount = 0;
	private int32 mBirthCount = 0;

	public this(int32 maxParticles, uint64 seed = cDefaultSeed)
	{
		mMaxParticles = maxParticles;
		mStreams = new .(maxParticles);
		mSeed = seed;
		mRandom = .(seed);
	}

	/// Reseeds for deterministic playback. Reset re-applies this seed, so the same seed and
	/// the same inputs give the same particles.
	public void SetSeed(uint64 seed)
	{
		mSeed = seed;
		mRandom = .(seed);
	}

	public uint64 Seed => mSeed;

	public int32 MaxParticles => mMaxParticles;
	/// The budget as an inspector's row: through SetMaxParticles, which reallocates the streams.
	// Always compiled: only reflection calls it, and an uncompiled method has no reflection.
	[InspectorProperty("MaxParticles", "SetMaxParticles"), DisplayName("Max Particles"), AlwaysInclude]
	[Description("The most alive at once"), Range(1, 1000000, 1)]
	public int32 GetMaxParticles() => mMaxParticles;
	public int32 AliveCount => mStreams.AliveCount;
	public float TotalTime => mTotalTime;
	public float LodRateMultiplier => mLodRateMultiplier;
	/// Culled AND drained: a system still holding particles has to keep simulating them out.
	public bool IsLodCulled => (mLodRateMultiplier <= 0.0f) && (mStreams.AliveCount == 0);
	public ParticleStreamContainer Streams => mStreams;
	public SimulationMode ResolvedMode => mResolvedMode;

	/// The ring length the trail points were allocated for. A point is at
	/// [particleIndex * TrailMaxPoints + slot].
	public int32 TrailMaxPoints => mTrailCapacityPoints;
	public Span<ParticleTrailState> TrailStates => .(mTrailStates.Ptr,
		Min(mStreams.AliveCount, mTrailStates.Count));
	public Span<TrailPoint> TrailPoints => mTrailPoints;

	public Span<ParticleEvent> DeathEvents => .(&mDeathEvents[0], mDeathCount);
	public Span<ParticleEvent> BirthEvents => .(&mBirthEvents[0], mBirthCount);

	/// The events a timed sub-emitter fires for the last step: one for each time a particle's age
	/// (Interval) or distance travelled (Distance) crossed a multiple of `link.Every` during it,
	/// placed back along its path where the crossing fell. Read from the streams rather than kept,
	/// so links can be added or changed at any time; at most `into`'s length. A particle born this
	/// step counts from its birth.
	public int32 CollectTimedEvents(SubEmitterLink link, Span<ParticleEvent> into)
	{
		let distance = link.Trigger == .Distance;
		let measure = distance ? mStreams.Travelled : mStreams.Ages;
		if (!link.IsTimed || (link.Every <= 0.0f) || (measure == null))
			return 0;
		let positions = mStreams.Positions;
		let velocities = mStreams.Velocities;
		let colors = mStreams.Colors;
		int32 count = 0;
		for (int32 i = 0; i < mStreams.AliveCount; i++)
		{
			let velocity = (velocities != null) ? velocities[i] : Float3.Zero;
			let speed = Length(velocity);
			let after = measure[i];
			let before = Math.Max(after - (distance ? (speed * mStepDeltaTime) : mStepDeltaTime), 0.0f);
			let last = (int32)Math.Floor(after / link.Every);
			for (int32 k = (int32)Math.Floor(before / link.Every) + 1; k <= last; k++)
			{
				if (count >= into.Length)
					return count;
				// How far past the crossing the particle went, in seconds or in distance.
				let past = after - (float)k * link.Every;
				let back = distance ? ((speed > 0.0f) ? (velocity * (past / speed)) : Float3.Zero)
					: (velocity * past);
				var fired = ParticleEvent();
				fired.Position = ((positions != null) ? positions[i] : Float3.Zero) - back;
				fired.Velocity = velocity;
				if (colors != null)
					fired.Color = colors[i];
				into[count++] = fired;
			}
		}
		return count;
	}

	// ---- Authoring -------------------------------------------------------------------------

	/// Creates a module, declares its streams and takes ownership. The caller gets a borrowed
	/// reference to configure.
	public T AddInitializer<T>() where T : ParticleInitializer where T : new, delete
	{
		let module = new T();
		module.DeclareStreams(mStreams);
		mInitializers.Add(module);
		return module;
	}

	public T AddBehavior<T>() where T : ParticleBehavior where T : new, delete
	{
		let module = new T();
		module.DeclareStreams(mStreams);
		mBehaviors.Add(module);
		return module;
	}

	/// Takes a module built elsewhere, which is what the cooked resource factory hands over.
	/// OWNERSHIP TRANSFERS.
	public void AddInitializer(ParticleInitializer module)
	{
		if (module == null)
			return;
		module.DeclareStreams(mStreams);
		mInitializers.Add(module);
	}

	public void AddBehavior(ParticleBehavior module)
	{
		if (module == null)
			return;
		module.DeclareStreams(mStreams);
		mBehaviors.Add(module);
	}

	/// Every module declares its streams again (idempotent: a declared stream stays): what an
	/// editor that put a module straight into a list calls before the system runs.
	public void DeclareModuleStreams()
	{
		for (let module in mInitializers)
			module.DeclareStreams(mStreams);
		for (let module in mBehaviors)
			module.DeclareStreams(mStreams);
	}

	/// Drops a module. The streams it declared STAY allocated, which is harmless: a module
	/// never removes a channel another one is reading.
	public void RemoveInitializer(int32 index)
	{
		if ((index >= 0) && (index < InitializerCount))
		{
			let module = mInitializers[index];
			mInitializers.RemoveAt(index);
			delete module;
		}
	}

	public void RemoveBehavior(int32 index)
	{
		if ((index >= 0) && (index < BehaviorCount))
		{
			let module = mBehaviors[index];
			mBehaviors.RemoveAt(index);
			delete module;
		}
	}

	/// Reorders a module. Order is the authored result: a colour initializer has to run
	/// before a colour over lifetime tint, and drag before a force is not drag after it.
	public void MoveInitializer(int32 from, int32 to) => MoveInList(mInitializers, from, to);
	public void MoveBehavior(int32 from, int32 to) => MoveInList(mBehaviors, from, to);

	/// Changes the particle budget, which RESTARTS the effect: the streams are rebuilt at the
	/// new capacity and every module re-declares into them. The trail buffers heal themselves
	/// on the next step.
	[AlwaysInclude] // the MaxParticles row's setter, called through reflection
	public void SetMaxParticles(int32 newMax)
	{
		let capped = Max(newMax, 1);
		if (capped == mMaxParticles)
			return;

		mMaxParticles = capped;
		delete mStreams;
		mStreams = new .(capped);
		for (let module in mInitializers)
			module.DeclareStreams(mStreams);
		for (let module in mBehaviors)
			module.DeclareStreams(mStreams);
		mStreams.AliveCount = 0;
		mTrailStates.Clear();
		mTrailPoints.Clear();
		mTrailCapacityPoints = 0;
	}

	public int32 InitializerCount => (int32)mInitializers.Count;
	public int32 BehaviorCount => (int32)mBehaviors.Count;

	public ParticleInitializer GetInitializer(int32 index) =>
		((index >= 0) && (index < InitializerCount)) ? mInitializers[index] : null;

	public ParticleBehavior GetBehavior(int32 index) =>
		((index >= 0) && (index < BehaviorCount)) ? mBehaviors[index] : null;

	// ---- Simulation ------------------------------------------------------------------------

	/// Decides where this system runs. The decision is RECORDED even though everything
	/// simulates on the CPU today, so the GPU simulator has something to read when it lands.
	public void ResolveSimulationMode()
	{
		switch (DesiredMode)
		{
		case .CPU:
			mResolvedMode = .CPU;

		case .GPU:
			mResolvedMode = .GPU;
			// One CPU-only behaviour takes the whole system back to the CPU: the streams are
			// shared, so it cannot be split.
			for (let behavior in mBehaviors)
			{
				if (behavior.Support == .CPUOnly)
				{
					mResolvedMode = .CPU;
					break;
				}
			}

		case .Auto:
			var allSupportGpu = true;
			for (let behavior in mBehaviors)
			{
				if (behavior.Support == .CPUOnly)
				{
					allSupportGpu = false;
					break;
				}
			}
			// Small systems stay on the CPU whatever they support: the dispatch would cost
			// more than the work.
			mResolvedMode = (allSupportGpu && (mMaxParticles > 1024)) ? .GPU : .CPU;
		}
	}

	/// The per frame entry point. The first call runs the prewarm.
	public void Update(float deltaTime, Float3 cameraPosition = .(0, 0, 0))
	{
		if (!mPrewarmed)
		{
			mPrewarmed = true;
			if (PrewarmTime > 0.0f)
			{
				// A fixed thirtieth of a second, so a prewarm gives the same result whatever
				// the frame the effect happened to start on.
				let step = 1.0f / 30.0f;
				var remaining = PrewarmTime;
				while (remaining > 1.0e-4f)
				{
					let slice = Min(step, remaining);
					Step(slice, cameraPosition);
					remaining -= slice;
				}
			}
		}
		Step(deltaTime, cameraPosition);
	}

	/// One step, in ORDER: time, events cleared, level of detail, spawn, behaviours,
	/// integrate, record trails, collect deaths, compact.
	///
	/// Deaths are collected BEFORE compaction, because compaction is what removes the dead
	/// particles the events describe.
	public void Step(float deltaTime, Float3 cameraPosition = .(0, 0, 0))
	{
		mTotalTime += deltaTime;
		mStepDeltaTime = deltaTime;
		mDeathCount = 0;
		mBirthCount = 0;

		mLodRateMultiplier = CalculateLodMultiplier(cameraPosition);
		if (!mHasPrevPosition)
		{
			// The first step: no last position to measure motion from, so none is inherited.
			PrevPosition = Position;
			mHasPrevPosition = true;
		}
		if (FiresByDistance)
			mStreams.EnsureStream(.Travelled, .Float);
		SpawnParticles(Emitter.CalculateSpawnCount(deltaTime, Math.Max(mLodRateMultiplier, 0.0f)));
		RestoreStartColors();

		var context = ParticleUpdateContext();
		context.TotalTime = mTotalTime;
		context.DeltaTime = deltaTime;
		context.EmitterPosition = EmitterOrigin;
		context.EmitterVelocity = EmitterVelocity;
		context.Rng = &mRandom;
		mSimulator.Simulate(mStreams, mBehaviors, ref context);

		IntegrateVelocityAndAge(deltaTime);

		// After integration, so a point records where the particle actually ended up.
		if (Trail.IsActive)
			RecordTrailPoints();

		CollectDeathEvents();

		if (Trail.IsActive)
			CompactDeadWithTrails();
		else
			mStreams.CompactDead();

		PrevPosition = Position;
	}

	/// Spawns through the emitter's own timing.
	public void SpawnParticles(int32 count) => SpawnInternal(count, false, .Zero, false, .Zero,
		.(1, 1, 1, 1));

	/// Spawns now, bypassing the timing. A sub emitter birth that inherits nothing.
	public void SpawnImmediate(int32 count) => SpawnInternal(count, false, .Zero, false, .Zero,
		.(1, 1, 1, 1));

	/// Spawns at a point, for a sub emitter. The inherited velocity is ADDED to whatever the
	/// initializers produced and the inherited colour MODULATES it, so both are no-ops at
	/// their defaults and the caller passes an already factored parent value.
	public void SpawnAt(int32 count, Float3 spawnPosition, Float3 inheritedVelocity = .(0, 0, 0),
		Float4 inheritedColor = .(1, 1, 1, 1))
	{
		SpawnInternal(count, true, spawnPosition, true, inheritedVelocity, inheritedColor);
	}

	/// Empties the system and rewinds it to its seed.
	public void Reset()
	{
		mStreams.AliveCount = 0;
		Emitter.Reset();
		mTotalTime = 0.0f;
		mStepDeltaTime = 0.0f;
		mPrewarmed = false;
		mHasPrevPosition = false;
		mRandom = .(mSeed);
	}

	// ---- Internals -------------------------------------------------------------------------

	/// Where its particles are born from and its forces centre: the offset point, in the world for
	/// a world space system and in the entity's own frame for a local one.
	private Float3 EmitterOrigin => (SimulationSpace == .Local) ? Offset : (Position + RotateVector(Rotation, Offset));

	/// The emitter's own velocity, which a velocity initializer can inherit: its displacement
	/// over the last step, divided by that step's time, however long the system has run.
	private Float3 EmitterVelocity
	{
		get
		{
			// Local space stores particles relative to the emitter and re-bases them at
			// extract, so the emitter contributes nothing at spawn.
			if (SimulationSpace == .Local)
				return .Zero;
			return (Position - PrevPosition) / Max(mStepDeltaTime, 0.001f);
		}
	}

	private static void MoveInList<T>(List<T> list, int32 from, int32 to)
	{
		let count = (int32)list.Count;
		if ((from < 0) || (from >= count) || (to < 0) || (to >= count) || (from == to))
			return;

		// `to` is the FINAL index. After the removal the list is one shorter, and inserting
		// at `to` lands the item exactly there, which is valid because to <= count - 1.
		let item = list[from];
		list.RemoveAt(from);
		list.Insert(to, item);
	}

	private void SpawnInternal(int32 count, bool overridePosition, Float3 spawnPosition,
		bool inherit, Float3 inheritedVelocity, Float4 inheritedColor)
	{
		if (count <= 0)
			return;

		let local = (SimulationSpace == .Local);

		var context = ParticleUpdateContext();
		context.TotalTime = mTotalTime;
		context.EmitterPosition = EmitterOrigin;
		context.EmitterVelocity = EmitterVelocity;
		context.EmitterRotation = local ? Quaternion.Identity : Rotation;
		context.Rng = &mRandom;
		let positions = mStreams.Positions;
		let colors = mStreams.Colors;
		let startColors = mStreams.StartColors;
		// Asked for here rather than by a module: the flipbook is the system's own, and its random
		// start can be switched on while the system runs.
		let randomFrame = Flipbook.Enabled && Flipbook.RandomStart;
		if (randomFrame)
			mStreams.EnsureStream(.FlipbookStart, .Float);
		let flipbookStarts = randomFrame ? mStreams.FlipbookStarts : null;
		let travelled = mStreams.Travelled;

		for (int32 n = 0; n < count; n++)
		{
			// The budget is a hard cap: the rest of the burst is DROPPED rather than
			// overwriting live particles.
			if (mStreams.AliveCount >= mMaxParticles)
				break;

			let index = mStreams.AliveCount;
			mStreams.AliveCount++;

			// Born at the emitter unless an initializer places it: a system with no Position
			// initializer would otherwise keep the slot's leftover, the origin or a dead
			// particle's last spot.
			if (positions != null)
				positions[index] = context.EmitterPosition;
			// White unless an initializer colours it, rather than the slot's leftover.
			if (colors != null)
				colors[index] = .(1.0f, 1.0f, 1.0f, 1.0f);

			for (let module in mInitializers)
				module.Initialize(mStreams, index, ref context);

			if (overridePosition)
				mStreams.Positions[index] = spawnPosition;

			if (inherit)
			{
				if (mStreams.Velocities != null)
					mStreams.Velocities[index] += inheritedVelocity;
				if (colors != null)
				{
					let own = colors[index];
					colors[index] = .(own.X * inheritedColor.X, own.Y * inheritedColor.Y,
						own.Z * inheritedColor.Z, own.W * inheritedColor.W);
				}
			}
			if ((startColors != null) && (colors != null))
				startColors[index] = colors[index];
			if (flipbookStarts != null)
				flipbookStarts[index] = mRandom.NextFloat();
			if (travelled != null)
				travelled[index] = 0.0f;

			RecordBirthEvent(index);
		}
	}

	/// Sets every particle's colour back to the one it was born with, for the lifetime curves to
	/// scale this step: each multiplies rather than replaces, without compounding.
	private void RestoreStartColors()
	{
		let colors = mStreams.Colors;
		let startColors = mStreams.StartColors;
		if ((colors == null) || (startColors == null))
			return;
		for (int32 i < mStreams.AliveCount)
			colors[i] = startColors[i];
	}

	/// The hardcoded finalize: position follows velocity, and everything ages. Not a
	/// behaviour, so a behaviour's write to velocity always lands before the move it causes.
	private void IntegrateVelocityAndAge(float deltaTime)
	{
		let positions = mStreams.Positions;
		let velocities = mStreams.Velocities;
		let ages = mStreams.Ages;
		let travelled = mStreams.Travelled;
		let applyVelocity = (positions != null) && (velocities != null);

		for (int32 i = 0; i < mStreams.AliveCount; i++)
		{
			if (applyVelocity)
			{
				positions[i] += velocities[i] * deltaTime;
				if (travelled != null)
					travelled[i] += Length(velocities[i]) * deltaTime;
			}
			if (ages != null)
				ages[i] += deltaTime;
		}
	}

	/// Whether a sub-emitter fires by distance, so each particle's travel has to be kept.
	private bool FiresByDistance
	{
		get
		{
			for (let link in SubEmitters)
			{
				if (link.Trigger == .Distance)
					return true;
			}
			return false;
		}
	}

	/// Sizes the trail buffers to the current budget and ring length. A resize CLEARS the
	/// trails, because the ring stride changes and the old points no longer mean anything.
	private void EnsureTrailStorage()
	{
		if ((mTrailCapacityPoints == Trail.MaxPoints) && (mTrailStates.Count == mMaxParticles))
			return;

		mTrailStates.Resize(mMaxParticles);
		mTrailPoints.Resize(mMaxParticles * Trail.MaxPoints);
		mTrailCapacityPoints = Trail.MaxPoints;
		for (int i = 0; i < mTrailStates.Count; i++)
			mTrailStates[i].Clear();
	}

	/// Records each live particle's position into its ring, when enough time has passed OR it
	/// has moved far enough. The distance test is what keeps a fast particle's ribbon smooth
	/// between the timed samples.
	private void RecordTrailPoints()
	{
		EnsureTrailStorage();

		let positions = mStreams.Positions;
		if (positions == null)
			return;
		let colors = mStreams.Colors;
		let ringLength = Trail.MaxPoints;

		for (int32 i = 0; i < mStreams.AliveCount; i++)
		{
			var state = ref mTrailStates[i];
			let position = positions[i];

			let first = (state.Count == 0);
			if (!first)
			{
				let byTime = (mTotalTime - state.LastRecordTime) >= Trail.RecordInterval;
				let byDistance = Length(position - state.LastPosition) >= Trail.MinVertexDistance;
				if (!byTime && !byDistance)
					continue;
				state.Head = (state.Head + 1) % ringLength;
			}

			var point = ref mTrailPoints[i * ringLength + state.Head];
			point.Position = position;
			point.Width = Trail.WidthStart;
			point.Color = (Trail.UseParticleColor && (colors != null)) ? colors[i]
				: Trail.TrailColor;
			point.RecordTime = mTotalTime;

			// Saturates at the ring length: past that the buffer is full and the head is
			// overwriting the oldest point.
			if (state.Count < ringLength)
				state.Count++;
			state.LastRecordTime = mTotalTime;
			state.LastPosition = position;
		}
	}

	/// Compaction that carries the trail with the particle. The streams' own swap remove
	/// moves a particle into a dead slot, so its ring has to move with it or the ribbon would
	/// jump to whoever used to be there.
	private void CompactDeadWithTrails()
	{
		let ages = mStreams.Ages;
		let lifetimes = mStreams.Lifetimes;
		if ((ages == null) || (lifetimes == null))
			return;

		EnsureTrailStorage();
		let ringLength = Trail.MaxPoints;

		for (int32 i = mStreams.AliveCount - 1; i >= 0; i--)
		{
			if (ages[i] < lifetimes[i])
				continue;

			let last = mStreams.AliveCount - 1;
			if (i < last)
			{
				mTrailStates[i] = mTrailStates[last];
				for (int32 p = 0; p < ringLength; p++)
					mTrailPoints[i * ringLength + p] = mTrailPoints[last * ringLength + p];
			}
			mTrailStates[last].Clear();
			mStreams.SwapRemove(i);
		}
	}

	private void RecordBirthEvent(int32 index)
	{
		if (mBirthCount >= MaxEventsPerFrame)
			return;

		var event = ParticleEvent();
		event.Position = mStreams.Positions[index];
		if (mStreams.Velocities != null)
			event.Velocity = mStreams.Velocities[index];
		if (mStreams.Colors != null)
			event.Color = mStreams.Colors[index];

		mBirthEvents[mBirthCount] = event;
		mBirthCount++;
	}

	private void CollectDeathEvents()
	{
		let ages = mStreams.Ages;
		let lifetimes = mStreams.Lifetimes;
		if ((ages == null) || (lifetimes == null))
			return;

		let positions = mStreams.Positions;
		let velocities = mStreams.Velocities;
		let colors = mStreams.Colors;

		for (int32 i = 0; i < mStreams.AliveCount; i++)
		{
			if (ages[i] < lifetimes[i])
				continue;
			if (mDeathCount >= MaxEventsPerFrame)
				break;

			var event = ParticleEvent();
			if (positions != null)
				event.Position = positions[i];
			if (velocities != null)
				event.Velocity = velocities[i];
			if (colors != null)
				event.Color = colors[i];

			mDeathEvents[mDeathCount] = event;
			mDeathCount++;
		}
	}

	/// One at full rate, nought culled, and a linear falloff to LodMinRate between the two
	/// distances.
	private float CalculateLodMultiplier(Float3 cameraPosition)
	{
		if ((LodStartDistance <= 0.0f) && (LodCullDistance <= 0.0f))
			return 1.0f;

		let distance = Length(Position - cameraPosition);
		if (distance <= LodStartDistance)
			return 1.0f;
		if ((LodCullDistance > 0.0f) && (distance >= LodCullDistance))
			return 0.0f;
		// An inverted or degenerate band has no falloff to interpolate across.
		if (LodCullDistance <= LodStartDistance)
			return 1.0f;

		let t = (distance - LodStartDistance) / (LodCullDistance - LodStartDistance);
		return Max(1.0f - t * (1.0f - LodMinRate), LodMinRate);
	}
}
