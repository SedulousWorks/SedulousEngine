using Sedulous.Resource;
using System;
using Sedulous.Core.Serialization;

namespace Sedulous.PropertyAnimation.Resource;

/// Registration for the property animation resource types.
///
/// Without it an instance writes its clip source fine and reads it back as null, which looks
/// like a missing asset rather than a missing call.
static class PropertyAnimationResources
{
	/// Hand written rather than generated: the clip source describes ITSELF (the clip asset's
	/// legacy reader), so a field walk would never see it.
	public static void RegisterAll(SerializableRegistry registry = null)
	{
		let target = (registry != null) ? registry : GlobalSerializableRegistry;
		target.Register(PropertyAnimationClipSource.TypeId, () => new PropertyAnimationClipSource());
	}

	/// This library's resource module: its type registration and the factory descriptions
	/// the engine composition creates from, built on first use so no static
	/// initialisation order matters. The factories belong here, with the resources they
	/// produce, not with an engine subsystem and not with an executable.
	public static ResourceModule Module => sModule ?? (sModule = new .("property-animation", () => RegisterAll(), new .(
		.ByDefault<PropertyAnimationClip, PropertyAnimationClipSource, PropertyAnimationClipFactory>())));
	private static ResourceModule sModule ~ delete _;
}
