using System;
using Sedulous.Core;
using Sedulous.Json;
using Sedulous.Mcp;
using Sedulous.Scene;
using Sedulous.Editor.Core;
using Sedulous.Editor.Scene;
using Sedulous.Editor.Mcp;
using Sedulous.Engine.Navigation;

namespace Sedulous.Editor.Navigation;

/// A zone's bake extents: the entity-oriented box of the component's half-extents. Read-only, as
/// the extents are edited in the inspector; drawn when the zone is selected.
class NavMeshZoneGizmoRenderer : IGizmoRenderer
{
	public Type ComponentType => typeof(NavMeshZoneComponent);

	public void Draw(void* component, EntityHandle owner, GizmoContext ctx)
	{
		let zone = (NavMeshZoneComponent*)component;
		let world = ctx.Scene.GetWorldMatrix(owner);
		ctx.Debug.DrawTransformedBox(Float3.Zero - zone.Extents, zone.Extents, world,
			.(0.20f, 0.85f, 1.0f, 1.0f));
	}
}

/// What the navigation plugin adds to the scene editor: the zone's extents gizmo, the inspector's
/// Bake Navigation action, and the navigation_bake MCP tool on a scene page. The Editor part
/// registers each and takes it back as the plugin unloads.
static class NavigationEditorTools
{
	/// The zone's gizmo, for GizmoRendererProviders.
	public static void AddGizmos(GizmoRendererRegistry registry)
	{
		registry.Register(new NavMeshZoneGizmoRenderer());
	}

	/// The inspector's Bake Navigation action on a navigation zone.
	public static void RegisterInspectorExtras()
	{
		InspectorExtrasRegistry.Register(typeof(NavMeshZoneComponent), new (extras) => { AddBake(extras); });
	}

	public static void RemoveInspectorExtras()
	{
		InspectorExtrasRegistry.Remove(typeof(NavMeshZoneComponent));
	}

	/// navigation_bake: the inspector's Bake Navigation button for an agent, which could author
	/// a zone but not bake it. Into `tools`, a server the editor's plugin services serve.
	public static void RegisterBakeTool(PluginToolTarget tools, EditorContext context)
	{
		let schema = scope SchemaBuilder();
		schema.Str("page", SceneMcpTools.cPageArgument);
		schema.Str("entity", "the zone's entity: a guid, a name or a slash path (default: the scene's only navigation zone)");
		tools.RegisterTool("navigation_bake",
			"Bake a scene page's navigation zone, as the inspector's Bake Navigation button does: collect the static geometry inside the zone's box (static, non-trigger rigid bodies and terrain; render meshes are not read) and write the navmesh into the zone's Navigation Zone asset (the zone component's `Zone`; assign one first, with component_set). `entity` names the zone's entity; without it, the scene's only zone. The scene is not changed; cook (asset_cook) for the game to see the new navmesh. Refused while the page simulates. Returns {page, entity, asset, baked, triangles, message}: baked false with the reason when nothing walkable came out.",
			schema.Build(), .Adjusts,
			new (arguments, outResult, outError) =>
			{
				let page = SceneMcpTools.ResolveScenePage(context, arguments, outError);
				if (page == null)
					return false;
				let scenePage = page as ISceneEditorPage;
				if (scenePage.IsSimulating)
				{
					outError.AppendF("page '{}' is simulating: stop it (simulate_stop) before baking", page.Title);
					return false;
				}
				if (context.Project == null)
				{
					outError.Append("no project is open");
					return false;
				}
				let edit = scenePage.EditContext;
				let scene = edit.Scene;
				let zones = scene.GetSystem<NavMeshZoneComponentManager>();
				EntityHandle zoneEntity = .Invalid;
				if (arguments.Has("entity"))
				{
					if (!SceneMcpTools.ResolveEntity(page, edit, arguments, outError, let id))
						return false;
					zoneEntity = edit.Resolve(id);
					if ((zones == null) || (zones.Get(zoneEntity) == null))
					{
						outError.AppendF("'{}' has no navigation zone component", arguments.Get("entity").AsString());
						return false;
					}
				}
				else
				{
					int count = 0;
					if (zones != null)
					{
						for (let owner in zones.Owners)
						{
							zoneEntity = owner;
							count++;
						}
					}
					if (count != 1)
					{
						outError.AppendF("page '{}' has {} navigation zones: name one with `entity`", page.Title, count);
						return false;
					}
				}
				let zone = zones.Get(zoneEntity);
				let target = zone.Zone.Id.IsNil ? null : context.Project.SourceDb.GetInstance(zone.Zone.Id);
				if (target == null)
				{
					outError.Append("the zone has no Navigation Zone asset: create one (asset_create) and set it as the zone component's `Zone` (component_set) before baking");
					return false;
				}
				scene.UpdateTransforms();
				let result = NavigationBake.BakeNavigationZone(scene, zoneEntity, target,
					NavigationEditorPreferences.ParallelBakeEnabled(context));
				outResult.Set("page", SceneMcpTools.PageJson(page));
				outResult.Set("entity", JsonValue.MakeString(scene.GetEntityId(zoneEntity).ToString(.. scope .())));
				outResult.Set("asset", JsonValue.MakeString(zone.Zone.Id.ToString(.. scope .())));
				outResult.Set("baked", JsonValue.MakeBool(result.Baked));
				outResult.Set("triangles", JsonValue.MakeNumber(result.TriangleCount));
				outResult.Set("message", JsonValue.MakeString(NavigationBake.DescribeBake(result, .. scope .())));
				return true;
			});
	}

	private static void AddBake(InspectorExtras extras)
	{
		extras.AddAction("Navigation", "Bake Navigation",
			"Bake the zone's static geometry (static bodies, terrain) into its Navigation Zone asset; cook to apply it.",
			new [=extras] () =>
			{
				let context = extras.Context;
				let edit = extras.Edit;
				if (context == null)
					return;
				if (context.Project == null)
				{
					context.Notify(.Error, "No project is open.");
					return;
				}
				let zones = edit.Scene.GetSystem<NavMeshZoneComponentManager>();
				for (let id in extras.Entities)
				{
					let entity = edit.Resolve(id);
					let zone = ((zones != null) && entity.IsAssigned) ? zones.Get(entity) : null;
					if (zone == null)
						continue;
					let target = zone.Zone.Id.IsNil ? null : context.Project.SourceDb.GetInstance(zone.Zone.Id);
					if (target == null)
					{
						context.Notify(.Warning, "Assign a Navigation Zone asset to this zone before baking.");
						continue;
					}
					let result = NavigationBake.BakeNavigationZone(edit.Scene, entity, target,
						NavigationEditorPreferences.ParallelBakeEnabled(context));
					context.Notify(result.Baked ? .Success : .Warning, NavigationBake.DescribeBake(result, .. scope .()));
				}
			});
	}
}
