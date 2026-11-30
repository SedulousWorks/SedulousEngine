using Sedulous.Core.Serialization;

namespace Sedulous.PropertyAnimation.Pipeline;

/// Registration for the property animation authoring types.
///
/// Without it an instance writes its asset fine and reads it back as null, which looks like a
/// missing file rather than a missing call.
static class PropertyAnimationPipeline
{
	/// Hand written rather than generated: the clip asset describes ITSELF (its legacy reader), so
	/// a field walk would never see it.
	public static void RegisterAll(SerializableRegistry registry = null)
	{
		let target = (registry != null) ? registry : GlobalSerializableRegistry;
		target.Register(PropertyAnimationClipAsset.TypeId, () => new PropertyAnimationClipAsset());
	}
}
