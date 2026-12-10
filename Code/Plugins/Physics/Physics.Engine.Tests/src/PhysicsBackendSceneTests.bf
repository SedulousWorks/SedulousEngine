using System;
using Sedulous.Core;
using Sedulous.Engine.Physics;
using Sedulous.Physics;

namespace Sedulous.Engine.Physics.Tests;

/// A scene's world comes from the active backend.
class PhysicsBackendSceneTests
{
	/// A backend of its own id that runs Jolt's worlds, counting the worlds it makes.
	class CountingBackend : IPhysicsBackend
	{
		public int Made = 0;
		public StringView Id => "counting";
		public PhysicsFeatures Features => .();

		public IPhysicsWorld CreateWorld(PhysicsWorldSettings settings)
		{
			Made++;
			return new PhysicsWorld(settings);
		}
		public bool CookConvexHull(Span<Float3> points, float tolerance, CookedShape outShape) => false;
		public bool CookTriangleMesh(Span<Float3> positions, Span<uint32> indices, Span<uint32> slots, CookedShape outShape) => false;
	}

	[Test]
	public static void AScenesWorldComesFromTheActiveBackend()
	{
		JoltPhysics.Register(); // what a host's physics_jolt plugin registers
		Test.Assert(PhysicsScene.ActiveBackend() != null);
		let before = scope String(PhysicsBackends.Active.Id);
		let counting = new CountingBackend();
		PhysicsBackends.Register(counting);
		Test.Assert(PhysicsBackends.SetActive("counting"));
		{
			let play = scope PhysicsPlayScene();
			play.AddFloor();
			play.AddBox(3.0f);
			play.Start();
			Test.Assert(counting.Made == 1);
			Test.Assert(play.Physics.World != null);
			Test.Assert(play.Physics.World.BodyCount == 2);
		}
		Test.Assert(PhysicsBackends.SetActive(before));
		Test.Assert(PhysicsBackends.Unregister("counting"));
	}

	/// A backend that runs Jolt's worlds but claims none of the features only some backends have.
	class PlainBackend : IPhysicsBackend
	{
		public StringView Id => "plain";
		public PhysicsFeatures Features
		{
			get
			{
				var features = PhysicsFeatures();
				features.JointKinds = (uint32)1 << (uint32)JointKind.Fixed;
				return features;
			}
		}
		public IPhysicsWorld CreateWorld(PhysicsWorldSettings settings) => new PhysicsWorld(settings);
		public bool CookConvexHull(Span<Float3> points, float tolerance, CookedShape outShape) => false;
		public bool CookTriangleMesh(Span<Float3> positions, Span<uint32> indices, Span<uint32> slots, CookedShape outShape) => false;
	}

	/// What a backend lacks is said, left out or made without, never half made.
	[Test]
	public static void WhatABackendLacksIsSaidLeftOutOrMadeWithoutNeverHalfMade()
	{
		let none = scope PlainBackend().Features;
		var all = none;
		all.CharacterController = all.ContinuousCollision = all.Heightfields = all.Planes = true;
		all.JointKinds = PhysicsFeatures.AllJoints;
		var planeBody = RigidBodyComponent();
		planeBody.Shape = .Plane;
		var fast = RigidBodyComponent();
		fast.ContinuousCollision = true;
		var field = ColliderComponent();
		field.Shape = .Heightfield;
		var hinge = JointComponent();
		hinge.Kind = .Hinge;
		var fixedJoint = JointComponent();
		let text = scope String();
		PhysicsUnsupported.RigidBody("plain", none, &planeBody, text..Clear());
		Test.Assert(text == "The 'plain' physics backend has no plane shape: this body is left out.", text);
		PhysicsUnsupported.RigidBody("plain", none, &fast, text..Clear());
		Test.Assert(text == "The 'plain' physics backend has no continuous collision: this body runs without it.", text);
		PhysicsUnsupported.Collider("plain", none, &field, text..Clear());
		Test.Assert(text == "The 'plain' physics backend has no heightfield shape: this collider is left out.", text);
		PhysicsUnsupported.Joint("plain", none, &hinge, text..Clear());
		Test.Assert(text == "The 'plain' physics backend has no hinge joint: this joint is not made.", text);
		PhysicsUnsupported.Joint("plain", none, &fixedJoint, text..Clear());
		Test.Assert(text.IsEmpty);
		PhysicsUnsupported.Character("plain", none, text..Clear());
		Test.Assert(text == "The 'plain' physics backend has no character controller: this character is not made.", text);
		PhysicsUnsupported.RigidBody("all", all, &planeBody, text..Clear());
		PhysicsUnsupported.RigidBody("all", all, &fast, text);
		PhysicsUnsupported.Collider("all", all, &field, text);
		PhysicsUnsupported.Joint("all", all, &hinge, text);
		PhysicsUnsupported.Character("all", all, text);
		Test.Assert(text.IsEmpty, text);

		JoltPhysics.Register(); // what a host's physics_jolt plugin registers
		Test.Assert(PhysicsScene.ActiveBackend() != null);
		let before = scope String(PhysicsBackends.Active.Id);
		PhysicsBackends.Register(new PlainBackend());
		Test.Assert(PhysicsBackends.SetActive("plain"));
		{
			let play = scope PhysicsPlayScene();
			// A plane body: left out.
			let ground = play.Scene.CreateEntity("plane ground");
			let groundBody = play.Bodies.Add(ground);
			groundBody.Motion = .Static;
			groundBody.Layer = .Static;
			groundBody.Shape = .Plane;
			// A box body with a plane collider under it: the box alone.
			let crate = play.AddBox(3.0f, .Static);
			let flat = play.Scene.CreateEntity("flat");
			play.Scene.SetParent(flat, crate);
			play.Colliders.Add(flat).Shape = .Plane;
			// A fast body: made, without continuous collision.
			let bullet = play.AddBox(6.0f);
			play.Bodies.Get(bullet).ContinuousCollision = true;
			// A hinge to the world, and a fixed joint: the hinge not made.
			let door = play.AddBox(9.0f);
			play.Joints.Add(door).Kind = .Hinge;
			let post = play.AddBox(12.0f);
			play.Joints.Add(post).Kind = .Fixed;
			// A character: not made.
			let hero = play.Scene.CreateEntity("hero");
			play.Characters.Add(hero);
			play.Start();
			Test.Assert(!play.Joints.Get(door).Joint.IsValid, "not made at the start either");
			play.Step(2);

			Test.Assert(!play.Bodies.Get(ground).Body.IsValid);
			Test.Assert(play.Bodies.Get(crate).Body.IsValid);
			Test.Assert(!play.Physics.World.RayCast(.(20.0f, 20.0f, 0.0f), .(0.0f, -1.0f, 0.0f), 40.0f, ?), "no plane under the crate");
			Test.Assert(play.Bodies.Get(bullet).Body.IsValid);
			Test.Assert(!((PhysicsWorld)play.Physics.World).IsContinuous(play.Bodies.Get(bullet).Body));
			Test.Assert(!play.Joints.Get(door).Joint.IsValid);
			Test.Assert(play.Joints.Get(post).Joint.IsValid);
			let character = play.Characters.Get(hero);
			Test.Assert(!character.Character.IsValid);
			Test.Assert(!character.Grounded, "a script reads the failure value");
		}
		Test.Assert(PhysicsBackends.SetActive(before));
		Test.Assert(PhysicsBackends.Unregister("plain"));

		// Jolt has continuous collision: the same body asking for it gets it.
		{
			let play = scope PhysicsPlayScene();
			let bullet = play.AddBox(6.0f);
			play.Bodies.Get(bullet).ContinuousCollision = true;
			play.Start();
			play.Step(1);
			Test.Assert(((PhysicsWorld)play.Physics.World).IsContinuous(play.Bodies.Get(bullet).Body));
		}
	}
}
