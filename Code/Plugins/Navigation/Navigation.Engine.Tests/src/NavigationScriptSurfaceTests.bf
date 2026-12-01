using System;
using Sedulous.Script;
using Sedulous.Engine.Navigation;

namespace Sedulous.Engine.Navigation.Tests;

/// The navigation's script types, which the plugin's Engine part puts on the process's script
/// surfaces while it is enabled: the agent component and the states it reports.
static class NavigationScriptSurfaceTests
{
	private static ScriptFieldInfo Field(ScriptTypeInfo t, StringView name)
	{
		for (let f in t.Fields)
			if (f.Name == name)
				return f;
		return null;
	}

	/// A navigation agent reports why it is or is not moving, read only: its crowd's state, its
	/// request's, its speed intent, the corners left (filled by the crowd each tick); its arrival
	/// and its steering, kept from the inspector ([Hidden]), read as well.
	[Test]
	public static void TheAgentAndItsStatesAreOnTheSurfaceReadOnly()
	{
		let s = scope ScriptSurface();
		NavigationScriptSurface.Populate(s);
		// The runtime's closure, as the engine's surface walks it: the agent and the two states it
		// reports. A tripwire like the engine's count.
		Test.Assert(s.Types.Count == NavigationScriptSurface.TypeCount);
		Test.Assert(NavigationScriptSurface.TypeCount == 3, scope $"the navigation surface has {NavigationScriptSurface.TypeCount} types");
		let agent = s.Find("Sedulous.Engine.Navigation.NavAgentComponent");
		Test.Assert((agent != null) && (agent.Role == .Component));
		for (let name in StringView[?]("CrowdState", "CrowdTargetState", "CrowdDesiredSpeed", "PathCorners", "Finished", "DesiredVelocity"))
		{
			let field = Field(agent, name);
			Test.Assert((field != null) && !field.CanWrite && (field.Set == null), scope String(name));
		}
		Test.Assert(s.Find("Sedulous.Navigation.NavAgentCrowdState") != null);
		Test.Assert(s.Find("Sedulous.Navigation.NavAgentTargetState") != null);
		// The zone has nothing for gameplay code, the scene's settings block is the editor's, and
		// no manager is a script contract.
		Test.Assert(s.Find("Sedulous.Engine.Navigation.NavMeshZoneComponent") == null);
		Test.Assert(s.Find("Sedulous.Engine.Navigation.NavigationSceneSettings") == null);
		for (let t in s.Types)
			Test.Assert((t.Role != .SceneSystem) && (t.Role != .ComponentManager), t.FullName);
	}
}
