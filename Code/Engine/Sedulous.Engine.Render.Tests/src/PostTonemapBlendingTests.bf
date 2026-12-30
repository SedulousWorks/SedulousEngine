using System;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Serialization;
using Sedulous.Scene;

namespace Sedulous.Engine.Render.Tests;

/// A camera's post tone map blending: stored with the camera, read as linear from a record
/// written before it existed, and chosen for a view by its camera or the scene's primary one.
class PostTonemapBlendingTests
{
	[Test]
	public static void ThePostTonemapBlendingRoundTripsAndAVersionThreeRecordBlendsLinear()
	{
		let stream = scope MemoryStream();
		{
			let writer = scope BinarySerializer(stream, .Write);
			var camera = CameraComponent();
			camera.PostTonemapBlending = .Encoded;
			camera.Serialize(writer);
			Test.Assert(writer.IsOk);
		}
		stream.Seek(0, .Begin);
		{
			let reader = scope BinarySerializer(stream, .Read);
			reader.PushVersionScope(scope SerializedDataVersion[](.(TypeIdOf("camera"), 4)));
			var read = CameraComponent();
			read.Serialize(reader);
			reader.PopVersionScope();
			Test.Assert(reader.IsOk);
			Test.Assert(read.PostTonemapBlending == .Encoded);
		}

		// A version 3 record ends at the target interval: it reads as linear and leaves what
		// follows it.
		let old = scope MemoryStream();
		{
			let writer = scope BinarySerializer(old, .Write);
			var camera = CameraComponent();
			camera.TargetInterval = 5;
			var fov = camera.FovYRadians;
			SerializeValue(writer, "fovYRadians", ref fov);
			SerializeValue(writer, "aspect", ref camera.Aspect);
			SerializeValue(writer, "nearZ", ref camera.NearZ);
			SerializeValue(writer, "farZ", ref camera.FarZ);
			writer.Key("clearColor");
			Sedulous.Core.Serialization.Serialize(writer, ref camera.ClearColor);
			SerializeValue(writer, "primary", ref camera.Primary);
			writer.Key("projection");
			SerializeEnum(writer, ref camera.Projection);
			SerializeValue(writer, "orthoHeight", ref camera.OrthoHeight);
			SerializeValue(writer, "target", ref camera.Target.Id);
			SerializeValue(writer, "targetInterval", ref camera.TargetInterval);
			var trailing = 77u;
			SerializeValue(writer, "trailing", ref trailing);
			Test.Assert(writer.IsOk);
		}
		old.Seek(0, .Begin);
		let reader = scope BinarySerializer(old, .Read);
		reader.PushVersionScope(scope SerializedDataVersion[](.(TypeIdOf("camera"), 3)));
		var camera = CameraComponent();
		camera.PostTonemapBlending = .Encoded; // the reader must leave the default it was given
		camera.Serialize(reader);
		reader.PopVersionScope();
		Test.Assert(reader.IsOk);
		Test.Assert(camera.TargetInterval == 5);
		Test.Assert(camera.PostTonemapBlending == .Encoded, "a version 3 record carries no blending");
		uint32 trailing = 0;
		SerializeValue(reader, "trailing", ref trailing);
		Test.Assert(trailing == 77);
		Test.Assert(CameraComponent().PostTonemapBlending == .Linear);
	}

	/// A view's camera blends encoded when it says so; a host's own camera (an editor page's)
	/// follows the scene's primary camera, and a scene with no camera blends linear.
	[Test]
	public static void AViewBlendsEncodedWhenItsCameraOrTheScenesPrimaryCameraSays()
	{
		let scene = scope Scene("blending");
		let cameras = scene.AddSystem<CameraComponentManager>();
		Test.Assert(!RenderExtract.CameraBlendsEncoded(scene, .Invalid, true));

		let eye = scene.CreateEntity("eye");
		cameras.Add(eye).PostTonemapBlending = .Encoded;
		Test.Assert(RenderExtract.CameraBlendsEncoded(scene, eye, false));
		Test.Assert(RenderExtract.CameraBlendsEncoded(scene, .Invalid, true));
		Test.Assert(!RenderExtract.CameraBlendsEncoded(scene, .Invalid, false));

		cameras.Edit(eye).PostTonemapBlending = .Linear;
		Test.Assert(!RenderExtract.CameraBlendsEncoded(scene, eye, false));
	}
}
