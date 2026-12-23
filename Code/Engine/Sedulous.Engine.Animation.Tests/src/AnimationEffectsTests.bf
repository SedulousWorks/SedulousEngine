using System;
using Sedulous.Animation;
using Sedulous.Content;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Serialization;
using Sedulous.Engine.Animation;
using Sedulous.Engine.Render;
using Sedulous.Resource;
using Sedulous.Scene;
using Sedulous.Scene.Resource;
using Sedulous.VFS;

namespace Sedulous.Engine.Animation.Tests;

/// Clip events that play effects as data: the event a clip passes spawns its prefab at the bone,
/// staying where it started or following the bone, through the animation subsystem.
class AnimationEffectsTests
{
	private static bool Near(float a, float b) => Math.Abs(a - b) < 1e-4f;

	/// A knight at 10 along X: an animator on its root playing a clip that slides the root bone 2
	/// along X and passes "Hit" at a tenth of a second; a hand bone 1 above it; the skinned body
	/// under the root. A content database holds the Spark prefab, transient for a tenth of a
	/// second, which the scene's spawn system loads.
	private class Stage
	{
		public NativeFileSystem Mount ~ delete _;
		public SerializerFactory Factory ~ delete _;
		public SerializableRegistry Serializables = new .() ~ delete _;
		public ContentDatabase Database ~ delete _;
		public PrefabFactory Prefabs = new .() ~ delete _;
		public ResourceManager Resources;
		public Guid Spark;
		public Skeleton Skeleton = new .(2);
		public AnimationClip Clip = new .("Attack", 1.0f, true) ~ delete _;
		public Scene Level = new .("effects");
		public AnimationSubsystem Subsystem = new .() ~ delete _;
		public EntityHandle Root;
		private String mFolder = new .() ~ delete _;

		public this(StringView folder)
		{
			mFolder.Set(folder);
			RemoveDirectoryRecursive(mFolder);
			CreateDirectory(mFolder);
			SceneResources.RegisterAll(Serializables);
			Mount = new NativeFileSystem(mFolder);
			Factory = new (stream, mode) => new BinarySerializerContext(stream, mode);
			Database = new ContentDatabase(Mount, Factory, "asset", Serializables);
			Spark = StoreSpark();
			Resources = new ResourceManager(Database);
			Resources.AddFactory(Prefabs);

			Skeleton.Bones[0].Index = 0;
			Skeleton.Bones[0].ParentIndex = -1;
			Skeleton.Bones[0].Name.Set("Root");
			Skeleton.Bones[1].Index = 1;
			Skeleton.Bones[1].ParentIndex = 0;
			Skeleton.Bones[1].Name.Set("Hand");
			Skeleton.Bones[1].LocalBindPose.Position = .(0, 1, 0);
			Skeleton.BuildNameMap();
			Skeleton.FindRootBones();
			Skeleton.BuildChildIndices();
			Skeleton.ComputeInverseBindPoses();
			Clip.GetOrCreatePositionTrack(0).AddKeyframe(0.0f, .(2, 0, 0));
			Clip.GetOrCreatePositionTrack(0).AddKeyframe(1.0f, .(2, 0, 0));
			Clip.AddEvent(0.1f, "Hit");

			Level.AddSystem<MeshComponentManager>();
			AnimationScene.AddAnimationSceneManagers(Level);
			PrefabSpawnScene.AddPrefabSpawnSceneManagers(Level);
			Level.GetSystem<PrefabSpawnSystem>().SetSource(Resources);
			Root = Level.CreateEntity("Knight");
			Level.SetLocalTransform(Root, .(.(10, 0, 0), .Identity, .(1, 1, 1)));
			let body = Level.CreateEntity("Body");
			Level.SetParent(body, Root);
			let animator = Level.GetSystem<SkeletalAnimationComponentManager>().Add(Root);
			animator.Skeleton.SetDirect(Skeleton);
			animator.Clip.SetDirect(Clip);
			animator.MeshEntities.Add(EntityRef(Level.GetEntityId(body)));
			Effects.Add(Root);
			Level.UpdateTransforms();
			Subsystem.OnSystemsReady(Level);
		}

		public ~this()
		{
			Subsystem.OnDestroying(Level);
			// The scene first: its animator borrows the skeleton and the clip, its spawns the
			// manager's prefabs; then the manager, before the database it read from.
			delete Level;
			delete Skeleton;
			delete Resources;
			RemoveDirectoryRecursive(mFolder);
		}

		public AnimationEffectsComponentManager Effects => Level.GetSystem<AnimationEffectsComponentManager>();

		/// Adds a row playing the Spark on the knight.
		public AnimationEffect Effect(StringView name, StringView bone, bool follow)
		{
			let effect = new AnimationEffect();
			effect.Event.Set(name);
			effect.Bone.Set(bone);
			effect.Follow = follow;
			effect.Prefab.SetId(Spark);
			effect.Prefab.Bind(Resources);
			Effects.Edit(Root).Effects.Add(effect);
			return effect;
		}

		/// Steps the scene and the subsystem until the clip's Hit spawned the Spark (or six frames
		/// passed); the Spark, or unassigned.
		public EntityHandle RunToTheHit()
		{
			var found = EntityHandle.Invalid;
			for (int i = 0; (i < 6) && !found.IsAssigned; i++)
			{
				Level.Update(1.0f / 30.0f);
				Subsystem.Update(0.0f);
				found = Level.FindEntityByName("Spark");
			}
			return found;
		}

		private Guid StoreSpark()
		{
			let author = scope Scene("author");
			let transients = author.AddSystem<TransientComponentManager>();
			let spark = author.CreateEntity("Spark");
			transients.Add(spark).Seconds = 0.1f;
			let instance = Database.RootGroup.CreateInstance("Spark", "Sedulous.Scene.Resource.PrefabDocument");
			Test.Assert(SceneStorage.SavePrefab(author, instance) case .Ok, "the prefab stored");
			return instance.Id;
		}
	}

	[Test]
	public static void AClipEventSpawnsItsPrefabAtTheBoneWhereItStays()
	{
		let stage = scope Stage("scratch_animation_effects_stay");
		stage.Effect("Hit", "Hand", false).Offset = .(0, 0, 1);

		let spark = stage.RunToTheHit();
		Test.Assert(stage.Level.IsValid(spark));
		Test.Assert(!stage.Level.GetParent(spark).IsAssigned);
		// The knight at 10, its root bone slid 2 along X, the hand 1 above: 12,1, and 1 along Z.
		let at = stage.Level.GetLocalTransform(spark).Position;
		Test.Assert(Near(at.X, 12.0f), scope $"{at.X}");
		Test.Assert(Near(at.Y, 1.0f), scope $"{at.Y}");
		Test.Assert(Near(at.Z, 1.0f), scope $"{at.Z}");
	}

	[Test]
	public static void AFollowingEffectRidesTheBoneAndItsPivotGoesAfterIt()
	{
		let stage = scope Stage("scratch_animation_effects_follow");
		stage.Effect("Hit", "Hand", true);

		let spark = stage.RunToTheHit();
		Test.Assert(stage.Level.IsValid(spark));
		let pivot = stage.Level.GetParent(spark);
		Test.Assert(stage.Level.IsValid(pivot));
		Test.Assert(stage.Level.GetParent(pivot) == stage.Root);
		Test.Assert(stage.Level.GetSystem<BoneAttachmentComponentManager>().Get(pivot).Bone == "Hand");
		Test.Assert(stage.Effects.PivotCount == 1);

		// The knight moves: the spark comes along.
		stage.Level.SetLocalTransform(stage.Root, .(.(20, 0, 0), .Identity, .(1, 1, 1)));
		stage.Level.Update(1.0f / 30.0f);
		Test.Assert(Near(stage.Level.GetWorldMatrix(spark).M[3][0], 22.0f));

		for (int i = 0; (i < 30) && (stage.Effects.PivotCount > 0); i++)
			stage.Level.Update(1.0f / 30.0f);
		Test.Assert(!stage.Level.IsValid(spark));
		Test.Assert(!stage.Level.IsValid(pivot));
		Test.Assert(stage.Effects.PivotCount == 0);
	}

	[Test]
	public static void OnlyItsEventSpawnsItAndAMissingBonePlaysItAtTheEntity()
	{
		{
			let other = scope Stage("scratch_animation_effects_other");
			other.Effect("Swing", "Hand", false);
			Test.Assert(!other.RunToTheHit().IsAssigned);
		}
		let missing = scope Stage("scratch_animation_effects_missing");
		missing.Effect("Hit", "Tail", false);
		let spark = missing.RunToTheHit();
		Test.Assert(missing.Level.IsValid(spark));
		Test.Assert(Near(missing.Level.GetLocalTransform(spark).Position.X, 10.0f));
	}
}
