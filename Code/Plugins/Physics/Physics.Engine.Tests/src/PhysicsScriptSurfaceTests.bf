using System;
using Sedulous.Script;

namespace Sedulous.Engine.Physics.Tests;

/// Physics' script types, which the plugin's Engine part puts on the process's script surfaces while
/// it is enabled: `scene.Physics`, the components and the values they speak.
static class PhysicsScriptSurfaceTests
{
	private static ScriptMethodInfo Method(ScriptTypeInfo t, StringView name)
	{
		for (let m in t.Methods)
			if (m.Name == name)
				return m;
		return null;
	}

	[Test]
	public static void TheFacadeTheComponentsAndTheirValuesAreOnThePhysicsSurface()
	{
		let s = scope ScriptSurface();
		PhysicsScriptSurface.Populate(s);
		// The runtime's closure, as the engine's surface walks it. A tripwire like the engine's count.
		Test.Assert(s.Types.Count == PhysicsScriptSurface.TypeCount);
		Test.Assert(PhysicsScriptSurface.TypeCount == 10, scope $"the physics surface has {PhysicsScriptSurface.TypeCount} types");

		let physics = s.Find("Sedulous.Engine.Physics.PhysicsFacade");
		Test.Assert((physics != null) && (physics.Role == .SceneFacade) && (physics.DisplayName == "Physics"));
		let rayCast = Method(physics, "RayCast");
		Test.Assert((rayCast != null) && (rayCast.ReturnTypeName == "Sedulous.Engine.Physics.PhysicsHit"));
		let applyImpulse = Method(physics, "ApplyImpulse");
		Test.Assert((applyImpulse != null) && applyImpulse.OnEntity, "on the entity by request");
		let hit = s.Find("Sedulous.Engine.Physics.PhysicsHit");
		Test.Assert((hit != null) && hit.AllPublic && (hit.Fields.Count == 7));
		// A script takes a component from an entity, `CharacterComponent::of(self)`, and reaches its
		// fields through the manager.
		let character = s.Find("Sedulous.Engine.Physics.CharacterComponent");
		Test.Assert((character != null) && (character.Role == .Component));
		Test.Assert(Method(character, "Move") != null);
		// No subsystem or manager is a script contract by being linked.
		Test.Assert(s.Find("Sedulous.Engine.Physics.PhysicsSceneSystem") == null);
		for (let t in s.Types)
			Test.Assert((t.Role != .SceneSystem) && (t.Role != .ComponentManager), t.FullName);
	}
}
