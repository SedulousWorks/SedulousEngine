using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.Serialization;
using Sedulous.PropertyAnimation;

namespace Sedulous.PropertyAnimation.Resource;

/// The cooked WIRE for a clip: FLAT PARALLEL ARRAYS, so the serializer never nests.
///
/// The scalar key pool is shared by every channel and indexed per channel; the channels
/// appear in track then channel order; the rotation keys have a pool of their own, indexed
/// per track.
///
/// Reconstruction walks the SAME order the writer used, and every index is bounded against
/// the pool it reads from: a malformed record yields a partial but safe clip rather than a
/// read past the end of an array.
///
/// Described by hand rather than by [Serializable], for the clip asset's legacy reader: a wire saved
/// before a track's target had a source keeps its targets under `trackComponent`, every one a
/// component's name.
class PropertyAnimationClipSource : ISerializable
{
	public static readonly uint64 TypeId = TypeIdOf("Sedulous.PropertyAnimation.Resource.PropertyAnimationClipSource");

	public float Duration = 0.0f;

	// Per track: its target's source and name, and its property path.
	public List<String> TrackSource = new .() ~ DeleteContainerAndItems!(_);
	public List<String> TrackTarget = new .() ~ DeleteContainerAndItems!(_);
	public List<String> TrackPath = new .() ~ DeleteContainerAndItems!(_);
	public List<uint8> TrackKind = new .() ~ delete _;

	// Per scalar CHANNEL, in track then channel order.
	public List<uint32> ChannelKeyStart = new .() ~ delete _;
	public List<uint32> ChannelKeyCount = new .() ~ delete _;

	// The scalar key pool.
	public List<float> KeyTime = new .() ~ delete _;
	public List<float> KeyValue = new .() ~ delete _;
	public List<float> KeyTangentIn = new .() ~ delete _;
	public List<float> KeyTangentOut = new .() ~ delete _;
	public List<uint8> KeyInterp = new .() ~ delete _;

	// Per track: its run of rotation keys, empty for a track that is not a rotation.
	public List<uint32> TrackQuatStart = new .() ~ delete _;
	public List<uint32> TrackQuatCount = new .() ~ delete _;
	public List<float> QuatTime = new .() ~ delete _;
	public List<Float4> QuatValue = new .() ~ delete _;

	/// Per scalar key: its CurveTangentMode, what an editor keeps. Appended, so a clip saved
	/// before modes reads with none, and each key Broken, its tangents as stored.
	public List<uint8> KeyTangentMode = new .() ~ delete _;

	public void Serialize(ISerializer ar) => SerializeFields(ar, false);

	/// The wire, key by key. `previousLayout` reads one saved before a target had a source (its
	/// targets under `trackComponent`): the clip asset's legacy reader, one data version back.
	public void SerializeFields(ISerializer ar, bool previousLayout)
	{
		ar.BeginObject();
		ar.Key("duration");
		SerializeValue(ar, ref Duration);
		if ((ar.Mode == .Read) && previousLayout)
		{
			ar.Key("trackComponent");
			SerializeList(ar, TrackTarget);
			ClearAndDeleteItems!(TrackSource);
			for (int i < TrackTarget.Count)
				TrackSource.Add(new String(PropertyTargetSources.cComponent));
		}
		else
		{
			ar.Key("trackSource");
			SerializeList(ar, TrackSource);
			ar.Key("trackTarget");
			SerializeList(ar, TrackTarget);
		}
		ar.Key("trackPath");
		SerializeList(ar, TrackPath);
		ar.Key("trackKind");
		SerializeList(ar, TrackKind);
		ar.Key("channelKeyStart");
		SerializeList(ar, ChannelKeyStart);
		ar.Key("channelKeyCount");
		SerializeList(ar, ChannelKeyCount);
		ar.Key("keyTime");
		SerializeList(ar, KeyTime);
		ar.Key("keyValue");
		SerializeList(ar, KeyValue);
		ar.Key("keyTangentIn");
		SerializeList(ar, KeyTangentIn);
		ar.Key("keyTangentOut");
		SerializeList(ar, KeyTangentOut);
		ar.Key("keyInterp");
		SerializeList(ar, KeyInterp);
		ar.Key("trackQuatStart");
		SerializeList(ar, TrackQuatStart);
		ar.Key("trackQuatCount");
		SerializeList(ar, TrackQuatCount);
		ar.Key("quatTime");
		SerializeList(ar, QuatTime);
		ar.Key("quatValue");
		SerializeList(ar, QuatValue);
		// Appended: a keyed wire saved before modes has no key for it, and reads each key Broken.
		if ((ar.Mode != .Read) || ar.HasKey("keyTangentMode"))
		{
			ar.Key("keyTangentMode");
			SerializeList(ar, KeyTangentMode);
		}
		ar.EndObject();
	}

	/// Flattens a runtime clip into the wire, which is the cooking half. The channels are
	/// appended in track then channel order, so the walk back reconstructs them identically.
	public static void FromClip(PropertyAnimationClip clip, PropertyAnimationClipSource outSource)
	{
		outSource.Duration = clip.Duration;

		ClearAndDeleteItems!(outSource.TrackSource);
		ClearAndDeleteItems!(outSource.TrackTarget);
		ClearAndDeleteItems!(outSource.TrackPath);
		outSource.TrackKind.Clear();
		outSource.ChannelKeyStart.Clear();
		outSource.ChannelKeyCount.Clear();
		outSource.KeyTime.Clear();
		outSource.KeyValue.Clear();
		outSource.KeyTangentIn.Clear();
		outSource.KeyTangentOut.Clear();
		outSource.KeyInterp.Clear();
		outSource.KeyTangentMode.Clear();
		outSource.TrackQuatStart.Clear();
		outSource.TrackQuatCount.Clear();
		outSource.QuatTime.Clear();
		outSource.QuatValue.Clear();

		for (let track in clip.Tracks)
		{
			outSource.TrackSource.Add(new String(track.Source));
			outSource.TrackTarget.Add(new String(track.Target));
			outSource.TrackPath.Add(new String(track.PropertyPath));
			outSource.TrackKind.Add((uint8)track.Kind);

			let channelCount = (int)track.Kind.ChannelCount;
			for (int c < channelCount)
			{
				let keys = track.Channels[c].Keys;
				outSource.ChannelKeyStart.Add((uint32)outSource.KeyTime.Count);
				outSource.ChannelKeyCount.Add((uint32)keys.Count);

				for (let key in keys)
				{
					outSource.KeyTime.Add(key.Time);
					outSource.KeyValue.Add(key.Value);
					outSource.KeyTangentIn.Add(key.TangentIn);
					outSource.KeyTangentOut.Add(key.TangentOut);
					outSource.KeyInterp.Add((uint8)key.Interpolation);
					outSource.KeyTangentMode.Add((uint8)key.TangentMode);
				}
			}

			outSource.TrackQuatStart.Add((uint32)outSource.QuatTime.Count);
			outSource.TrackQuatCount.Add((uint32)track.QuatKeys.Count);
			for (let key in track.QuatKeys)
			{
				outSource.QuatTime.Add(key.Time);
				outSource.QuatValue.Add(.(key.Value.X, key.Value.Y, key.Value.Z, key.Value.W));
			}
		}
	}

	/// Rebuilds a runtime clip from the wire, which is the loading half.
	public void FillClip(PropertyAnimationClip outClip)
	{
		outClip.Duration = Duration;
		ClearAndDeleteItems!(outClip.Tracks);

		let trackCount = TrackKind.Count;
		var channelCursor = 0;

		for (int i < trackCount)
		{
			let track = new PropertyTrack();

			if ((i < TrackSource.Count) && !TrackSource[i].IsEmpty)
				track.Source.Set(TrackSource[i]);
			if (i < TrackTarget.Count)
				track.Target.Set(TrackTarget[i]);
			if (i < TrackPath.Count)
				track.PropertyPath.Set(TrackPath[i]);

			// RANGE GUARD the kind: an out of range byte would make the channel count wrong and
			// desynchronise the cursor for every LATER track. Corrupt reads as a float, which
			// is a deterministic single channel walk.
			let rawKind = TrackKind[i];
			track.Kind = (rawKind <= (uint8)TrackValueKind.Color)
				? (TrackValueKind)rawKind
				: TrackValueKind.Float;

			let channelCount = (int)track.Kind.ChannelCount;
			for (int c = 0; (c < channelCount) && (channelCursor < ChannelKeyStart.Count); c++)
			{
				let start = ChannelKeyStart[channelCursor];
				let count = (channelCursor < ChannelKeyCount.Count)
					? ChannelKeyCount[channelCursor]
					: 0;

				for (uint32 j = 0; j < count; j++)
				{
					let index = (int)(start + j);
					if (index >= KeyTime.Count)
						break;

					var key = CurveKey();
					key.Time = KeyTime[index];
					key.Value = (index < KeyValue.Count) ? KeyValue[index] : 0.0f;
					key.TangentIn = (index < KeyTangentIn.Count) ? KeyTangentIn[index] : 0.0f;
					key.TangentOut = (index < KeyTangentOut.Count) ? KeyTangentOut[index] : 0.0f;

					// A truncated or out of range mode keeps the key's own default, which is
					// linear, rather than silently becoming a hold.
					if ((index < KeyInterp.Count)
						&& (KeyInterp[index] <= (uint8)CurveKeyInterpolation.Cubic))
						key.Interpolation = (CurveKeyInterpolation)KeyInterp[index];
					// A wire without modes, or a mode out of range: Broken, the tangents as stored.
					if ((index < KeyTangentMode.Count)
						&& (KeyTangentMode[index] <= (uint8)CurveTangentMode.Flat))
						key.TangentMode = (CurveTangentMode)KeyTangentMode[index];

					if (c < PropertyTrack.cMaxChannels)
						track.Channels[c].AddKey(key);
				}

				channelCursor++;
			}

			if ((track.Kind == .Quat) && (i < TrackQuatStart.Count))
			{
				let start = TrackQuatStart[i];
				let count = (i < TrackQuatCount.Count) ? TrackQuatCount[i] : 0;

				for (uint32 j = 0; j < count; j++)
				{
					let index = (int)(start + j);
					if ((index >= QuatTime.Count) || (index >= QuatValue.Count))
						break;

					let value = QuatValue[index];
					track.QuatKeys.Add(.(QuatTime[index], .(value.X, value.Y, value.Z, value.W)));
				}
			}

			outClip.Tracks.Add(track);
		}
	}
}
