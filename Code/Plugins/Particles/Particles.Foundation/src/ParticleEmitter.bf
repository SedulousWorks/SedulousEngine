using System;
using Sedulous.Core;

namespace Particles;

/// Spawn TIMING only. It answers how many particles are due this frame and spawns none of
/// them, which is what keeps the emission window, the bursts and the budget in one place.
[Scriptable(.AllPublic)]
[Reflect(.Type | .NonStaticFields | .DefaultConstructor)]
class ParticleEmitter
{
	public EmissionMode Mode = .Continuous;
	// Each row where it does something: the spawn rate in the continuous modes, the bursts in the
	// burst modes (VisibleWhen of the mode's raw value).
	/// Particles per second, for the continuous modes.
	[VisibleWhen("Mode=0,2"), Description("Particles a second")]
	public float SpawnRate = 10.0f;
	[VisibleWhen("Mode=1,2")]
	public int32 BurstCount = 0;
	/// Seconds between bursts. Nought or less means ONE burst, on the first frame.
	[VisibleWhen("Mode=1,2"), Description("Seconds between bursts; 0 bursts once")]
	public float BurstInterval = 0.0f;
	/// How many bursts before stopping. Nought is forever.
	[VisibleWhen("Mode=1,2"), Description("Bursts in all; 0 bursts on and on")]
	public int32 BurstCycles = 0;
	[DisplayName("Emits"), Description("Off: it emits only when another system's sub-emitter link spawns it")]
	public bool IsEmitting = true;
	/// Seconds from the system's start before it emits anything: the window, its loop and the
	/// bursts begin when it ends, so the systems of one effect can start one after another (a
	/// flash, then a ring, then debris). Once per start; a loop does not wait again.
	[Description("Seconds before it starts emitting")]
	public float StartDelay = 0.0f;
	/// The emission window in seconds. Nought emits forever.
	[Description("Seconds it emits; 0 emits on and on")]
	public float Duration = 0.0f;
	/// Whether the window restarts when it runs out, rather than emitting once and stopping.
	[Description("With a duration: emits for it again and again")]
	public bool Looping = true;

	private float mDelayElapsed = 0.0f;
	private float mCycleTime = 0.0f;
	private float mSpawnAccumulator = 0.0f;
	private float mBurstTimer = 0.0f;
	private int32 mBurstCyclesCompleted = 0;
	private bool mSingleBurstDone = false;

	/// How many particles are due this frame.
	///
	/// The continuous rate is ACCUMULATED rather than rounded per frame, so a rate below one
	/// per frame still emits at the right average and a frame rate change does not change how
	/// many particles come out. `rateScale` thins the emission (level of detail): applied to the
	/// rate before it gathers, so a slow emitter at half detail still spawns, at half its rate.
	public int32 CalculateSpawnCount(float deltaTime, float rateScale = 1.0f)
	{
		if (!IsEmitting)
			return 0;

		// The start delay swallows time first; the part of a step past its end is what the window
		// and the bursts see, so a delay that ends mid-step loses none of the step.
		var deltaTime;
		if (mDelayElapsed < StartDelay)
		{
			let waited = Math.Min(StartDelay - mDelayElapsed, deltaTime);
			mDelayElapsed += waited;
			deltaTime -= waited;
			if (mDelayElapsed < StartDelay)
				return 0;
		}

		// A one-shot: the part of the step inside the window emits, and the window closes after it,
		// so a step longer than the whole window (a hitch) still fires its burst.
		if ((Duration > 0.0f) && !Looping)
		{
			let left = Duration - mCycleTime;
			let inside = (left <= 0.0f) ? 0.0f : Math.Min(deltaTime, left);
			mCycleTime += deltaTime;
			let emitted = Emit(inside, rateScale);
			if (mCycleTime >= Duration)
				IsEmitting = false; // a one-shot done: the effect can finish
			return emitted;
		}

		// A loop: the step is split at each window's end. The part before it emits in the old cycle,
		// then the new one re-arms the bursts and their timer, so each cycle's bursts fall at the
		// same times from its start (a step longer than a window covers each).
		if (Duration > 0.0f)
		{
			int32 emitted = 0;
			while (true)
			{
				let inside = Math.Min(deltaTime, Duration - mCycleTime);
				emitted += Emit(inside, rateScale);
				mCycleTime += inside;
				deltaTime -= inside;
				if (mCycleTime < Duration)
					return emitted;
				mCycleTime = 0.0f;
				mBurstTimer = 0.0f;
				mSingleBurstDone = false;
				mBurstCyclesCompleted = 0;
				if (deltaTime <= 0.0f)
					return emitted;
			}
		}
		return Emit(deltaTime, rateScale);
	}

	/// The particles `time` seconds of emission bring: the rate's, and the bursts due.
	private int32 Emit(float time, float rateScale)
	{
		int32 count = 0;

		if ((Mode == .Continuous) || (Mode == .ContinuousAndBurst))
		{
			mSpawnAccumulator += SpawnRate * rateScale * time;
			let whole = (int32)mSpawnAccumulator;
			count += whole;
			// The fraction is KEPT, which is the whole point of the accumulator.
			mSpawnAccumulator -= (float)whole;
		}

		if ((Mode == .Burst) || (Mode == .ContinuousAndBurst))
		{
			if (BurstInterval <= 0.0f)
			{
				if (!mSingleBurstDone)
				{
					count += ScaledBurst(rateScale);
					mSingleBurstDone = true;
				}
			}
			else
			{
				mBurstTimer += time;
				// A while rather than an if, so a long step fires every burst it covers.
				while ((mBurstTimer >= BurstInterval)
					&& ((BurstCycles == 0) || (mBurstCyclesCompleted < BurstCycles)))
				{
					count += ScaledBurst(rateScale);
					mBurstTimer -= BurstInterval;
					mBurstCyclesCompleted++;
				}
			}
		}

		return count;
	}

	/// Whether the start delay is still running.
	public bool Waiting => mDelayElapsed < StartDelay;

	/// A one-shot whose duration has run out (its cycle starts over on Reset).
	public bool CycleDone => (Duration > 0.0f) && !Looping && (mCycleTime >= Duration);

	/// A burst thinned by the level of detail, rounded: a burst of one at half detail still fires.
	private int32 ScaledBurst(float rateScale)
		=> (rateScale >= 1.0f) ? BurstCount : (int32)((float)BurstCount * rateScale + 0.5f);

	/// Forgets the timing state, leaving the configuration alone.
	public void Reset()
	{
		mSpawnAccumulator = 0.0f;
		mBurstTimer = 0.0f;
		mBurstCyclesCompleted = 0;
		mSingleBurstDone = false;
		mCycleTime = 0.0f;
		mDelayElapsed = 0.0f;
	}
}
