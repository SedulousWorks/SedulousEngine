using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.Serialization;
using Sedulous.Pipeline.Core;

namespace Particles;

/// The authored effect.
///
/// Embedded rather than imported: there is no external source file the way an imported texture
/// has one, so the file name a plain asset carries goes unused. This is a DISTINCT type from
/// the cooked resource, and the builder is what turns one into the other.
///
/// Describes ITSELF rather than carrying [Serializable], for the same reason the cooked
/// resource does: the effect is a graph of polymorphic modules, and only the effect
/// serializer knows how to rebuild them.
[DisplayName("Particle Effect")]
class ParticleEffectAsset : Asset, ISerializable
{
	public static readonly uint64 TypeId = TypeIdOf("Particles.ParticleEffectAsset");
	/// The effect's layout (ParticleEffectSerialization.cLayout): an asset reads in the one it was
	/// written in. Version 0, stored before the asset had an envelope of its own, is what a keyed
	/// backend (the source assets' text) reads when it finds none.
	public const uint32 DataVersion = ParticleEffectSerialization.cLayout;

	public ParticleEffect Effect = new .() ~ delete _;

	/// The edit time texture reference for each system, as an asset PATH, which is a SOFT
	/// reference. The build resolves each to the cooked texture's identity. Empty means
	/// untextured.
	private List<String> mSystemTexturePaths = new .() ~ DeleteContainerAndItems!(_);

	public void SetSystemTexturePath(int32 systemIndex, StringView path)
	{
		if (systemIndex < 0)
			return;
		while (mSystemTexturePaths.Count <= systemIndex)
			mSystemTexturePaths.Add(new String());
		mSystemTexturePaths[systemIndex].Set(path);
	}

	public StringView SystemTexturePath(int32 systemIndex)
		=> ((systemIndex >= 0) && (systemIndex < mSystemTexturePaths.Count))
			? mSystemTexturePaths[systemIndex]
			: StringView();

	public void Serialize(ISerializer ar)
	{
		ar.BeginObject();
		BeginVersionedPayload(ar, TypeId, DataVersion, 0, true);
		if (ar.IsPayloadOk)
		{
			ar.Key("fileName");
			FileName.Serialize(ar);
			// The authored effect graph, read in the layout it was written in (its data version).
			ParticleEffectSerialization.SerializeEffect(ar, Effect,
				(ar.Mode == .Read) ? ar.Version : ParticleEffectSerialization.cLayout);
			ar.Key("texturePaths");
			SerializeList(ar, mSystemTexturePaths);
		}
		EndVersionedPayload(ar);
		ar.EndObject();
	}
}
