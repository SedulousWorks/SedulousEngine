using System;
using System.Collections;

namespace Sedulous.Scene.Pipeline;

/// The guids a regenerated model hierarchy gives its entities: the root's and one per manifest
/// node, an empty guid for a fresh one (ModelPrefab.KeptEntityIds).
class ModelEntityIds
{
	public Guid Root = .Empty;
	public List<Guid> Nodes = new .() ~ delete _;
}
