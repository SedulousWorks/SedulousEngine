using System;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Serialization;
using Sedulous.PropertyAnimation;
using Sedulous.Sequence;
using Sedulous.Sequence.Resource;
using Sedulous.Xml.Serialization;

namespace Sedulous.Sequence.Pipeline.Tests;

/// A sequence asset saved before a property track's target had a source (version 0: the target
/// under `component`, a component's name) reads with the target as a component's.
class LegacySequenceTests
{
	[Test]
	public static void ASequenceSavedBeforeSourcesReadsItsPropertyTargetsAsComponents()
	{
		SequenceResources.RegisterAll(); // the track kinds a read makes
		let asset = scope SequenceAsset();
		asset.Source.Sequence.Bindings.Add(new .("Mentor"));
		let walk = new PropertySequenceTrack();
		walk.Name.Set("walk");
		walk.Binding = 0;
		walk.Property.Target.Set(TrackTargets.cTransform);
		walk.Property.PropertyPath.Set("Position");
		walk.Property.Kind = .Float3;
		walk.Property.Channels[0].AddKey(.(0.0f, 0.0f));
		walk.Property.Channels[0].AddKey(.(2.0f, 4.0f));
		asset.Source.Sequence.Tracks.Add(walk);
		let cues = new EventSequenceTrack();
		cues.Keys.Add(new .(1.0f, "cue", "gate"));
		asset.Source.Sequence.Tracks.Add(cues);

		let written = scope MemoryStream();
		{
			let context = scope XmlSerializerContext(written, .Write);
			asset.Serialize(context.Serializer);
			context.Flush(written);
		}
		let text = scope String((char8*)written.Bytes.Ptr, written.Bytes.Length);
		Test.Assert(text.Contains("dataVersions"), "written now: its own envelope");

		// The version 0 shape: no envelope of its own, and the target under `component`.
		let begin = text.IndexOf("<array name=\"dataVersions\"");
		let end = text.IndexOf("</array>", begin);
		Test.Assert((begin >= 0) && (end > begin));
		text.Remove(begin, end + "</array>".Length - begin);
		Test.Assert(text.Contains("<string name=\"source\">component</string>"), text);
		text.Replace("<string name=\"source\">component</string>", "<string name=\"component\">Transform</string>");
		text.Replace("<string name=\"target\">Transform</string>", "");

		let old = scope MemoryStream();
		old.Write(.((uint8*)text.Ptr, text.Length));
		old.Seek(0, .Begin);
		let context = scope XmlSerializerContext(old, .Read);
		let read = scope SequenceAsset();
		read.Serialize(context.Serializer);
		Test.Assert(context.Serializer.IsPayloadOk);
		let sequence = read.Source.Sequence;
		Test.Assert(sequence.Tracks.Count == 2, "the tracks after it read in step");
		let property = sequence.Tracks[0] as PropertySequenceTrack;
		Test.Assert(property != null);
		Test.Assert(property.Property.Source == PropertyTargetSources.cComponent);
		Test.Assert(property.Property.Target == TrackTargets.cTransform);
		Test.Assert(property.Property.PropertyPath == "Position");
		Test.Assert(Math.Abs(property.Property.Channels[0].Evaluate(2.0f) - 4.0f) < 0.001f);
		Test.Assert((sequence.Tracks[1] as EventSequenceTrack).Keys[0].Name == "cue");
	}
}
