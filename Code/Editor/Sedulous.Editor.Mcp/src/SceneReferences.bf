using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Content;
using Sedulous.Engine.Composition;
using Sedulous.Editor.Project;
using Sedulous.Script.Resource;

namespace Sedulous.Editor.Mcp;

/// A scene's or prefab's DIRECT references, the way the export's reachability scan finds
/// them, over the full manager set. Shared by asset_uses, project_health and project_export.
static class SceneReferences
{
	/// The behaviors it names, by key, into `outBehaviors` when given (owned by the caller). False
	/// when the stored stream does not load: project_health counts those, asset_uses skips them.
	public static bool Collect(Instance instance, ContentDatabase db, List<Guid> outResources, List<Guid> outPrefabs,
		List<BehaviorUse> outBehaviors = null)
		=> SceneExportSupport.ScanSceneReferences(instance, db, outResources, outPrefabs, outBehaviors);

	public static bool Contains(List<Guid> list, Guid id) => list.Contains(id);
}
