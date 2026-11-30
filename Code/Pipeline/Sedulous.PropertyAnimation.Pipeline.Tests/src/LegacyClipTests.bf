using System;
using Sedulous.Content;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Serialization;
using Sedulous.Pipeline.Core;
using Sedulous.PropertyAnimation;
using Sedulous.PropertyAnimation.Resource;
using Sedulous.VFS;
using Sedulous.Xml.Serialization;

namespace Sedulous.PropertyAnimation.Pipeline.Tests;

/// A clip asset saved before a track's target had a source (version 0: its targets under
/// `trackComponent`, each a component's name) reads with each target as a component's, and is
/// written back at version 1.
class LegacyClipTests
{
	private const String cRoot = "scratch_propanim_v0_db";
	/// The fixture's own instance id, replaced by the test instance's.
	private const String cFixtureId = "5cf73e79-76d8-a949-b7e1-3232f491a875";

	private static bool Fixture(StringView name, String outText)
	{
		var dir = GetCurrentDirectory(.. scope .());
		for (int i < 8)
		{
			for (let under in StringView[2]("Code/Pipeline/Sedulous.PropertyAnimation.Pipeline.Tests",
				"Pipeline/Sedulous.PropertyAnimation.Pipeline.Tests"))
			{
				let file = PathJoin(PathJoin(dir, under, .. scope .()), name, .. scope .());
				if (FileExists(file))
					return System.IO.File.ReadAllText(file, outText) case .Ok;
			}
			let parent = PathParent(dir, .. scope .());
			if (parent == dir)
				break;
			dir.Set(parent);
		}
		return false;
	}

	[Test]
	public static void AClipSavedBeforeSourcesReadsItsTargetsAsComponentsAndWritesBackAtOne()
	{
		PropertyAnimationPipeline.RegisterAll();
		let text = scope String();
		Test.Assert(Fixture("ArrowBobV0.xasset", text));
		Test.Assert(text.Contains("trackComponent") && !text.Contains("trackSource"), "the version 0 wire");

		RemoveDirectoryRecursive(cRoot);
		CreateDirectory(cRoot);
		defer { RemoveDirectoryRecursive(cRoot); }
		let mount = scope NativeFileSystem(cRoot);
		SerializerFactory serializers = scope (stream, mode) => new XmlSerializerContext(stream, mode);
		let database = scope ContentDatabase(mount, serializers, "xasset");
		let instance = database.RootGroup.CreateInstance("ArrowBob", typeof(PropertyAnimationClipAsset).GetFullName(.. scope .()));
		Test.Assert(instance != null);
		text.Replace(cFixtureId, instance.Id.ToString(.. scope .()));

		let stream = scope MemoryStream();
		stream.Write(.((uint8*)text.Ptr, text.Length));
		stream.Seek(0, .Begin);
		let reason = scope String();
		let object = instance.ReadObjectFrom(stream, reason);
		let asset = object as PropertyAnimationClipAsset;
		defer delete object;
		Test.Assert(asset != null, reason);

		let clip = scope PropertyAnimationClip();
		asset.Source.FillClip(clip);
		Test.Assert(clip.Tracks.Count == 1);
		let track = clip.Tracks[0];
		Test.Assert(track.Source == PropertyTargetSources.cComponent);
		Test.Assert(track.Target == "Transform");
		Test.Assert(track.PropertyPath == "Position");
		Test.Assert(track.Kind == .Float3);
		Test.Assert(Math.Abs(track.Channels[1].Evaluate(0.6f) - 7.1f) < 0.001f, "the keys read in step");

		// Written now: its own envelope at version 1, and each target with its source.
		let written = scope MemoryStream();
		{
			let context = scope XmlSerializerContext(written, .Write);
			asset.Serialize(context.Serializer);
			context.Flush(written);
		}
		let now = scope String((char8*)written.Bytes.Ptr, written.Bytes.Length);
		Test.Assert(now.Contains("dataVersions") && now.Contains("trackSource") && now.Contains("trackTarget"), now);
		Test.Assert(!now.Contains("trackComponent"), now);
		written.Seek(0, .Begin);
		let context = scope XmlSerializerContext(written, .Read);
		let read = scope PropertyAnimationClipAsset();
		read.Serialize(context.Serializer);
		Test.Assert(context.Serializer.IsPayloadOk);
		Test.Assert((read.Source.TrackSource.Count == 1) && (read.Source.TrackSource[0] == PropertyTargetSources.cComponent));
		Test.Assert(read.Source.TrackTarget[0] == "Transform");
	}
}
