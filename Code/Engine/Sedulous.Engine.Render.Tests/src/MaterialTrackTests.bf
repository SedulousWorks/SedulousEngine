using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Materials;
using Sedulous.PropertyAnimation;
using Sedulous.Scene;

namespace Sedulous.Engine.Render.Tests;

/// Property tracks on an entity's mesh material: the `material` source finds a property by the
/// name its material declares, writes it for that mesh alone, and clears it when the material's
/// own value comes back.
class MaterialTrackTests
{
	private static bool Near(float a, float b) => Math.Abs(a - b) < 1e-5f;

	private class Stage
	{
		public Scene Scene = new .("material-tracks") ~ delete _;
		public MeshComponentManager Meshes;
		public Material Material ~ delete _;
		public EntityHandle Entity;

		public this()
		{
			RenderPropertyTargets.Register();
			Meshes = Scene.AddSystem<MeshComponentManager>();
			let builder = scope MaterialBuilder("shield");
			Material = builder..Shader("forward")
				..Float("Roughness", 0.5f)
				..Float2("UvOffset", .(0.1f, 0.2f))
				..Color("BaseColor", .(1.0f, 1.0f, 1.0f, 1.0f))
				..ColorHdr("EmissiveColor", .(0.0f, 0.5f, 1.0f, 2.0f))
				..Texture("Albedo")
				.Build();
			Entity = Scene.CreateEntity("dome");
			Meshes.Add(Entity).SetMaterial(Material);
		}

		/// Binds a material track into `outTarget`.
		public void Bind(StringView target, StringView path, TrackValueKind kind, TrackTarget outTarget)
		{
			let track = scope PropertyTrack();
			track.Source.Set(MaterialTargetSource.cId);
			track.Target.Set(target);
			track.PropertyPath.Set(path);
			track.Kind = kind;
			TrackTargets.Resolve(Scene, track, outTarget);
		}

		public bool Overridden(StringView name, out Float4 value) => Meshes.Get(Entity).FindMaterialProperty(0, name, out value);
	}

	[Test]
	public static void AWriteSetsTheMeshsOwnValueAndTheMaterialsOwnClearsIt()
	{
		let stage = scope Stage();
		let roughness = scope TrackTarget();
		stage.Bind("0", "Roughness", .Float, roughness);
		Test.Assert(roughness.IsResolved);
		Test.Assert(Near(TrackTargets.Read(stage.Scene, roughness, stage.Entity).Scalar, 0.5f));

		Test.Assert(TrackTargets.Write(stage.Scene, roughness, stage.Entity, .FromFloat(0.25f)));
		Test.Assert(stage.Overridden("Roughness", let set));
		Test.Assert(Near(set.X, 0.25f));
		Test.Assert(Near(TrackTargets.Read(stage.Scene, roughness, stage.Entity).Scalar, 0.25f));

		// The shared material stays as authored.
		Test.Assert(stage.Material.FindUniformDefault("Roughness", ?, let own));
		Test.Assert(Near(own.X, 0.5f));

		// Its own value back (a restoring finish) leaves no override.
		Test.Assert(TrackTargets.Write(stage.Scene, roughness, stage.Entity, .FromFloat(0.5f)));
		Test.Assert(!stage.Overridden("Roughness", ?));
	}

	[Test]
	public static void APropertysKindComesFromItsDeclaration()
	{
		let stage = scope Stage();

		// A Float2 animates as a Float3 in X and Y.
		let offset = scope TrackTarget();
		stage.Bind("0", "UvOffset", .Float3, offset);
		let read = TrackTargets.Read(stage.Scene, offset, stage.Entity);
		Test.Assert(read.HasValue && (read.Kind == .Float3));
		Test.Assert(Near(read.Vector.X, 0.1f) && Near(read.Vector.Y, 0.2f));
		Test.Assert(TrackTargets.Write(stage.Scene, offset, stage.Entity, .FromFloat3(.(0.5f, 0.0f, 0.0f))));
		Test.Assert(stage.Overridden("UvOffset", let moved));
		Test.Assert(Near(moved.X, 0.5f));

		// An HDR colour animates as a colour, its intensity in alpha.
		let glow = scope TrackTarget();
		stage.Bind("0", "EmissiveColor", .Color, glow);
		Test.Assert(Near(TrackTargets.Read(stage.Scene, glow, stage.Entity).Color.A, 2.0f));

		// A value of another kind writes nothing.
		let wrong = scope TrackTarget();
		stage.Bind("0", "Roughness", .Color, wrong);
		Test.Assert(!TrackTargets.Write(stage.Scene, wrong, stage.Entity, .FromColor(.(1.0f, 0.0f, 0.0f, 1.0f))));
		Test.Assert(!stage.Overridden("Roughness", ?));
	}

	[Test]
	public static void WhatTheMaterialLacksReadsEmptyAndWritesNothing()
	{
		let stage = scope Stage();
		let bare = stage.Scene.CreateEntity("bare");
		let target = scope TrackTarget();

		stage.Bind("0", "Nothing", .Float, target);
		Test.Assert(!TrackTargets.Read(stage.Scene, target, stage.Entity).HasValue);
		Test.Assert(!TrackTargets.Write(stage.Scene, target, stage.Entity, .FromFloat(1.0f)));

		stage.Bind("0", "Albedo", .Float, target);
		Test.Assert(!TrackTargets.Read(stage.Scene, target, stage.Entity).HasValue, "a texture is not animated");
		stage.Bind("3", "Roughness", .Float, target);
		Test.Assert(!TrackTargets.Read(stage.Scene, target, stage.Entity).HasValue, "no such slot");

		stage.Bind("0", "Roughness", .Float, target);
		Test.Assert(!TrackTargets.Read(stage.Scene, target, bare).HasValue);
		Test.Assert(!TrackTargets.Write(stage.Scene, target, bare, .FromFloat(1.0f)));

		stage.Bind("first", "Roughness", .Float, target);
		Test.Assert(target.Status == .UnknownTarget);
		stage.Bind("0", "", .Float, target);
		Test.Assert(target.Status == .UnknownProperty);
	}

	[Test]
	public static void ATrackPlaysTheMaterialAlongItsKeys()
	{
		let stage = scope Stage();
		let track = scope PropertyTrack();
		track.Source.Set(MaterialTargetSource.cId);
		track.Target.Set("0");
		track.PropertyPath.Set("Roughness");
		track.Kind = .Float;
		track.Channels[0].AddKey(.(0.0f, 0.0f));
		track.Channels[0].AddKey(.(1.0f, 1.0f));
		let target = scope TrackTarget();
		TrackTargets.Resolve(stage.Scene, track, target);
		Test.Assert(target.IsResolved);

		Test.Assert(TrackTargets.Apply(stage.Scene, target, stage.Entity, track, 0.25f));
		Test.Assert(stage.Overridden("Roughness", let quarter));
		Test.Assert(Near(quarter.X, 0.25f));
	}

	[Test]
	public static void TheEditorsAreOfferedEachSlotsAnimatableProperties()
	{
		let stage = scope Stage();
		let source = PropertyTargetSources.Find(MaterialTargetSource.cId);
		Test.Assert(source != null);
		let targets = scope List<PropertyTargetInfo>();
		defer { ClearAndDeleteItems!(targets); }
		source.Targets(stage.Scene, stage.Entity, targets);
		Test.Assert((targets.Count == 1) && (targets[0].Name == "0"));

		int KindOf(StringView path)
		{
			for (let property in targets[0].Properties)
			{
				if (property.Path == path)
					return (int)property.Kind;
			}
			return -1;
		}
		Test.Assert(KindOf("Roughness") == (int)TrackValueKind.Float);
		Test.Assert(KindOf("UvOffset") == (int)TrackValueKind.Float3);
		Test.Assert(KindOf("BaseColor") == (int)TrackValueKind.Color);
		Test.Assert(KindOf("EmissiveColor") == (int)TrackValueKind.Color);
		Test.Assert(KindOf("Albedo") == -1, "a texture is not offered");
	}
}
