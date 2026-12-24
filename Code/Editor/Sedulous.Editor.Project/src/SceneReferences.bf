using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Script.Resource;

namespace Sedulous.Editor.Project;

/// What a scene or prefab references directly.
class SceneReferences
{
	/// The component resource Ref ids: mesh, material, texture, ... instances.
	public List<Guid> Resources = new .() ~ delete _;
	/// The prefab instance ids nested in it.
	public List<Guid> Prefabs = new .() ~ delete _;
	/// The behaviors it names, by key (code, not assets).
	public List<BehaviorUse> Behaviors = new .() ~ DeleteContainerAndItems!(_);
}
