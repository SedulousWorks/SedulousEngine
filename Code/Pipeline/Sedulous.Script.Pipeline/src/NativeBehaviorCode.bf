using System;
using Sedulous.Core;
using Sedulous.Core.Serialization;
using Sedulous.Pipeline.Core;

namespace Sedulous.Script.Pipeline;

/// A behavior written in native code, by its class's full name ("NativeSample.Orb"), which a
/// plugin of the project builds in. It cooks into an ordinary BehaviorClass of language `native`,
/// so an entity, a scene or the project refers to it as it refers to a script's class. No file:
/// the class is the plugin's. Never stored: the cook finds it (CodeRecords).
[DisplayName("Native Behavior")]
[Serializable]
class NativeBehaviorCode : Asset
{
	/// The class's full name, which a plugin of the project builds in.
	public String ClassName = new .() ~ delete _;
}
