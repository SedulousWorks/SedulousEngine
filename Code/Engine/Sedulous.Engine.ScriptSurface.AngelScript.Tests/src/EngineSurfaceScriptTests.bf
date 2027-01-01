using System;
using System.Collections;
using System.IO;
using Sedulous.Core;
using Sedulous.Scene;
using Sedulous.Script;
using AngelScript;
using Sedulous.Engine.Composition;
using Sedulous.Engine.Physics; // PhysicsScriptSurface

namespace Sedulous.Engine.Composition.AngelScript.Tests;

/// The whole runtime surface in AngelScript: it binds, and a script drives a real scene.
static class EngineSurfaceScriptTests
{
	/// A run of its own (a ApplicationRun is the real one).
	private class TestRun : Sedulous.Run.RunBase
	{
		public this() : base("test") {}
	}

	[Test]
	public static void TheRuntimeSurfaceBinds()
	{
		let s = scope ScriptSurface();
		EngineScriptSurface.Populate(s);
		let vm = scope AngelScriptRuntime();
		vm.Bind(s);

		// Whatever the language refused is written beside the listing, for reading.
		let report = scope String();
		for (let p in vm.Problems)
			report.AppendF("{}\n", p);
		let path = scope String();
		Path.GetAbsolutePath("../../build/engine-script-surface-angelscript.txt", Directory.GetCurrentDirectory(.. scope .()), path);
		File.WriteAllText(path, report).IgnoreError();
		Console.WriteLine("angelscript binding report: {} ({} problems)", path, vm.Problems.Count);

		// Every member the surface binds, the language binds: the lists cross as arrays.
		Test.Assert(vm.Problems.Count == 0, scope $"{vm.Problems.Count} members the language refused; see the report");

		// And what it bound, as a script spells it, beside the listing: the API a browser
		// or a completion shows.
		let api = scope List<ScriptApiType>();
		defer { ClearAndDeleteItems(api); }
		vm.DescribeBoundApi(api);
		let text = scope String();
		text.AppendF("angelscript bound api: {} types\n\n", api.Count);
		for (let t in api)
		{
			text.AppendF("{}{}{}\n", t.IsNamespace ? "namespace " : "", t.ScriptName.IsEmpty ? "<global>" : t.ScriptName, t.TypeFullName.IsEmpty ? "" : scope:: $" [{t.TypeFullName}]");
			for (let m in t.Members)
				text.AppendF("    {}\n", m.Signature);
			text.Append("\n");
		}
		let apiPath = scope String();
		Path.GetAbsolutePath("../../build/engine-script-api-angelscript.txt", Directory.GetCurrentDirectory(.. scope .()), apiPath);
		File.WriteAllText(apiPath, text).IgnoreError();
		// One bound type per surface type but one: the facades, the components, the values they
		// pass, the globals. 152 against EngineScriptSurfaceTests' 153.
		Test.Assert(api.Count == 152, scope $"{api.Count} bound types");
		// Spot checks of the spelling at the engine's scale.
		var scene = (ScriptApiType)null;
		for (let t in api)
			if (t.ScriptName == "Scene")
				scene = t;
		Test.Assert(scene != null);
		bool animation = false;
		bool physics = false;
		for (let m in scene.Members)
		{
			animation = animation || (m.Signature == "AnimationFacade@ Scene.Animation");
			physics = physics || (m.Signature == "PhysicsFacade@ Scene.Physics");
		}
		Test.Assert(animation, "the scene's system property");
		Test.Assert(!physics, "physics' is its plugin's");
		// The math a game script reaches for, beside Lerp: Min, Max and Clamp by value.
		let globals = scope String();
		for (let t in api)
			if (t.ScriptName.IsEmpty)
				for (let m in t.Members)
					globals.AppendF("{}\n", m.Signature);
		Test.Assert(globals.Contains("float Lerp(float a, float b, float t)"), globals);
		Test.Assert(globals.Contains("float Min(float a, float b)") && globals.Contains("float Max(float a, float b)"), globals);
		Test.Assert(globals.Contains("float Clamp(float x, float lo, float hi)"), globals);
	}

	/// A script calls Min, Max and Clamp on the engine surface and gets their answers. The
	/// surface also has an enum value named Clamp (TonemapOperator.Clamp, visible unqualified):
	/// the call still reaches the function, and the value is still there, qualified.
	[Test]
	public static void AScriptCallsMinMaxAndClamp()
	{
		let s = scope ScriptSurface();
		EngineScriptSurface.Populate(s);
		PhysicsScriptSurface.Populate(s); // the physics plugin's, as a host with it enabled has
		Sedulous.Physics.JoltPhysics.Register(); // and its backend
		let vm = scope AngelScriptRuntime();
		vm.Bind(s);

		let ok = vm.Compile("math", "math.as", """
			float run()
			{
				return Clamp(5.0f, 0.0f, 1.0f) + Min(2.0f, -3.0f) * 10.0f + Max(2.0f, -3.0f) * 100.0f;
			}
			int tonemap() { return int(TonemapOperator::Clamp); }
			""");
		for (let p in vm.Problems)
			Console.WriteLine("  {}", p);
		Test.Assert(ok, "compiled against the engine surface");

		var r = ScriptValue.Nil;
		Test.Assert(vm.Call("math", "float run()", default, ref r), "ran");
		Test.Assert(Math.Abs(r.AsFloat - (1.0f - 30.0f + 200.0f)) < 1e-4, scope $"got {r.AsFloat}");
		Test.Assert(vm.Call("math", "int tonemap()", default, ref r), "the enum value, qualified");
		Test.Assert(r.AsInt == 0, "TonemapOperator.Clamp is nought");
	}

	/// A number carried as text reads through ParseFloat: the whole text, spaces at either end
	/// aside; text that is not one gives nought, or what the script says to give.
	[Test]
	public static void AScriptReadsANumberFromText()
	{
		let s = scope ScriptSurface();
		EngineScriptSurface.Populate(s);
		PhysicsScriptSurface.Populate(s); // the physics plugin's, as a host with it enabled has
		Sedulous.Physics.JoltPhysics.Register(); // and its backend
		let vm = scope AngelScriptRuntime();
		vm.Bind(s);

		let ok = vm.Compile("text", "text.as", """
			float padded() { return ParseFloat("  2.5 "); }
			float bad() { return ParseFloat("gate"); }
			float otherwise() { return ParseFloat("gate", -1.0f); }
			float partly() { return ParseFloat("3.5m", -1.0f); }
			float exponent() { return ParseFloat("-1.5e2"); }
			""");
		for (let p in vm.Problems)
			Console.WriteLine("  {}", p);
		Test.Assert(ok, "compiled against the engine surface");

		var r = ScriptValue.Nil;
		Test.Assert(vm.Call("text", "float padded()", default, ref r) && (Math.Abs(r.AsFloat - 2.5f) < 1e-5f));
		Test.Assert(vm.Call("text", "float bad()", default, ref r) && (r.AsFloat == 0.0f));
		Test.Assert(vm.Call("text", "float otherwise()", default, ref r) && (r.AsFloat == -1.0f));
		Test.Assert(vm.Call("text", "float partly()", default, ref r) && (r.AsFloat == -1.0f), "the whole text, or nothing");
		Test.Assert(vm.Call("text", "float exponent()", default, ref r) && (Math.Abs(r.AsFloat + 150.0f) < 1e-3f));
	}

	/// FormatDate shows a Unix time as the local date by a pattern; UnixNow is the wall clock.
	[Test]
	public static void FormatDateFillsAPatternWithTheLocalDateAndTimeUnixNowIsTheWallClock()
	{
		let moment = 1795467854.0; // 2026-11-24, in every zone within a day of it
		let civil = CivilTimeOf((int64)moment + GetLocalTimeOffset((int64)moment));
		let expected = scope String()..AppendF("{}-{:D2}-{:D2} {:D2}:{:D2}:{:D2} at", civil.Year, civil.Month, civil.Day,
			civil.Hour, civil.Minute, civil.Second);
		Test.Assert(FormatDate(moment, "YYYY-MM-DD hh:mm:ss at") == expected, scope $"{FormatDate(moment, "YYYY-MM-DD hh:mm:ss at")}");
		Test.Assert(FormatDate(moment, "no tokens") == "no tokens");
		// Early January, its month and day one digit: padded.
		let january = 1767600000.0;
		let early = CivilTimeOf((int64)january + GetLocalTimeOffset((int64)january));
		let padded = scope String()..AppendF("{}-{:D2}-{:D2}", early.Year, early.Month, early.Day);
		Test.Assert(FormatDate(january, "YYYY-MM-DD") == padded);
		Test.Assert(early.Month < 10, "a one digit month");

		let s = scope ScriptSurface();
		EngineScriptSurface.Populate(s);
		PhysicsScriptSurface.Populate(s); // the physics plugin's, as a host with it enabled has
		Sedulous.Physics.JoltPhysics.Register(); // and its backend
		let vm = scope AngelScriptRuntime();
		vm.Bind(s);
		let ok = vm.Compile("date", "date.as", """
			string year() { return FormatDate(1795467854.0, "YYYY"); }
			double now() { return UnixNow(); }
			""");
		for (let p in vm.Problems)
			Console.WriteLine("  {}", p);
		Test.Assert(ok, "compiled against the engine surface");
		var r = ScriptValue.Nil;
		Test.Assert(vm.Call("date", "string year()", default, ref r));
		Test.Assert(r.AsString == scope String()..AppendF("{}", civil.Year));
		Test.Assert(vm.Call("date", "double now()", default, ref r) && (r.AsFloat > 1.7e9));
	}

	[Test]
	public static void AScriptDrivesAScene()
	{
		let s = scope ScriptSurface();
		EngineScriptSurface.Populate(s);
		PhysicsScriptSurface.Populate(s); // the physics plugin's, as a host with it enabled has
		Sedulous.Physics.JoltPhysics.Register(); // and its backend
		let vm = scope AngelScriptRuntime();
		vm.Bind(s);

		let ok = vm.Compile("game", "game.as", """
			float run(Scene@ scene)
			{
				Entity e = scene.CreateEntity("player");
				scene.SetLocalPosition(e, Float3(1, 2, 3));
				scene.SetLocalScale(e, Float3(2, 2, 2));
				scene.UpdateTransforms();
				Float3 p = scene.GetWorldPosition(e);
				Transform t = scene.GetLocalTransform(e);
				return p.Y + t.Scale.X + Length(Float3(3, 4, 0)) + float(scene.IsValid(e) ? 100 : 0);
			}
			// Two scenes: each entity resolves in its own, whatever the other is doing.
			int bodies(Scene@ a, Scene@ b)
			{
				Entity ea = a.CreateEntity("a");
				Entity eb = b.CreateEntity("b");
				b.SetLocalPosition(eb, Float3(0, 5, 0));
				b.UpdateTransforms();
				a.UpdateTransforms();
				// A list parameter is the script's own array, filled by the callee: no
				// bodies yet, so it stays empty, and the call itself is what is proven.
				array<Entity> hits;
				a.Physics.OverlapSphere(Float3(0, 0, 0), 5.0f, hits);
				return int(a.GetWorldPosition(ea).Y) * 10 + int(b.GetWorldPosition(eb).Y) + a.Physics.BodyCount + b.Physics.BodyCount + int(hits.length());
			}
			""");
		for (let p in vm.Problems)
			Console.WriteLine("  {}", p);
		Test.Assert(ok, "compiled against the engine surface");

		let scene = scope Scene();
		var arg = ScriptValue[1](.FromWeak(scene));
		var r = ScriptValue.Nil;
		Test.Assert(vm.Call("game", "float run(Scene@)", arg, ref r), "ran");
		for (let p in vm.Problems)
			Console.WriteLine("  {}", p);
		Test.Assert(Math.Abs(r.AsFloat - (2 + 2 + 5 + 100)) < 1e-4, scope $"got {r.AsFloat}");
		Test.Assert(scene.EntityCount == 1);

		let a = scope Scene("a");
		let b = scope Scene("b");
		a.AddSystem<Sedulous.Engine.Physics.PhysicsSceneSystem>();
		b.AddSystem<Sedulous.Engine.Physics.PhysicsSceneSystem>();
		var two = ScriptValue[2](.FromWeak(a), .FromWeak(b));
		Test.Assert(vm.Call("game", "int bodies(Scene@, Scene@)", two, ref r), "two scenes at once");
		for (let p in vm.Problems)
			Console.WriteLine("  {}", p);
		Test.Assert(r.AsInt == 5, scope $"got {r.AsInt}");
		Test.Assert((a.EntityCount == 1) && (b.EntityCount == 1));
	}

	/// A ray's hit names the struck body's physical material, readable from a script (a game
	/// sounds a step by it). With no bodies the ray misses and the material is nil.
	[Test]
	public static void AScriptReadsTheMaterialARayHit()
	{
		let s = scope ScriptSurface();
		EngineScriptSurface.Populate(s);
		PhysicsScriptSurface.Populate(s); // the physics plugin's, as a host with it enabled has
		Sedulous.Physics.JoltPhysics.Register(); // and its backend
		let vm = scope AngelScriptRuntime();
		vm.Bind(s);

		let ok = vm.Compile("game", "game.as", """
			bool underfoot(Scene@ scene)
			{
				PhysicsHit hit = scene.Physics.RayCast(Float3(0, 5, 0), Float3(0, -1, 0), 20.0f);
				return !hit.Hit && (hit.Material == Guid());
			}
			""");
		for (let p in vm.Problems)
			Console.WriteLine("  {}", p);
		Test.Assert(ok, "compiled against the engine surface");

		let scene = scope Scene("ray");
		defer Sedulous.Script.SceneFacades.Release(scene);
		scene.AddSystem<Sedulous.Engine.Physics.PhysicsSceneSystem>();
		var arg = ScriptValue[1](.FromWeak(scene));
		var r = ScriptValue.Nil;
		Test.Assert(vm.Call("game", "bool underfoot(Scene@)", arg, ref r), "ran");
		for (let p in vm.Problems)
			Console.WriteLine("  {}", p);
		Test.Assert(r.AsBool, "a miss reads a nil material");
	}

	/// scene.Render.LightAt reads how lit a place is, with and without a group mask: a lamp with
	/// no range falloff delivers its whole intensity anywhere.
	[Test]
	public static void AScriptReadsHowLitAPlaceIs()
	{
		let s = scope ScriptSurface();
		EngineScriptSurface.Populate(s);
		PhysicsScriptSurface.Populate(s); // the physics plugin's, as a host with it enabled has
		Sedulous.Physics.JoltPhysics.Register(); // and its backend
		let vm = scope AngelScriptRuntime();
		vm.Bind(s);

		let ok = vm.Compile("game", "game.as", """
			bool meter(Scene@ scene)
			{
				Float3 lit = scene.Render.LightAt(Float3(0.0f, 0.0f, 0.0f));
				Float3 masked = scene.Render.LightAt(Float3(0.0f, 0.0f, 0.0f), 1);
				return (lit.X > 3.99f) && (lit.X < 4.01f) && (masked.Y > 3.99f);
			}
			""");
		for (let p in vm.Problems)
			Console.WriteLine("  {}", p);
		Test.Assert(ok, "compiled against the engine surface");

		let scene = scope Scene();
		let lights = scene.AddSystem<Sedulous.Engine.Render.LightComponentManager>();
		let lampEntity = scene.CreateEntity("lamp");
		scene.SetLocalPosition(lampEntity, .(0.0f, 2.0f, 0.0f));
		let lamp = lights.Add(lampEntity);
		lamp.Type = .Point;
		lamp.Intensity = 4.0f;
		lamp.Range = 0.0f; // no falloff: the full 4 arrives anywhere
		scene.UpdateTransforms();

		var arg = ScriptValue[1](.FromWeak(scene));
		var r = ScriptValue.Nil;
		Test.Assert(vm.Call("game", "bool meter(Scene@)", arg, ref r), "ran");
		for (let p in vm.Problems)
			Console.WriteLine("  {}", p);
		Test.Assert(r.AsBool, "the lamp's light reached the script");
	}

	/// scene.Render.ViewRay and Pick find the entity drawn under a point: with no frame drawn the
	/// camera's own aspect stands in, a point off the cube picks nothing, and a hidden mesh is not
	/// under the pointer. The script marks what it picked, so the test sees which entity it was.
	[Test]
	public static void AScriptFindsTheEntityDrawnUnderAPoint()
	{
		let s = scope ScriptSurface();
		EngineScriptSurface.Populate(s);
		PhysicsScriptSurface.Populate(s); // the physics plugin's, as a host with it enabled has
		Sedulous.Physics.JoltPhysics.Register(); // and its backend
		let vm = scope AngelScriptRuntime();
		vm.Bind(s);

		let ok = vm.Compile("game", "game.as", """
			bool point(Scene@ scene)
			{
				Ray ray = scene.Render.ViewRay(Float2(0.5f, 0.5f));
				Float3 face = ray.PointAt(3.9f);
				SurfaceHit hit = scene.Render.Pick(Float2(0.5f, 0.5f));
				SurfaceHit past = scene.Render.Pick(Float2(0.0f, 0.0f));
				if (!hit.Hit || past.Hit || (face.Z < 0.99f) || (face.Z > 1.01f))
					return false;
				if ((hit.Distance < 3.89f) || (hit.Distance > 3.91f) || (hit.Normal.Z < 0.99f))
					return false;
				return scene.Render.SetMaterialFloat(hit.Entity, 0, "Roughness", 0.5f);
			}
			bool hidden(Scene@ scene)
			{
				return !scene.Render.Pick(Float2(0.5f, 0.5f)).Hit;
			}
			""");
		for (let p in vm.Problems)
			Console.WriteLine("  {}", p);
		Test.Assert(ok, "compiled against the engine surface");

		// The camera at (0, 0, 5) looking down -z, a 90 degree view; a 2 m cube at the origin, its
		// near face at z = 1, four from the eye and 3.9 from the near plane.
		let scene = scope Scene("point");
		defer Sedulous.Script.SceneFacades.Release(scene);
		let cameras = scene.AddSystem<Sedulous.Engine.Render.CameraComponentManager>();
		let eye = scene.CreateEntity("eye");
		scene.SetLocalPosition(eye, .(0.0f, 0.0f, 5.0f));
		let camera = cameras.Add(eye);
		camera.Aspect = 1.0f;
		camera.FovYRadians = Math.PI_f * 0.5f;
		let meshes = scene.AddSystem<Sedulous.Engine.Render.MeshComponentManager>();
		let cube = Sedulous.Geometry.Primitives.Cube(2.0f);
		defer delete cube;
		let target = scene.CreateEntity("box");
		meshes.Add(target).Mesh.SetDirect(cube);
		scene.UpdateTransforms();

		var arg = ScriptValue[1](.FromWeak(scene));
		var r = ScriptValue.Nil;
		Test.Assert(vm.Call("game", "bool point(Scene@)", arg, ref r), "ran");
		for (let p in vm.Problems)
			Console.WriteLine("  {}", p);
		Test.Assert(r.AsBool, "the ray and the pick answered as they should");
		Test.Assert(meshes.Get(target).MaterialOverrides.Count == 1, "the pick named the box");

		meshes.Get(target).Visible = false;
		Test.Assert(vm.Call("game", "bool hidden(Scene@)", arg, ref r), "ran");
		Test.Assert(r.AsBool, "a hidden mesh is not under the pointer");
	}

	/// A script tunes the scene's environment and post processing live through scene.Render:
	/// it reads the values in effect, changes them and hands them back. The scene's own values
	/// take the edit, or its profile's while it uses one; the references (the profile) keep
	/// their binding through the round trip.
	[Test]
	public static void AScriptTunesTheScenesEnvironmentAndPostProcessing()
	{
		let s = scope ScriptSurface();
		EngineScriptSurface.Populate(s);
		PhysicsScriptSurface.Populate(s); // the physics plugin's, as a host with it enabled has
		Sedulous.Physics.JoltPhysics.Register(); // and its backend
		let vm = scope AngelScriptRuntime();
		vm.Bind(s);

		let ok = vm.Compile("game", "game.as", """
			void tune(Scene@ scene, float ambient)
			{
				EnvironmentSettings env = scene.Render.GetEnvironment();
				env.AmbientIntensity = ambient;
				scene.Render.SetEnvironment(env);
				PostProcessSettings post = scene.Render.GetPostProcess();
				post.ExposureEV = 1.5f;
				scene.Render.SetPostProcess(post);
			}
			void fresh(Scene@ scene)
			{
				EnvironmentSettings made;
				made.AmbientIntensity = 0.5f;
				scene.Render.SetEnvironment(made);
			}
			""");
		for (let p in vm.Problems)
			Console.WriteLine("  {}", p);
		Test.Assert(ok, "compiled against the engine surface");

		let scene = scope Scene();
		let environment = scene.AddSystem<Sedulous.Engine.Render.EnvironmentSystem>();
		let postProcess = scene.AddSystem<Sedulous.Engine.Render.PostProcessSystem>();
		let profile = scope Sedulous.Engine.Render.EnvironmentProfile();
		environment.Environment.Profile.SetDirect(profile);

		var args = ScriptValue[2](.FromWeak(scene), .FromFloat(0.75f));
		var r = ScriptValue.Nil;
		Test.Assert(vm.Call("game", "void tune(Scene@, float)", args, ref r), "ran");
		Test.Assert(Math.Abs(environment.Environment.AmbientIntensity - 0.75f) < 1e-5f, "the scene's own values");
		Test.Assert(Math.Abs(postProcess.Post.ExposureEV - 1.5f) < 1e-5f);
		Test.Assert(environment.Environment.Profile.Get == profile, "the reference kept its binding");
		// A value the script made itself carries no binding at all: setting it changes the
		// values, and the scene's references stay bound.
		var sceneArg = ScriptValue[1](.FromWeak(scene));
		Test.Assert(vm.Call("game", "void fresh(Scene@)", sceneArg, ref r), "ran");
		Test.Assert(Math.Abs(environment.Environment.AmbientIntensity - 0.5f) < 1e-5f);
		Test.Assert(environment.Environment.Profile.Get == profile, "a made value does not unbind the profile");
		environment.Environment.AmbientIntensity = 0.75f;

		// Using its profile, the scene's values in effect are the profile's: the edit goes there.
		environment.Environment.Source = .Profile;
		args[1] = .FromFloat(0.25f);
		Test.Assert(vm.Call("game", "void tune(Scene@, float)", args, ref r), "ran");
		Test.Assert(Math.Abs(profile.Values.AmbientIntensity - 0.25f) < 1e-5f, "the profile took it");
		Test.Assert(Math.Abs(environment.Environment.AmbientIntensity - 0.75f) < 1e-5f, "the scene's own stayed");
	}

	/// scene.Render sets and clears a mesh's own material properties: the component keeps
	/// them, each change bumping its version so the renderer applies them again. Roughness set
	/// then set again is one entry with the later value; the tint set and cleared leaves none; a
	/// second clear and a negative slot change nothing.
	[Test]
	public static void AScriptSetsAndClearsAMeshsOwnMaterialProperties()
	{
		let s = scope ScriptSurface();
		EngineScriptSurface.Populate(s);
		PhysicsScriptSurface.Populate(s); // the physics plugin's, as a host with it enabled has
		Sedulous.Physics.JoltPhysics.Register(); // and its backend
		let vm = scope AngelScriptRuntime();
		vm.Bind(s);

		let ok = vm.Compile("game", "game.as", """
			bool tint(Scene@ scene, const Entity &in self)
			{
				bool a = scene.Render.SetMaterialFloat(self, 0, "Roughness", 0.5f);
				bool b = scene.Render.SetMaterialFloat(self, 0, "Roughness", 0.25f);
				bool c = scene.Render.SetMaterialFloat4(self, 1, "EmissiveColor", Float4(0.3f, 0.4f, 0.5f, 2.0f));
				scene.Render.SetMaterialFloat4(self, 0, "BaseColor", Float4(1.0f, 0.0f, 0.0f, 1.0f));
				bool d = scene.Render.ClearMaterialProperty(self, 0, "BaseColor");
				bool e = scene.Render.ClearMaterialProperty(self, 0, "BaseColor");
				bool f = scene.Render.SetMaterialFloat(self, -1, "Roughness", 1.0f);
				return a && b && c && d && !e && !f;
			}
			""");
		for (let p in vm.Problems)
			Console.WriteLine("  {}", p);
		Test.Assert(ok, "compiled against the engine surface");

		let scene = scope Scene("tint");
		defer Sedulous.Script.SceneFacades.Release(scene);
		let meshes = scene.AddSystem<Sedulous.Engine.Render.MeshComponentManager>();
		let entity = scene.CreateEntity("tinted");
		meshes.Add(entity);

		var args = ScriptValue[2](.FromWeak(scene), .FromEntity(entity, scene));
		var r = ScriptValue.Nil;
		Test.Assert(vm.Call("game", "bool tint(Scene@, const Entity &in)", args, ref r), "ran");
		for (let p in vm.Problems)
			Console.WriteLine("  {}", p);
		Test.Assert(r.AsBool, "each call answered as it should");

		let mesh = meshes.Get(entity);
		let overrides = mesh.MaterialOverrides;
		Test.Assert(overrides.Count == 2);
		Test.Assert((overrides[0].Name == "Roughness") && (overrides[0].Slot == 0)
			&& (overrides[0].Size == sizeof(float)) && (overrides[0].Value.X == 0.25f));
		Test.Assert((overrides[1].Name == "EmissiveColor") && (overrides[1].Slot == 1)
			&& (overrides[1].Size == sizeof(Float4)) && (overrides[1].Value.W == 2.0f));
		Test.Assert(mesh.MaterialOverrideVersion == 5, "one bump for each of the five changes");
	}

	/// A character controller through scene.Physics: the verbs write the intent the physics
	/// step consumes, and an entity with no character is a no-op rather than a fault.
	[Test]
	public static void AScriptSteersACharacterThroughThePhysicsFacade()
	{
		let s = scope ScriptSurface();
		EngineScriptSurface.Populate(s);
		PhysicsScriptSurface.Populate(s); // the physics plugin's, as a host with it enabled has
		Sedulous.Physics.JoltPhysics.Register(); // and its backend
		let vm = scope AngelScriptRuntime();
		vm.Bind(s);

		let ok = vm.Compile("game", "game.as", """
			bool drive(Scene@ scene, const Entity &in rider, const Entity &in bystander)
			{
				scene.Physics.MoveCharacter(rider, 3.0f, -4.0f);
				scene.Physics.JumpCharacter(rider, 5.5f);
				scene.Physics.SetCharacterPosition(rider, Float3(1, 2, 3));
				// No character on the bystander: every verb quietly does nothing.
				scene.Physics.MoveCharacter(bystander, 9.0f, 9.0f);
				return scene.Physics.IsCharacterGrounded(rider) || scene.Physics.IsCharacterGrounded(bystander);
			}
			""");
		for (let p in vm.Problems)
			Console.WriteLine("  {}", p);
		Test.Assert(ok, "compiled against the engine surface");

		let scene = scope Scene("chars");
		defer Sedulous.Script.SceneFacades.Release(scene);
		scene.AddSystem<Sedulous.Engine.Physics.PhysicsSceneSystem>();
		let characters = scene.AddSystem<Sedulous.Engine.Physics.CharacterComponentManager>();
		let rider = scene.CreateEntity("rider");
		let bystander = scene.CreateEntity("bystander");
		characters.Add(rider);

		var args = ScriptValue[3](.FromWeak(scene), .FromEntity(rider, scene), .FromEntity(bystander, scene));
		var r = ScriptValue.Nil;
		Test.Assert(vm.Call("game", "bool drive(Scene@, const Entity &in, const Entity &in)", args, ref r), "ran");
		for (let p in vm.Problems)
			Console.WriteLine("  {}", p);
		Test.Assert(!r.AsBool, "never stepped, so nothing is grounded");

		let character = characters.Get(rider);
		Test.Assert((character.MoveVelocity.X == 3.0f) && (character.MoveVelocity.Y == 0.0f) && (character.MoveVelocity.Z == -4.0f));
		Test.Assert(character.JumpSpeed == 5.5f);
		Test.Assert(character.TeleportPending && (character.TeleportTo.X == 1.0f) && (character.TeleportTo.Z == 3.0f));
		Test.Assert(!characters.Has(bystander), "a verb never adds a character");
	}

	/// The same character through its component: a script takes it from an entity, sets a
	/// field and calls its verbs, and the component the engine holds is the one it changed. An
	/// entity with no character refuses rather than reading anything.
	[Test]
	public static void AScriptDrivesACharacterThroughItsComponent()
	{
		let s = scope ScriptSurface();
		EngineScriptSurface.Populate(s);
		PhysicsScriptSurface.Populate(s); // the physics plugin's, as a host with it enabled has
		Sedulous.Physics.JoltPhysics.Register(); // and its backend
		let vm = scope AngelScriptRuntime();
		vm.Bind(s);

		let ok = vm.Compile("game", "game.as", """
			float drive(const Entity &in rider)
			{
				CharacterComponent@ character = CharacterComponent::of(rider);
				character.StepUp = 0.6f;
				character.Move(3.0f, -4.0f);
				character.Jump(5.5f);
				return character.StepUp;
			}
			float probe(const Entity &in bystander)
			{
				return CharacterComponent::of(bystander).StepUp;
			}
			""");
		for (let p in vm.Problems)
			Console.WriteLine("  {}", p);
		Test.Assert(ok, "compiled against the engine surface");

		let scene = scope Scene("chars");
		defer Sedulous.Script.SceneFacades.Release(scene);
		scene.AddSystem<Sedulous.Engine.Physics.PhysicsSceneSystem>();
		let characters = scene.AddSystem<Sedulous.Engine.Physics.CharacterComponentManager>();
		let rider = scene.CreateEntity("rider");
		let bystander = scene.CreateEntity("bystander");
		characters.Add(rider);

		var args = ScriptValue[1](.FromEntity(rider, scene));
		var r = ScriptValue.Nil;
		Test.Assert(vm.Call("game", "float drive(const Entity &in)", args, ref r), "ran");
		for (let p in vm.Problems)
			Console.WriteLine("  {}", p);
		Test.Assert(Math.Abs(r.AsFloat - 0.6f) < 1e-5, scope $"read back {r.AsFloat}");
		let character = characters.Get(rider);
		Test.Assert(Math.Abs(character.StepUp - 0.6f) < 1e-5, "the field write reached the component");
		Test.Assert((character.MoveVelocity.X == 3.0f) && (character.MoveVelocity.Z == -4.0f));
		Test.Assert(character.JumpSpeed == 5.5f);

		var missing = ScriptValue[1](.FromEntity(bystander, scene));
		Test.Assert(!vm.Call("game", "float probe(const Entity &in)", missing, ref r), "no character: refused");
		Test.Assert(!characters.Has(bystander), "reading never adds a character");
	}

	/// A behaviour sets its member's clip and its crowd's pose policy through their components.
	[Test]
	public static void AScriptSetsAMembersClipAndItsCrowdsPosePolicy()
	{
		let s = scope ScriptSurface();
		EngineScriptSurface.Populate(s);
		PhysicsScriptSurface.Populate(s); // the physics plugin's, as a host with it enabled has
		Sedulous.Physics.JoltPhysics.Register(); // and its backend
		let vm = scope AngelScriptRuntime();
		vm.Bind(s);
		let ok = vm.Compile("game", "game.as", """
			void dance(const Entity &in self)
			{
				InstanceMemberComponent::of(self).Clip = 3;
				InstancedMeshComponent::of(self).PoseAssignment = PoseAssignment::Unison;
			}
			""");
		for (let p in vm.Problems)
			Console.WriteLine("  {}", p);
		Test.Assert(ok, "compiled against the engine surface");

		let scene = scope Scene("crowd");
		defer Sedulous.Script.SceneFacades.Release(scene);
		let sets = scene.AddSystem<Sedulous.Engine.Render.InstancedMeshComponentManager>();
		let members = scene.AddSystem<Sedulous.Engine.Render.InstanceMemberComponentManager>();
		let e = scene.CreateEntity("e");
		sets.Add(e);
		members.Add(e).Clip = 0;
		var args = ScriptValue[1](.FromEntity(e, scene));
		var r = ScriptValue.Nil;
		Test.Assert(vm.Call("game", "void dance(const Entity &in)", args, ref r), "ran");
		Test.Assert(members.Get(e).Clip == 3);
		Test.Assert(sets.Get(e).PoseAssignment == .Unison);
	}

	/// A struct-valued property through a component handle (a light's colour) reads as a copy: a
	/// whole value assigned, a copy changed and written back, and one light's assigned from
	/// another's all reach the components, while a copy taken out stays apart from the light; a
	/// field written through a read of it is refused.
	[Test]
	public static void AStructPropertyWrittenThroughAHandleReachesTheComponent()
	{
		let s = scope ScriptSurface();
		EngineScriptSurface.Populate(s);
		PhysicsScriptSurface.Populate(s); // the physics plugin's, as a host with it enabled has
		Sedulous.Physics.JoltPhysics.Register(); // and its backend
		let vm = scope AngelScriptRuntime();
		vm.Bind(s);
		let ok = vm.Compile("game", "game.as", """
			bool tint(const Entity &in self, const Entity &in other)
			{
				LightComponent@ light = LightComponent::of(self);
				Color saved = light.Color;
				light.Color = Color(0.25f, 0.5f, 0.75f, 1.0f);
				Color changed = light.Color;
				changed.R = 0.9f;
				light.Color = changed;
				LightComponent::of(other).Color = light.Color;
				return saved.R == 1.0f;
			}
			""");
		for (let p in vm.Problems)
			Console.WriteLine("  {}", p);
		Test.Assert(ok, "compiled against the engine surface");

		let scene = scope Scene("lit");
		defer Sedulous.Script.SceneFacades.Release(scene);
		let lights = scene.AddSystem<Sedulous.Engine.Render.LightComponentManager>();
		let e = scene.CreateEntity("lamp");
		let other = scene.CreateEntity("other");
		lights.Add(e).Color = .(1.0f, 1.0f, 1.0f, 1.0f);
		lights.Add(other).Color = .(0.0f, 0.0f, 0.0f, 1.0f);
		var args = ScriptValue[2](.FromEntity(e, scene), .FromEntity(other, scene));
		var r = ScriptValue.Nil;
		Test.Assert(vm.Call("game", "bool tint(const Entity &in, const Entity &in)", args, ref r), "ran");
		Test.Assert(r.AsBool, "the copy kept the authored colour");
		let color = lights.Get(e).Color;
		Test.Assert((color.R == 0.9f) && (color.G == 0.5f) && (color.B == 0.75f), "the whole value, then the field, reached the component");
		let copied = lights.Get(other).Color;
		Test.Assert((copied.R == 0.9f) && (copied.G == 0.5f) && (copied.B == 0.75f), "one light's from another's");

		ClearAndDeleteItems!(vm.Problems);
		Test.Assert(!vm.Compile("field", "field.as", "void f(const Entity &in self) { LightComponent::of(self).Color.R = 0.5f; }\n"),
			"a field of the copy is refused");
		ClearAndDeleteItems!(vm.Problems);
	}

	/// `X::of(entity)` is a handle, null when the entity has no such component, so `is null`
	/// is the test; a handle kept after its component has gone answers IsValid false and fails
	/// any other use with the one gone-object error, never a write through nothing.
	[Test]
	public static void OfIsNullWithoutTheComponentAndAGoneOneIsAnError()
	{
		let s = scope ScriptSurface();
		EngineScriptSurface.Populate(s);
		PhysicsScriptSurface.Populate(s); // the physics plugin's, as a host with it enabled has
		Sedulous.Physics.JoltPhysics.Register(); // and its backend
		let vm = scope AngelScriptRuntime();
		vm.Bind(s);
		let ok = vm.Compile("game", "game.as", """
			InstanceMemberComponent@ held;
			bool missing(const Entity &in e) { return InstanceMemberComponent::of(e) is null; }
			int clip(const Entity &in e)
			{
				InstanceMemberComponent@ m = InstanceMemberComponent::of(e);
				return (m is null) ? -1 : int(m.Clip);
			}
			void take(const Entity &in e) { @held = InstanceMemberComponent::of(e); }
			int heldClip() { return int(held.Clip); }
			void setHeld() { held.Clip = 9; }
			bool heldValid() { return held.IsValid; }
			""");
		for (let p in vm.Problems)
			Console.WriteLine("  {}", p);
		Test.Assert(ok, "compiled against the engine surface");

		let scene = scope Scene("of");
		defer Sedulous.Script.SceneFacades.Release(scene);
		let members = scene.AddSystem<Sedulous.Engine.Render.InstanceMemberComponentManager>();
		let bare = scene.CreateEntity("bare");
		let member = scene.CreateEntity("member");
		members.Add(member).Clip = 5;
		var bareArgs = ScriptValue[1](.FromEntity(bare, scene));
		var memberArgs = ScriptValue[1](.FromEntity(member, scene));
		var r = ScriptValue.Nil;

		Test.Assert(vm.Call("game", "bool missing(const Entity &in)", bareArgs, ref r) && r.AsBool, "null without the component");
		Test.Assert(vm.Call("game", "bool missing(const Entity &in)", memberArgs, ref r) && !r.AsBool, "a handle with it");
		Test.Assert(vm.Call("game", "int clip(const Entity &in)", bareArgs, ref r) && (r.AsInt == -1));
		Test.Assert(vm.Call("game", "int clip(const Entity &in)", memberArgs, ref r) && (r.AsInt == 5));

		// Kept, then the component goes: reading or writing through the handle is an error.
		Test.Assert(vm.Call("game", "void take(const Entity &in)", memberArgs, ref r));
		Test.Assert(vm.Call("game", "int heldClip()", default, ref r) && (r.AsInt == 5), "the kept handle reads");
		Test.Assert(vm.Call("game", "bool heldValid()", default, ref r) && r.AsBool, "and is valid");
		members.Remove(member);
		// IsValid answers; every other use is the one error every backend says.
		Test.Assert(vm.Call("game", "bool heldValid()", default, ref r) && !r.AsBool, "gone: not valid, and no error");
		ClearAndDeleteItems!(vm.Problems);
		Test.Assert(!vm.Call("game", "int heldClip()", default, ref r), "gone: the read fails");
		Test.Assert(!vm.Problems.IsEmpty && vm.Problems.Back.Contains(ScriptErrors.ObjectGone), "saying the object is gone");
		Test.Assert(!vm.Call("game", "void setHeld()", default, ref r), "gone: the write fails");
		Test.Assert(!members.Has(member), "and adds nothing");
		// A handle still held when the module goes is released with it (ASan checks).
	}

	/// Handles kept past their scene, as a Game member is across a level load that destroys
	/// it: the entity, the scene, its facade and a component of it read as gone (invalid, empty,
	/// null), and their calls do nothing, with no error, rather than reach the freed scene. A
	/// component gone from a live entity is still the script's error (above); a gone scene is not.
	[Test]
	public static void HandlesKeptPastTheirSceneReadGoneAndDoNothing()
	{
		let s = scope ScriptSurface();
		EngineScriptSurface.Populate(s);
		PhysicsScriptSurface.Populate(s); // the physics plugin's, as a host with it enabled has
		Sedulous.Physics.JoltPhysics.Register(); // and its backend
		let vm = scope AngelScriptRuntime();
		vm.Bind(s);
		let ok = vm.Compile("game", "game.as", """
			Entity kept;
			Scene@ keptScene;
			PhysicsFacade@ keptPhysics;
			InstanceMemberComponent@ keptMember;
			void keep(Scene@ scene, const Entity &in e)
			{
				kept = e;
				@keptScene = scene;
				@keptPhysics = scene.Physics;
				@keptMember = InstanceMemberComponent::of(e);
			}
			bool entityValid() { return kept.IsValid(); }
			string entityName() { return kept.GetName(); }
			void rename() { kept.SetName("ghost"); }
			string sceneName() { return keptScene.Name; }
			int sceneCount() { return int(keptScene.EntityCount); }
			bool sceneFinds() { return keptScene.FindEntityByName("player").IsValid(); }
			bool physicsNull() { return keptScene.Physics is null; }
			int bodies() { return int(keptPhysics.BodyCount); }
			bool memberValid() { return keptMember.IsValid; }
			int memberClip() { return int(keptMember.Clip); }
			void setMemberClip() { keptMember.Clip = 9; }
			""");
		for (let p in vm.Problems)
			Console.WriteLine("  {}", p);
		Test.Assert(ok, "compiled against the engine surface");

		let level = new Scene("level");
		let members = level.AddSystem<Sedulous.Engine.Render.InstanceMemberComponentManager>();
		let player = level.CreateEntity("player");
		members.Add(player).Clip = 5;
		var args = ScriptValue[2](.FromWeak(level), .FromEntity(player, level));
		var r = ScriptValue.Nil;
		Test.Assert(vm.Call("game", "void keep(Scene@, const Entity &in)", args, ref r), "kept");

		// While the scene lives, every handle reads it.
		Test.Assert(vm.Call("game", "bool entityValid()", default, ref r) && r.AsBool);
		Test.Assert(vm.Call("game", "string entityName()", default, ref r) && (r.AsString == "player"));
		Test.Assert(vm.Call("game", "string sceneName()", default, ref r) && (r.AsString == "level"));
		Test.Assert(vm.Call("game", "int sceneCount()", default, ref r) && (r.AsInt == 1));
		Test.Assert(vm.Call("game", "bool physicsNull()", default, ref r) && !r.AsBool, "the scene's facade");
		Test.Assert(vm.Call("game", "bool memberValid()", default, ref r) && r.AsBool);
		Test.Assert(vm.Call("game", "int memberClip()", default, ref r) && (r.AsInt == 5));

		// The scene goes, its facades with it, as a level load destroys the level it replaces.
		Sedulous.Script.SceneFacades.Release(level);
		delete level;
		ClearAndDeleteItems!(vm.Problems);

		Test.Assert(vm.Call("game", "bool entityValid()", default, ref r) && !r.AsBool, "the entity is not valid");
		Test.Assert(vm.Call("game", "string entityName()", default, ref r) && r.AsString.IsEmpty, "and has no name");
		Test.Assert(vm.Call("game", "void rename()", default, ref r), "a rename does nothing, and is no error");
		Test.Assert(vm.Call("game", "string entityName()", default, ref r) && r.AsString.IsEmpty);
		Test.Assert(vm.Call("game", "string sceneName()", default, ref r) && r.AsString.IsEmpty, "the scene reads empty");
		Test.Assert(vm.Call("game", "int sceneCount()", default, ref r) && (r.AsInt == 0));
		Test.Assert(vm.Call("game", "bool sceneFinds()", default, ref r) && !r.AsBool, "and finds nothing");
		Test.Assert(vm.Call("game", "bool physicsNull()", default, ref r) && r.AsBool, "its facade is null");
		Test.Assert(vm.Call("game", "int bodies()", default, ref r) && (r.AsInt == 0), "a facade kept does nothing");
		Test.Assert(vm.Call("game", "bool memberValid()", default, ref r) && !r.AsBool, "the component is not valid");
		Test.Assert(vm.Call("game", "int memberClip()", default, ref r) && (r.AsInt == 0), "and reads nothing");
		Test.Assert(vm.Call("game", "void setMemberClip()", default, ref r), "a write does nothing");
		Test.Assert(vm.Problems.IsEmpty, "no call through a gone scene's handle is an error");
		// The handles still held when the module goes are released with it (ASan checks).
	}

	/// `X::addTo(entity)` gives the entity the component when it has none and hands it back
	/// either way; `X::removeFrom(entity)` takes it off and says whether there was one.
	[Test]
	public static void AddToGivesTheComponentAndRemoveFromTakesItOff()
	{
		let s = scope ScriptSurface();
		EngineScriptSurface.Populate(s);
		PhysicsScriptSurface.Populate(s); // the physics plugin's, as a host with it enabled has
		Sedulous.Physics.JoltPhysics.Register(); // and its backend
		let vm = scope AngelScriptRuntime();
		vm.Bind(s);
		let ok = vm.Compile("game", "game.as", """
			int add(const Entity &in e)
			{
				if (InstanceMemberComponent::of(e) !is null) return -1;
				InstanceMemberComponent::addTo(e).Clip = 7;
				// The one it has now: the same component, not a second.
				InstanceMemberComponent@ again = InstanceMemberComponent::addTo(e);
				return int(again.Clip);
			}
			bool remove(const Entity &in e) { return InstanceMemberComponent::removeFrom(e); }
			bool missing(const Entity &in e) { return InstanceMemberComponent::of(e) is null; }
			""");
		for (let p in vm.Problems)
			Console.WriteLine("  {}", p);
		Test.Assert(ok, "compiled against the engine surface");

		let scene = scope Scene("addTo");
		defer Sedulous.Script.SceneFacades.Release(scene);
		let members = scene.AddSystem<Sedulous.Engine.Render.InstanceMemberComponentManager>();
		let e = scene.CreateEntity("member");
		var args = ScriptValue[1](.FromEntity(e, scene));
		var r = ScriptValue.Nil;

		Test.Assert(vm.Call("game", "int add(const Entity &in)", args, ref r) && (r.AsInt == 7), scope $"read {r.AsInt}");
		Test.Assert(members.Has(e) && (members.Count == 1) && (members.Get(e).Clip == 7), "added once, and written");
		Test.Assert(vm.Call("game", "bool remove(const Entity &in)", args, ref r) && r.AsBool, "there, and taken off");
		Test.Assert(!members.Has(e));
		Test.Assert(vm.Call("game", "bool remove(const Entity &in)", args, ref r) && !r.AsBool, "not there the second time");
		Test.Assert(vm.Call("game", "bool missing(const Entity &in)", args, ref r) && r.AsBool);
	}

	/// A rigid body added from a script becomes a body in the physics world, taken up as one
	/// added in code is, and taken off, its body leaves the world.
	[Test]
	public static void ARigidBodyAddedFromAScriptBuildsABodyAndLeavesTheWorldWhenRemoved()
	{
		let s = scope ScriptSurface();
		EngineScriptSurface.Populate(s);
		PhysicsScriptSurface.Populate(s); // the physics plugin's, as a host with it enabled has
		Sedulous.Physics.JoltPhysics.Register(); // and its backend
		let vm = scope AngelScriptRuntime();
		vm.Bind(s);
		let ok = vm.Compile("game", "game.as", """
			void build(const Entity &in e)
			{
				RigidBodyComponent@ b = RigidBodyComponent::addTo(e);
				b.Motion = MotionKind::Kinematic;
				b.Layer = PhysicsLayer::Kinematic;
				b.Shape = ShapeKind::Capsule;
				b.Radius = 0.4f;
				b.HalfHeight = 0.5f;
			}
			bool strip(const Entity &in e) { return RigidBodyComponent::removeFrom(e); }
			""");
		for (let p in vm.Problems)
			Console.WriteLine("  {}", p);
		Test.Assert(ok, "compiled against the engine surface");

		let scene = scope Scene("bodies");
		defer Sedulous.Script.SceneFacades.Release(scene);
		Sedulous.Engine.Physics.PhysicsScene.AddPhysicsSceneManagers(scene);
		let bodies = scene.GetSystem<Sedulous.Engine.Physics.RigidBodyComponentManager>();
		let physics = scene.GetSystem<Sedulous.Engine.Physics.PhysicsSceneSystem>();
		let floor = scene.CreateEntity("floor");
		scene.SetLocalPosition(floor, .(0.0f, -0.5f, 0.0f));
		{
			let slab = bodies.Add(floor);
			slab.Motion = .Static;
			slab.Layer = .Static;
			slab.HalfExtents = .(50.0f, 0.5f, 50.0f);
		}
		let post = scene.CreateEntity("post");
		scene.SetLocalPosition(post, .(3.0f, 1.0f, 0.0f));
		scene.UpdateTransforms();
		scene.Start();
		scene.SetSimulationEnabled(true);
		scene.FixedUpdate(1.0f / 60.0f);
		Test.Assert(physics.BodyCount == 1, "the floor");

		var args = ScriptValue[1](.FromEntity(post, scene));
		var r = ScriptValue.Nil;
		Test.Assert(vm.Call("game", "void build(const Entity &in)", args, ref r), "ran");
		scene.FixedUpdate(1.0f / 60.0f);
		Test.Assert(physics.BodyCount == 2, "the floor and the post's capsule");
		Test.Assert((bodies.Get(post) != null) && (bodies.Get(post).Shape == .Capsule) && bodies.Get(post).Body.IsValid);

		Test.Assert(vm.Call("game", "bool strip(const Entity &in)", args, ref r) && r.AsBool, "ran");
		scene.FixedUpdate(1.0f / 60.0f);
		Test.Assert(bodies.Get(post) == null);
		Test.Assert(physics.BodyCount == 1, "the floor only");
	}

	/// A board's surface: the motion and the ground under the character read, never written
	/// (the tick measures them; here they are seeded), and the whole velocity driven, by
	/// components or by a Float3.
	[Test]
	public static void AScriptReadsACharactersMotionAndGroundAndDrivesItsVelocity()
	{
		let s = scope ScriptSurface();
		EngineScriptSurface.Populate(s);
		PhysicsScriptSurface.Populate(s); // the physics plugin's, as a host with it enabled has
		Sedulous.Physics.JoltPhysics.Register(); // and its backend
		let vm = scope AngelScriptRuntime();
		vm.Bind(s);

		let ok = vm.Compile("board", "board.as", """
			void ride(const Entity &in rider)
			{
				CharacterComponent@ c = CharacterComponent::of(rider);
				Float3 v = c.Velocity;
				Float3 n = c.GroundNormal;
				c.Drive(v.X + n.X, v.Y + n.Y, v.Z + n.Z);
			}
			void push(const Entity &in rider)
			{
				CharacterComponent::of(rider).Drive(Float3(-5.0f, 0.0f, 1.0f));
			}
			""");
		for (let p in vm.Problems)
			Console.WriteLine("  {}", p);
		Test.Assert(ok, "compiled against the engine surface");

		let scene = scope Scene("board");
		defer Sedulous.Script.SceneFacades.Release(scene);
		scene.AddSystem<Sedulous.Engine.Physics.PhysicsSceneSystem>();
		let characters = scene.AddSystem<Sedulous.Engine.Physics.CharacterComponentManager>();
		let rider = scene.CreateEntity("rider");
		let character = characters.Add(rider);
		character.Velocity = .(1.0f, 2.0f, 3.0f);
		character.GroundNormal = .(0.0f, 0.0f, 1.0f);

		var args = ScriptValue[1](.FromEntity(rider, scene));
		var r = ScriptValue.Nil;
		Test.Assert(vm.Call("board", "void ride(const Entity &in)", args, ref r), "ran");
		Test.Assert(character.Driving);
		Test.Assert((character.DriveVelocity.X == 1.0f) && (character.DriveVelocity.Y == 2.0f) && (character.DriveVelocity.Z == 4.0f));
		Test.Assert(vm.Call("board", "void push(const Entity &in)", args, ref r), "ran");
		Test.Assert((character.DriveVelocity.X == -5.0f) && (character.DriveVelocity.Z == 1.0f));

		let writer = scope AngelScriptRuntime();
		writer.Bind(s);
		Test.Assert(!writer.Compile("w", "w.as", """
			void cheat(const Entity &in e) { CharacterComponent::of(e).Velocity = Float3(9.0f, 0.0f, 0.0f); }
			"""), "measured, not written: the assignment does not compile");
	}

	/// A network identity through its component: a script gates on Authority (the owning
	/// side drives) and reads Id; replication owns both, so an assignment never compiles.
	[Test]
	public static void AScriptReadsANetworkIdentityAndWritesNothing()
	{
		let s = scope ScriptSurface();
		EngineScriptSurface.Populate(s);
		PhysicsScriptSurface.Populate(s); // the physics plugin's, as a host with it enabled has
		Sedulous.Physics.JoltPhysics.Register(); // and its backend
		let vm = scope AngelScriptRuntime();
		vm.Bind(s);

		let ok = vm.Compile("net", "net.as", """
			int gate(const Entity &in e)
			{
				NetworkComponent@ network = NetworkComponent::of(e);
				int owned = (network.Authority == NetworkAuthority::Server) ? 1000 : 0;
				return owned + int(network.Id.Value);
			}
			""");
		for (let p in vm.Problems)
			Console.WriteLine("  {}", p);
		Test.Assert(ok, "the reads compile");

		let scene = scope Scene("net");
		defer Sedulous.Script.SceneFacades.Release(scene);
		let networks = scene.AddSystem<Sedulous.Net.Replication.NetworkComponentManager>();
		let e = scene.CreateEntity("replicated");
		networks.Add(e);
		networks.Get(e).Id = .(42);

		var args = ScriptValue[1](.FromEntity(e, scene));
		var r = ScriptValue.Nil;
		Test.Assert(vm.Call("net", "int gate(const Entity &in)", args, ref r), "ran");
		Test.Assert(r.AsInt == 1042, scope $"read {r.AsInt}");
		Test.Assert(networks.Get(e).Authority == .Server, "read, untouched");

		let writer = scope AngelScriptRuntime();
		writer.Bind(s);
		Test.Assert(!writer.Compile("w", "w.as", """
			void flip(const Entity &in e) { NetworkComponent::of(e).Authority = NetworkAuthority::Client; }
			"""), "no setter: the assignment does not compile");
		Test.Assert(!writer.Compile("w2", "w2.as", """
			void renumber(const Entity &in e) { NetworkComponent@ network = NetworkComponent::of(e); network.Id = NetworkId(7); }
			"""), "Id has no setter either");
	}

	/// A path follower through its component, as Snowline's avalanche drives one: a script
	/// sets its speed and stops it, and reads how far along it is.
	[Test]
	public static void AScriptDrivesAPathFollower()
	{
		let s = scope ScriptSurface();
		EngineScriptSurface.Populate(s);
		PhysicsScriptSurface.Populate(s); // the physics plugin's, as a host with it enabled has
		Sedulous.Physics.JoltPhysics.Register(); // and its backend
		let vm = scope AngelScriptRuntime();
		vm.Bind(s);

		let ok = vm.Compile("path", "path.as", """
			float drive(const Entity &in e)
			{
				PathFollowComponent@ follow = PathFollowComponent::of(e);
				follow.Speed = 3.5f;
				follow.Playing = false;
				return follow.Distance;
			}
			""");
		for (let p in vm.Problems)
			Console.WriteLine("  {}", p);
		Test.Assert(ok, "compiled against the engine surface");

		let scene = scope Scene("path");
		defer Sedulous.Script.SceneFacades.Release(scene);
		let followers = scene.AddSystem<Sedulous.Engine.Spline.PathFollowComponentManager>();
		let e = scene.CreateEntity("avalanche");
		followers.Add(e);
		followers.Get(e).Distance = 12.0f;

		var args = ScriptValue[1](.FromEntity(e, scene));
		var r = ScriptValue.Nil;
		Test.Assert(vm.Call("path", "float drive(const Entity &in)", args, ref r), "ran");
		Test.Assert(Math.Abs(r.AsFloat - 12.0f) < 1e-5f, "how far along it is");
		Test.Assert(followers.Get(e).Speed == 3.5f);
		Test.Assert(!followers.Get(e).Playing, "stopped");
	}

	/// A script plays by content path, and names a bus as a game's options do: the four fixed
	/// names (any case) reach the fixed buses, and an unknown bus reads untouched, not silent.
	/// A path that names nothing plays nothing and does not fault.
	[Test]
	public static void AScriptPlaysByPathAndNamesTheFixedBuses()
	{
		let s = scope ScriptSurface();
		EngineScriptSurface.Populate(s);
		PhysicsScriptSurface.Populate(s); // the physics plugin's, as a host with it enabled has
		Sedulous.Physics.JoltPhysics.Register(); // and its backend
		Sedulous.Engine.Audio.AudioScriptSurface.Populate(s); // the audio plugin's
		Sedulous.Audio.MiniaudioAudioBackend.Register(); // and its backend
		let vm = scope AngelScriptRuntime();
		vm.Bind(s);

		let ok = vm.Compile("game", "game.as", """
			bool playNothing()
			{
				bool any = Audio.PlayOneShotPath("Audio/Nowhere").IsValid;
				any = any || Audio.PlayOneShot3DPath("Audio/Nowhere", Float3(1.0f, 0.0f, 0.0f)).IsValid;
				any = any || Audio.PlayCuePath("Audio/Nowhere").IsValid;
				any = any || Audio.PlayMusicPath("Audio/Nowhere", 0.5f).IsValid;
				return any;
			}
			float options()
			{
				Audio.SetNamedBusVolume("Music", 0.5f);
				Audio.SetNamedBusMuted("EFFECTS", true);
				return Audio.NamedBusVolume("no such bus");
			}
			""");
		for (let p in vm.Problems)
			Console.WriteLine("  {}", p);
		Test.Assert(ok, "compiled against the engine surface");

		let settings = new Sedulous.Audio.AudioEngineSettings();
		settings.Headless = true;
		let audio = new Sedulous.Engine.Audio.AudioSubsystem(settings);
		let context = new Sedulous.Runtime.SubsystemManager();
		context.RegisterSubsystem<Sedulous.Engine.Audio.AudioSubsystem>(audio);
		context.Startup();
		defer { delete context; delete audio; }
		let engine = audio.Engine;
		let facade = scope Sedulous.Engine.Audio.AudioFacade(audio, new () => (Sedulous.Resource.ResourceManager)null);
		vm.SetService(facade);

		var r = ScriptValue.Nil;
		Test.Assert(vm.Call("game", "bool playNothing()", default, ref r), "ran without a fault");
		Test.Assert(!r.AsBool, "nothing at the path, nothing played");

		Test.Assert(vm.Call("game", "float options()", default, ref r), "ran");
		Test.Assert(Math.Abs(engine.BusVolume(.Music) - 0.5f) < 1e-5f, "\"Music\" is the music bus");
		Test.Assert(engine.BusMuted(.Effects), "\"EFFECTS\" is the effects bus");
		Test.Assert(Math.Abs(r.AsFloat - 1.0f) < 1e-5f, "an unknown bus reads untouched");
		context.Shutdown();
	}

	/// A script controls a playing voice through the Audio facade: it keeps the run's music
	/// voice in a variable, eases its pitch and volume, and stops it with a fade. What a game
	/// does to speed its music up as a clock runs down.
	[Test]
	public static void AScriptControlsAPlayingVoiceThroughTheAudioFacade()
	{
		let s = scope ScriptSurface();
		EngineScriptSurface.Populate(s);
		PhysicsScriptSurface.Populate(s); // the physics plugin's, as a host with it enabled has
		Sedulous.Physics.JoltPhysics.Register(); // and its backend
		Sedulous.Engine.Audio.AudioScriptSurface.Populate(s); // the audio plugin's
		Sedulous.Audio.MiniaudioAudioBackend.Register(); // and its backend
		let vm = scope AngelScriptRuntime();
		vm.Bind(s);

		let ok = vm.Compile("game", "game.as", """
			VoiceHandle music;
			bool hurry()
			{
				music = Audio.MusicVoice();
				Audio.SetVoicePitch(music, 1.5f, 0.5f);
				Audio.SetVoiceVolume(music, 0.25f);
				// A voice's slot reads as Index, as on every other handle.
				if (music.Index == 0xFFFFFFFF)
					return false;
				return Audio.IsVoicePlaying(music);
			}
			float rewind()
			{
				Audio.SetVoicePaused(music, true);
				Audio.SeekVoice(music, 0.5f);
				float at = Audio.VoicePosition(music);
				Audio.SetVoicePaused(music, false);
				return at;
			}
			float noClip()
			{
				return Audio.ClipDuration(Guid());
			}
			void finish()
			{
				Audio.StopVoice(music, 0.2f);
			}
			""");
		for (let p in vm.Problems)
			Console.WriteLine("  {}", p);
		Test.Assert(ok, "compiled against the engine surface");

		let settings = new Sedulous.Audio.AudioEngineSettings();
		settings.Headless = true;
		settings.DedupeWindowSeconds = 0.0f;
		let audio = new Sedulous.Engine.Audio.AudioSubsystem(settings);
		let context = new Sedulous.Runtime.SubsystemManager();
		context.RegisterSubsystem<Sedulous.Engine.Audio.AudioSubsystem>(audio);
		context.Startup();
		// The context drives a registered subsystem but does not own it: it goes first.
		defer { delete context; delete audio; }
		let engine = audio.Engine;

		let run = scope TestRun(); // a ApplicationRun is the real one
		let facade = scope Sedulous.Engine.Audio.AudioFacade(audio, new () => (Sedulous.Resource.ResourceManager)null, run);
		vm.SetService(facade);

		let samples = scope List<int16>();
		for (int frame < 16000)
			samples.Add((int16)(0.5f * Math.Sin(2.0f * 3.14159265f * 440.0f * (float)frame / 8000.0f) * 32000.0f));
		let clip = new Sedulous.Audio.AudioClip();
		defer delete clip;
		Test.Assert(Sedulous.Audio.AudioCodec.EncodeWav(samples, 1, 8000, clip.EncodedData));
		Test.Assert(Sedulous.Audio.AudioCodec.Probe(clip.EncodedBytes, let metadata));
		clip.Channels = metadata.Channels;
		clip.SampleRate = metadata.SampleRate;
		clip.FrameCount = metadata.FrameCount;
		clip.DurationSeconds = metadata.DurationSeconds;
		let music = audio.PlayMusic(clip, 0.0f, 1.0f, audio.RunGroupFor(run));
		Test.Assert(music.IsValid);

		var r = ScriptValue.Nil;
		Test.Assert(vm.Call("game", "bool hurry()", default, ref r), "ran");
		Test.Assert(r.AsBool, "the run's music is playing");
		Test.Assert(engine.GetVoiceStatus(music, var status));
		Test.Assert(status.Pitch == 1.0f, "eased, so not there at once");
		Test.Assert(Math.Abs(status.Volume - 0.25f) < 1e-5f, "set at once");
		audio.Update(0.25f);
		audio.Update(0.25f);
		Test.Assert(engine.GetVoiceStatus(music, out status));
		Test.Assert(Math.Abs(status.Pitch - 1.5f) < 1e-4f);

		// A voice's playhead moved and read back; a clip's length, nought for an id that names none.
		Test.Assert(vm.Call("game", "float rewind()", default, ref r), "ran");
		Test.Assert(Math.Abs(r.AsFloat - 0.5f) < 0.02f, scope $"at {r.AsFloat} s");
		Test.Assert(vm.Call("game", "float noClip()", default, ref r), "ran");
		Test.Assert(r.AsFloat == 0.0f);

		Test.Assert(vm.Call("game", "void finish()", default, ref r), "ran");
		Test.Assert(!engine.IsPlaying(music), "fading out");
		for (int i < 4)
			audio.Update(0.1f);
		Test.Assert(!engine.IsValidHandle(music));
		context.Shutdown();
	}
}
