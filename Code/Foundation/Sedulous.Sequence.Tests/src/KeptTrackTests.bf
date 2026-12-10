using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Serialization;
using Sedulous.Sequence;
using Sedulous.Xml;
using Sedulous.Xml.Serialization;

namespace Sedulous.Sequence.Tests;

/// A track kind standing for one a plugin adds: registered, then taken back as the plugin unloads.
[Reflect(.All)]
class GainSequenceTrack : SequenceTrack
{
	public float Gain = 0.0f;

	public override float Duration => 2.0f;
	public override SequenceTrackRunner Begin(SequenceTrackContext context) => null;

	public override void Serialize(ISerializer ar)
	{
		base.Serialize(ar);
		SerializeValue(ar, "gain", ref Gain);
	}
}

/// A track whose kind is not loaded is kept as it came, in binary and in XML, and is its kind again
/// once loaded.
class KeptTrackTests
{
	/// The plugin's kind, there or not.
	private static void GainKind(bool there)
	{
		if (there)
			SequenceTracks.Register<GainSequenceTrack>();
		else
			SequenceTracks.Unregister<GainSequenceTrack>();
	}

	/// Two property tracks, the gain track, then an event track. Held by the caller.
	private static Sequence WithGain()
	{
		let sequence = new Sequence();
		sequence.Bindings.Add(new .("Mentor"));
		sequence.Bindings.Add(new .("Lamp"));
		let position = new PropertySequenceTrack();
		position.Name.Set("position");
		position.Binding = 0;
		sequence.Tracks.Add(position);
		let brightness = new PropertySequenceTrack();
		brightness.Name.Set("brightness");
		brightness.Binding = 1;
		sequence.Tracks.Add(brightness);
		let gain = new GainSequenceTrack();
		gain.Name.Set("Swell");
		gain.Binding = 1;
		gain.Gain = 0.25f;
		sequence.Tracks.Add(gain);
		let events = new EventSequenceTrack();
		events.Name.Set("events");
		events.Keys.Add(new SequenceEventKey(0.5f, "cue", "gate"));
		sequence.Tracks.Add(events);
		return sequence;
	}

	private static void WriteBinary(Sequence sequence, List<uint8> outBytes)
	{
		let stream = scope MemoryStream();
		let writer = scope BinarySerializer(stream, .Write);
		sequence.Serialize(writer);
		Test.Assert(writer.IsOk);
		outBytes.Clear();
		outBytes.AddRange(stream.Bytes);
	}

	private static bool ReadBinary(List<uint8> bytes, Sequence outSequence)
	{
		let stream = scope MemoryStream();
		stream.Write(Span<uint8>(bytes.Ptr, bytes.Count));
		stream.Seek(0, .Begin);
		let reader = scope BinarySerializer(stream, .Read);
		outSequence.Serialize(reader);
		return reader.IsOk;
	}

	private static void WriteXml(Sequence sequence, String outText)
	{
		let writer = scope XmlSerializer();
		sequence.Serialize(writer);
		Test.Assert(writer.IsOk);
		outText.Clear();
		writer.GetOutput(outText);
	}

	private static bool ReadXml(StringView text, Sequence outSequence)
	{
		let document = scope XmlDocument();
		if (document.Parse(text) != .Ok)
			return false;
		let reader = scope XmlSerializer(document);
		outSequence.Serialize(reader);
		return reader.IsOk;
	}

	/// Written in one format and read back in it.
	private static bool RoundTrip(bool xml, Sequence sequence, Sequence outSequence)
	{
		if (xml)
		{
			let text = WriteXml(sequence, .. scope .());
			return ReadXml(text, outSequence);
		}
		let bytes = WriteBinary(sequence, .. scope .());
		return ReadBinary(bytes, outSequence);
	}

	/// Read with the kind there: the track is its own kind again, with what it held.
	private static void CheckGainBack(Sequence read)
	{
		Test.Assert(read.Tracks.Count == 4, scope $"{read.Tracks.Count} tracks");
		let gain = read.Tracks[2] as GainSequenceTrack;
		Test.Assert(gain != null);
		Test.Assert(gain.Gain == 0.25f);
		Test.Assert(gain.Name == "Swell");
		Test.Assert(gain.Binding == 1);
		let events = read.Tracks[3] as EventSequenceTrack; // the track after it read in step
		Test.Assert((events != null) && (events.Keys.Count == 1) && (events.Keys[0].Value == "gate"));
	}

	[Test]
	public static void ATrackWhoseKindIsNotLoadedIsKeptAsItCameAndIsItsKindAgainOnceLoaded()
	{
		SequenceTracks.RegisterTypes();
		defer GainKind(false);
		for (let xml in bool[](false, true))
		{
			GainKind(true);
			let original = WithGain();
			defer delete original;
			let bytes = scope List<uint8>();
			let text = scope String();
			if (xml)
				WriteXml(original, text);
			else
				WriteBinary(original, bytes);

			GainKind(false); // the plugin unloads
			let without = scope Sequence();
			Test.Assert(xml ? ReadXml(text, without) : ReadBinary(bytes, without));
			Test.Assert(without.Tracks.Count == 4);
			let kept = without.Tracks[2] as KeptSequenceTrack;
			Test.Assert(kept != null);
			Test.Assert(kept.Kind == typeof(GainSequenceTrack).GetFullName(.. scope .()));
			Test.Assert(kept.Text == xml);
			Test.Assert(kept.Begin(default) == null); // it plays nothing
			Test.Assert(without.Tracks[3] is EventSequenceTrack);
			Test.Assert(without.Bindings.Count == 2);

			// Saved again without the kind, the track goes back as it came.
			let saved = scope Sequence();
			Test.Assert(RoundTrip(xml, without, saved));
			Test.Assert(saved.Tracks[2] is KeptSequenceTrack);

			GainKind(true); // the plugin is back
			let back = scope Sequence();
			Test.Assert(RoundTrip(xml, saved, back));
			CheckGainBack(back);
		}
	}

	/// The editor reads a sequence as text and keeps its undo steps as binary: a track kept from
	/// text goes through binary in its own form and comes back out as the text it was.
	[Test]
	public static void ATrackKeptFromTextSurvivesABinaryCopyAndIsWrittenBackAsItsText()
	{
		SequenceTracks.RegisterTypes();
		defer GainKind(false);
		GainKind(true);
		let original = WithGain();
		defer delete original;
		let text = WriteXml(original, .. scope .());
		GainKind(false);
		let fromText = scope Sequence();
		Test.Assert(ReadXml(text, fromText));

		let copied = scope Sequence();
		Test.Assert(ReadBinary(WriteBinary(fromText, .. scope .()), copied));
		let kept = copied.Tracks[2] as KeptSequenceTrack;
		Test.Assert(kept != null);
		Test.Assert(kept.Text);

		GainKind(true);
		let back = scope Sequence();
		Test.Assert(ReadXml(WriteXml(copied, .. scope .()), back));
		CheckGainBack(back);
	}

	[Test]
	public static void TheKeptTrackIsNotAKindTheEditorOffers()
	{
		SequenceTracks.RegisterTypes();
		for (let kind in SequenceTracks.Kinds)
			Test.Assert(kind != typeof(KeptSequenceTrack));
		Test.Assert(GlobalSerializableRegistry.IsRegistered(KeptSequenceTrack.TypeId), "its reader is");
	}
}
