using System;
using Sedulous.Core;
using Sedulous.Core.IO;
using miniaudio_Beef;

namespace Sedulous.Audio;

/// Decodes a container a piece at a time as interleaved float PCM in its own channel count, from
/// bytes held in memory or from a stream: a streamed clip, or one kept compressed. One thread uses
/// it at a time; it allocates nothing of its own once open.
class AudioStreamDecoder
{
	private mab_decoder* mDecoder = null;
	private Span<uint8> mBytes;
	private uint64 mPosition = 0; // in mBytes
	private IStream mStream = null; // OWNED
	private uint32 mChannels = 0;
	private uint32 mSampleRate = 0;
	private uint64 mFrameCount = 0;

	public ~this()
	{
		Close();
	}

	public bool IsOpen => mDecoder != null;
	public uint32 Channels => mChannels;
	public uint32 SampleRate => mSampleRate;
	/// 0 when the container cannot tell (some mp3s).
	public uint64 FrameCount => mFrameCount;

	/// Over `bytes`, which outlive the decoder. False when they are not decodable audio.
	public bool OpenMemory(Span<uint8> bytes)
	{
		Close();
		mBytes = bytes;
		return Open(=> ReadMemory, => SeekMemory);
	}

	/// Over `stream`, which the decoder now OWNS (deleted on close, or at once when it is refused).
	/// False when it is not decodable audio.
	public bool OpenStream(IStream stream)
	{
		Close();
		if (stream == null)
			return false;
		mStream = stream;
		if (!stream.IsValid)
		{
			Close();
			return false;
		}
		return Open(=> ReadStream, => SeekStream);
	}

	public void Close()
	{
		if (mDecoder != null)
			mab_decoder_destroy(mDecoder);
		mDecoder = null;
		DeleteAndNullify!(mStream);
		mBytes = default;
		mPosition = 0;
		mChannels = 0;
		mSampleRate = 0;
		mFrameCount = 0;
	}

	/// Reads up to `frames` frames into `outSamples` (frames * Channels floats); fewer at the end.
	public uint64 Read(float* outSamples, uint64 frames)
	{
		if ((mDecoder == null) || (frames == 0))
			return 0;
		uint64 read = 0;
		mab_decoder_read_pcm_frames(mDecoder, outSamples, frames, &read);
		return read;
	}

	/// Moves to frame `frame`; false when the container cannot.
	public bool SeekToFrame(uint64 frame) => (mDecoder != null) && (mab_decoder_seek_to_frame(mDecoder, frame) == 0);

	private bool Open(mab_decoder_read_proc read, mab_decoder_seek_proc seek)
	{
		mDecoder = mab_decoder_create_callbacks(read, seek, Internal.UnsafeCastToPtr(this), (uint32)mab_format.F32, 0, 0);
		if (mDecoder != null)
		{
			mChannels = mab_decoder_get_channels(mDecoder);
			mSampleRate = mab_decoder_get_sample_rate(mDecoder);
			uint64 frames = 0;
			if (mab_decoder_get_length_frames(mDecoder, &frames) == 0)
				mFrameCount = frames;
		}
		if ((mDecoder == null) || (mChannels == 0) || (mSampleRate == 0))
		{
			Close();
			return false;
		}
		return true;
	}

	private static AudioStreamDecoder Self(void* user) => (AudioStreamDecoder)Internal.UnsafeCastToObject(user);

	private static uint ReadMemory(void* user, void* outBytes, uint bytes)
	{
		let self = Self(user);
		let length = (uint64)self.mBytes.Length;
		let left = length - Math.Min(self.mPosition, length);
		let count = (int)Math.Min(left, (uint64)bytes);
		if (count > 0)
			Internal.MemCpy(outBytes, self.mBytes.Ptr + (int)self.mPosition, count);
		self.mPosition += (uint64)count;
		return (uint)count;
	}

	private static int32 SeekMemory(void* user, int64 offset, int32 origin)
	{
		let self = Self(user);
		let length = (int64)self.mBytes.Length;
		let start = (origin == (int32)mab_seek_origin.Start) ? 0 : (origin == (int32)mab_seek_origin.Current) ? (int64)self.mPosition : length;
		let target = start + offset;
		if ((target < 0) || (target > length))
			return 0;
		self.mPosition = (uint64)target;
		return 1;
	}

	private static uint ReadStream(void* user, void* outBytes, uint bytes)
	{
		let got = Self(user).mStream.Read(.((uint8*)outBytes, (int)bytes));
		return (got > 0) ? (uint)got : 0;
	}

	private static int32 SeekStream(void* user, int64 offset, int32 origin)
	{
		let mapped = (origin == (int32)mab_seek_origin.Start) ? SeekOrigin.Begin : (origin == (int32)mab_seek_origin.Current) ? SeekOrigin.Current : SeekOrigin.End;
		return (Self(user).mStream.Seek(offset, mapped) >= 0) ? 1 : 0;
	}
}
