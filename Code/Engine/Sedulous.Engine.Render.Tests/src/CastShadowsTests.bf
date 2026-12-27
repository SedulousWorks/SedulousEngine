using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Serialization;
using Sedulous.Geometry;
using Sedulous.Materials;
using Sedulous.Render;
using Sedulous.Resource;
using Sedulous.Scene;
using Sedulous.Scene.Resource;

namespace Sedulous.Engine.Render.Tests;

/// A mesh or an instanced set that casts no shadow: its draw items are no casters, the switch is
/// saved with the scene, and a record saved before the switch reads as casting.
class CastShadowsTests
{
	private static bool Near(float a, float b) => Math.Abs(a - b) < 1e-5f;

	[Test]
	public static void AMeshAndAnInstancedSetThatCastNoneDrawItemsThatAreNoCasters()
	{
		let scene = scope Scene("world");
		let meshes = scene.AddSystem<MeshComponentManager>();
		let sets = scene.AddSystem<InstancedMeshComponentManager>();
		let cube = Primitives.Cube(1.0f);
		defer delete cube;
		let builder = scope MaterialBuilder("lit");
		let lit = builder..Shader("forward").Build();
		defer delete lit;
		var material = Ref<Material>(Guid());
		material.SetDirect(lit);

		let wall = scene.CreateEntity("wall");
		let casting = meshes.Add(wall);
		casting.Mesh.SetDirect(cube);
		casting.Materials.Add(material);
		let ghost = meshes.Add(scene.CreateEntity("ghost"));
		ghost.Mesh.SetDirect(cube);
		ghost.Materials.Add(material);
		ghost.CastShadows = false;
		let grass = sets.Add(scene.CreateEntity("grass"));
		grass.Mesh.SetDirect(cube);
		grass.Materials.Add(material);
		grass.CastShadows = false;
		scene.UpdateTransforms();

		let snapshot = scope ExtractedScene();
		RenderExtract.ExtractSceneInto(scene, snapshot);
		RenderExtract.ExtractInstancedMeshesInto(scene, snapshot);
		int casters = 0;
		int others = 0;
		for (int i < snapshot.Size)
		{
			let item = snapshot.Items[i];
			Test.Assert(item != null);
			if (item.CastShadows)
			{
				casters++;
				Test.Assert(item.EntityId == RenderExtract.PackEntity(wall));
			}
			else
			{
				others++;
			}
		}
		Test.Assert((casters == 1) && (others == 2));
	}

	[Test]
	public static void TheSwitchIsSavedWithTheScene()
	{
		let blob = scope MemoryStream();
		{
			let scene = scope Scene();
			scene.AddSystem<MeshComponentManager>().Add(scene.CreateEntity("ghost")).CastShadows = false;
			scene.AddSystem<InstancedMeshComponentManager>().Add(scene.CreateEntity("grass")).CastShadows = false;
			let writer = scope BinarySerializer(blob, .Write);
			SceneSerializer.SerializeScene(writer, scene);
			Test.Assert(writer.IsOk);
		}
		let loaded = scope Scene();
		let meshes = loaded.AddSystem<MeshComponentManager>();
		let sets = loaded.AddSystem<InstancedMeshComponentManager>();
		blob.Seek(0, .Begin);
		let reader = scope BinarySerializer(blob, .Read);
		SceneSerializer.SerializeScene(reader, loaded);
		Test.Assert(reader.IsOk);
		let mesh = meshes.Get(loaded.FindEntityByName("ghost"));
		let set = sets.Get(loaded.FindEntityByName("grass"));
		Test.Assert((mesh != null) && (set != null));
		Test.Assert(!mesh.CastShadows);
		Test.Assert(!set.CastShadows);
	}

	/// A version 5 mesh record loads through the manager and casts, consuming nothing past its
	/// fields.
	[Test]
	public static void AMeshRecordSavedBeforeTheSwitchReadsAsCasting()
	{
		let stream = scope MemoryStream();
		{
			let writer = scope BinarySerializer(stream, .Write);
			BeginVersionedPayload(writer, TypeIdOf("mesh"), 5);
			var mesh = Guid();
			SerializeValue(writer, "mesh", ref mesh);
			writer.Key("materials");
			uint32 count = 0;
			writer.BeginArray(ref count);
			writer.EndArray();
			var color = Color(1.0f, 1.0f, 1.0f, 1.0f);
			writer.Key("color");
			Sedulous.Core.Serialization.Serialize(writer, ref color);
			var visible = true;
			SerializeValue(writer, "visible", ref visible);
			var fade = 0.25f;
			SerializeValue(writer, "fade", ref fade);
			var lodBias = 0.0f;
			SerializeValue(writer, "lodBias", ref lodBias);
			int32 forceLod = -1;
			SerializeValue(writer, "forceLod", ref forceLod);
			EndVersionedPayload(writer);
			uint32 trailing = 77;
			SerializeValue(writer, "trailing", ref trailing);
			Test.Assert(writer.IsOk);
		}

		let scene = scope Scene();
		let meshes = scene.AddSystem<MeshComponentManager>();
		let entity = scene.CreateEntity("Wall");
		meshes.Add(entity);
		stream.Seek(0, .Begin);
		let reader = scope BinarySerializer(stream, .Read);
		meshes.ReadComponent(reader, entity);
		uint32 trailing = 0;
		SerializeValue(reader, "trailing", ref trailing);
		Test.Assert(reader.IsOk, "a version 5 record loads");
		let component = meshes.Get(entity);
		Test.Assert(component.CastShadows);
		Test.Assert(Near(component.Fade, 0.25f));
		Test.Assert(trailing == 77, "nothing past the version 5 fields was consumed");
	}

	/// A version 2 instanced set record loads through the manager and casts, consuming nothing
	/// past its fields.
	[Test]
	public static void AnInstancedSetRecordSavedBeforeTheSwitchReadsAsCasting()
	{
		let stream = scope MemoryStream();
		{
			let writer = scope BinarySerializer(stream, .Write);
			BeginVersionedPayload(writer, TypeIdOf("instanced_mesh"), 2);
			var mesh = Guid();
			SerializeValue(writer, "mesh", ref mesh);
			writer.Key("materials");
			uint32 count = 0;
			writer.BeginArray(ref count);
			writer.EndArray();
			let instances = scope List<Float4x4>() { Float4x4.Identity(), Float4x4.Translation(.(2, 0, 0)) };
			writer.Key("instances");
			SerializeList(writer, instances);
			var color = Color(1.0f, 1.0f, 1.0f, 1.0f);
			writer.Key("color");
			Sedulous.Core.Serialization.Serialize(writer, ref color);
			let tints = scope List<Color>();
			writer.Key("tints");
			SerializeList(writer, tints);
			var visible = true;
			SerializeValue(writer, "visible", ref visible);
			var policy = (uint8)PoseAssignment.Unison;
			SerializeValue(writer, "poseAssignment", ref policy);
			let poseIndices = scope List<uint32>();
			writer.Key("poseIndices");
			SerializeList(writer, poseIndices);
			let instanceClips = scope List<uint32>();
			writer.Key("instanceClips");
			SerializeList(writer, instanceClips);
			EndVersionedPayload(writer);
			uint32 trailing = 77;
			SerializeValue(writer, "trailing", ref trailing);
			Test.Assert(writer.IsOk);
		}

		let scene = scope Scene();
		let sets = scene.AddSystem<InstancedMeshComponentManager>();
		let entity = scene.CreateEntity("Grass");
		sets.Add(entity);
		stream.Seek(0, .Begin);
		let reader = scope BinarySerializer(stream, .Read);
		sets.ReadComponent(reader, entity);
		uint32 trailing = 0;
		SerializeValue(reader, "trailing", ref trailing);
		Test.Assert(reader.IsOk, "a version 2 record loads");
		let component = sets.Get(entity);
		Test.Assert(component.CastShadows);
		Test.Assert(component.Count == 2);
		Test.Assert(component.PoseAssignment == .Unison);
		Test.Assert(trailing == 77, "nothing past the version 2 fields was consumed");
	}
}
