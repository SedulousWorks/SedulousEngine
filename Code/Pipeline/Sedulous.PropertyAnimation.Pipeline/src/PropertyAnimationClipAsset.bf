using System;
using Sedulous.Core;
using Sedulous.Core.Serialization;
using Sedulous.Pipeline.Core;
using Sedulous.PropertyAnimation.Resource;

namespace Sedulous.PropertyAnimation.Pipeline;

/// The authored clip.
///
/// The source IS the cooked wire, edited in place by the clip page, so the builder writes it
/// through unchanged. Clips are authored in the editor and have no OS file importer, which is
/// why the file name a plain asset carries goes unused here.
///
/// Describes ITSELF rather than carrying [Serializable], for its legacy reader: version 0, stored
/// before a track's target had a source, keeps every target under `trackComponent` as a
/// component's name, which a keyed backend (the source assets' text) can tell by the missing
/// envelope.
[DisplayName("Property Animation Clip")]
class PropertyAnimationClipAsset : Asset, ISerializable
{
	public static readonly uint64 TypeId = TypeIdOf("Sedulous.PropertyAnimation.Pipeline.PropertyAnimationClipAsset");
	/// One (2026-11-30): each track's target has a source (`trackSource`, `trackTarget`).
	public const uint32 DataVersion = 1;

	public PropertyAnimationClipSource Source = new .() ~ delete _;

	public void Serialize(ISerializer ar)
	{
		ar.BeginObject();
		BeginVersionedPayload(ar, TypeId, DataVersion, 0, true);
		if (ar.IsPayloadOk)
		{
			ar.Key("fileName");
			FileName.Serialize(ar);
			ar.Key("source");
			Source.SerializeFields(ar, (ar.Mode == .Read) && (ar.Version < 1));
		}
		EndVersionedPayload(ar);
		ar.EndObject();
	}
}
