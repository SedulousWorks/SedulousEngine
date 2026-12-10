using System;
using Sedulous.Core;
using Sedulous.Physics;
using Sedulous.Runtime;

namespace PhysicsJolt;

/// PhysicsJolt.Engine: the Engine part of the engine's official Jolt package, loaded by every host
/// whose project enables it. It provides the physics.backend slot: its load registers the Jolt
/// backend and makes it the active one, so a scene's world and the collision cook are Jolt's, and
/// its unload takes the backend out again. The part registers itself when the program starts, so
/// linking it is all a host does; the project's entry enables it.
[AlwaysInclude]
class PhysicsJoltEnginePart : PluginPart
{
	public const String cManifest = Compiler.ReadText("../Plugin.xml");
	public const String cPluginId = "physics_jolt";

	static this()
	{
		PluginRegistry.Register(new PhysicsJoltEnginePart());
	}

	public override StringView PluginId => cPluginId;
	public override PluginPartKind Kind => .Engine;
	public override StringView ManifestXml => cManifest;

	public override void Load(PluginContext context)
	{
		JoltPhysics.Register();
		PhysicsBackends.SetActive(JoltPhysics.BackendId);
	}

	public override void Unload(PluginContext context)
	{
		JoltPhysics.Unregister();
	}
}
