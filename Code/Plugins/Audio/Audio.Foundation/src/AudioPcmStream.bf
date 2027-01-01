using System;
using System.Collections;
using System.Threading;
using Sedulous.Core;

namespace Sedulous.Audio;

/// A clip decoded ahead of the voice that plays it, for a streamed clip and one kept compressed.
///
/// A ring of blocks of decoded frames, about a second, with ONE writer (Fill, run by a job on the
/// global job system, or by the engine's update where there is no worker) and ONE reader (the
/// backend's mixing thread, through IAudioPcmSource), without locks. A seek bumps an epoch: the
/// writer decodes from the new place and tags its blocks with it, and the reader drops blocks of
/// an older one. Looping and loop points are the writer's: it wraps the decoder, so the reader
/// only ever sees frames in order, and the stream ends only when it does not loop.
class AudioPcmStream : IAudioPcmSource
{
	public const uint32 cBlockFrames = 2048;

	private struct Block
	{
		public uint64 Epoch;
		/// Where in the clip it begins (the cursor).
		public uint64 StartFrame;
		public uint32 Frames;
		/// The clip's last block (it does not loop).
		public bool End;
	}

	private AudioStreamDecoder mDecoder = new .() ~ delete _;
	private uint32 mChannels = 0;
	private uint32 mSampleRate = 0;
	/// The blocks' frames, cBlockFrames each.
	private List<float> mSamples = new .() ~ delete _;
	private List<Block> mBlocks = new .() ~ delete _;

	// Shared between the threads: read and written atomically.
	/// Blocks written (the writer's).
	private uint64 mWrite = 0;
	/// Blocks read (the reader's).
	private uint64 mRead = 0;
	/// Bumped by each seek.
	private uint64 mEpoch = 0;
	private uint64 mSeekFrame = 0;
	private bool mLooping = false;
	private uint64 mLoopStart = 0;
	private uint64 mLoopEnd = 0;
	/// The clip's frames, once known.
	private uint64 mLength = 0;

	// The writer's own.
	private uint64 mFillEpoch = 0;
	/// The decoder's frame.
	private uint64 mPosition = 0;
	private bool mDecoderDone = false;
	/// The last seek failed: the next block is an empty one marked as the end.
	private bool mSeekFailed = false;

	// The reader's own, and what it tells.
	/// Frames read of the current block.
	private uint32 mOffset = 0;
	private uint64 mCursor = 0;
	private uint64 mEndedEpoch = uint64.MaxValue;

	/// Over `clip`'s stream source, or its bytes when it keeps them compressed (which then outlive
	/// the stream). False when they do not decode.
	public bool Open(AudioClip clip)
	{
		let opened = (clip.Stream && (clip.StreamSource != null))
			? mDecoder.OpenStream(clip.StreamSource.OpenStream())
			: mDecoder.OpenMemory(clip.EncodedBytes);
		if (!opened)
			return false;
		mChannels = mDecoder.Channels;
		mSampleRate = mDecoder.SampleRate;
		Interlocked.Store(ref mLength, mDecoder.FrameCount, .Relaxed);
		// About a second of blocks, and never fewer than four.
		let count = Math.Max((uint32)4, (mSampleRate + cBlockFrames - 1) / cBlockFrames + 1);
		mBlocks.Resize((int)count);
		mSamples.Resize((int)(count * cBlockFrames * mChannels));
		return true;
	}

	// ---- the engine's side (its own thread) ----

	public void SetLooping(bool looping) => Interlocked.Store(ref mLooping, looping, .Relaxed);

	/// The loop's frames (an end of nought: the clip's end).
	public void SetLoopPoints(uint64 startFrame, uint64 endFrame)
	{
		Interlocked.Store(ref mLoopStart, startFrame, .Relaxed);
		Interlocked.Store(ref mLoopEnd, endFrame, .Relaxed);
	}

	/// Plays on from `frame`: what is decoded ahead is dropped, and the next fill starts there.
	public void Seek(uint64 frame)
	{
		Interlocked.Store(ref mSeekFrame, frame, .Relaxed);
		Interlocked.Store(ref mCursor, frame, .Relaxed); // where it plays from, told at once
		Interlocked.Increment(ref mEpoch, .Release);
	}

	public float CursorSeconds => (mSampleRate > 0)
		? (float)((double)Interlocked.Load(ref mCursor, .Relaxed) / mSampleRate)
		: 0.0f;

	/// Whether a fill would decode anything: a block free, or a seek not yet taken.
	public bool WantsFill
	{
		get
		{
			if (Interlocked.Load(ref mEpoch, .Acquire) != mFillEpoch)
				return true;
			return !mDecoderDone
				&& ((Interlocked.Load(ref mWrite, .Relaxed) - Interlocked.Load(ref mRead, .Acquire)) < (uint64)mBlocks.Count);
		}
	}

	// ---- the job that fills it (one at a time) ----

	/// Decodes into every free block.
	public void Fill()
	{
		let epoch = Interlocked.Load(ref mEpoch, .Acquire);
		if (epoch != mFillEpoch)
		{
			mFillEpoch = epoch;
			mPosition = Interlocked.Load(ref mSeekFrame, .Relaxed);
			mDecoderDone = false;
			// A seek the decoder cannot take (to the clip's very end, or past it) ends the clip
			// there, or wraps to the loop when it loops. It is told with an empty block marked as
			// the end: without one the reader never learns the clip ended, and the voice plays
			// silence for ever.
			mSeekFailed = !mDecoder.SeekToFrame(mPosition) && (mPosition != 0) &&
				!(Interlocked.Load(ref mLooping, .Relaxed) && Wrap());
		}
		while (!mDecoderDone)
		{
			let write = Interlocked.Load(ref mWrite, .Relaxed);
			if ((write - Interlocked.Load(ref mRead, .Acquire)) >= (uint64)mBlocks.Count)
				return; // full
			if (Interlocked.Load(ref mEpoch, .Acquire) != epoch)
				return; // a seek came in: the next fill takes it
			let index = (int)(write % (uint64)mBlocks.Count);
			let block = &mBlocks[index];
			let samples = &mSamples[index * (int)cBlockFrames * (int)mChannels];
			block.StartFrame = mPosition;
			if (mSeekFailed)
			{
				mSeekFailed = false;
				block.Frames = 0;
				block.End = true;
			}
			else
				block.Frames = Decode(samples, out block.End);
			block.Epoch = epoch;
			mDecoderDone = block.End;
			Interlocked.Store(ref mWrite, write + 1, .Release);
		}
	}

	// ---- the backend's side (its mixing thread) ----

	public uint32 Channels => mChannels;
	public uint32 SampleRate => mSampleRate;

	public uint64 Read(float* outFrames, uint64 frames)
	{
		uint64 done = 0;
		let epoch = Interlocked.Load(ref mEpoch, .Acquire);
		while (done < frames)
		{
			let read = Interlocked.Load(ref mRead, .Relaxed);
			if (read == Interlocked.Load(ref mWrite, .Acquire))
				break; // an underrun (or the end, once the last block is through)
			let index = (int)(read % (uint64)mBlocks.Count);
			let block = mBlocks[index];
			if (block.Epoch != epoch)
			{
				mOffset = 0; // from before a seek: dropped
				Interlocked.Store(ref mRead, read + 1, .Release);
				continue;
			}
			let take = Math.Min((uint64)(block.Frames - mOffset), frames - done);
			let from = &mSamples[(index * (int)cBlockFrames + (int)mOffset) * (int)mChannels];
			Internal.MemCpy(outFrames + done * mChannels, from, (int)(take * mChannels) * sizeof(float));
			done += take;
			mOffset += (uint32)take;
			Interlocked.Store(ref mCursor, InLoop(block.StartFrame + mOffset), .Relaxed);
			if (mOffset >= block.Frames)
			{
				mOffset = 0;
				Interlocked.Store(ref mRead, read + 1, .Release);
				if (block.End)
				{
					Interlocked.Store(ref mEndedEpoch, epoch, .Release);
					break;
				}
			}
		}
		return done;
	}

	public bool Ended => Interlocked.Load(ref mEndedEpoch, .Acquire) == Interlocked.Load(ref mEpoch, .Acquire);

	/// A frame counted on from a block's first is past the loop's end when the block wraps: folded
	/// back into the loop.
	private uint64 InLoop(uint64 frame)
	{
		if (!Interlocked.Load(ref mLooping, .Relaxed))
			return frame;
		let loopEnd = Interlocked.Load(ref mLoopEnd, .Relaxed);
		let end = (loopEnd > 0) ? loopEnd : Interlocked.Load(ref mLength, .Relaxed);
		let start = Interlocked.Load(ref mLoopStart, .Relaxed);
		if ((end <= start) || (frame < end))
			return frame;
		return start + (frame - start) % (end - start);
	}

	/// Decodes one block's worth into `outSamples`, wrapping at the loop or the clip's end when it
	/// loops. `end` says the clip ended without looping.
	private uint32 Decode(float* outSamples, out bool end)
	{
		end = false;
		uint32 filled = 0;
		uint32 emptyWraps = 0; // a loop that decodes nothing would spin: give up after two
		while (filled < cBlockFrames)
		{
			let looping = Interlocked.Load(ref mLooping, .Relaxed);
			let loopEnd = looping ? Interlocked.Load(ref mLoopEnd, .Relaxed) : 0;
			if ((loopEnd > 0) && (mPosition >= loopEnd))
			{
				if (!Wrap() || (++emptyWraps > 2))
				{
					end = true;
					break;
				}
				continue;
			}
			var want = (uint64)(cBlockFrames - filled);
			if (loopEnd > 0)
				want = Math.Min(want, loopEnd - mPosition);
			let got = mDecoder.Read(outSamples + filled * mChannels, want);
			filled += (uint32)got;
			mPosition += got;
			if (got > 0)
				emptyWraps = 0;
			if ((got < want) && ((loopEnd == 0) || (mPosition < loopEnd)))
			{
				// The clip's end, and so its length (some containers cannot tell it before).
				Interlocked.Store(ref mLength, mPosition, .Relaxed);
				if (!looping || !Wrap() || (++emptyWraps > 2))
				{
					end = true;
					break;
				}
			}
		}
		return filled;
	}

	private bool Wrap()
	{
		mPosition = Interlocked.Load(ref mLoopStart, .Relaxed);
		return mDecoder.SeekToFrame(mPosition);
	}
}
