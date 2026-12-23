using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Materials;
using Sedulous.PropertyAnimation;
using Sedulous.Resource;
using Sedulous.Scene;

namespace Sedulous.Engine.Render;

/// The properties of an entity's mesh materials, for property tracks: a track's target is the
/// material slot ("0"), its path the property's name as the material editor shows it
/// (`EmissiveColor`, `Roughness`, an effect's `Wind.Strength`), so a clip or a sequence animates a
/// mesh's material beside its transform, a custom shader's properties included.
///
/// The writes go through the mesh's own overrides (MeshComponent.SetMaterialProperty), so the
/// material, shared by every mesh that uses it, stays as authored; a value written back to the
/// material's own (a restoring finish puts back what it read) clears the override.
///
/// A property's kind comes from its declaration: a float animates as a float, a Float2 or a Float3
/// as a Float3 (a Float2 in X and Y), a Float4 or a colour as a colour, an HDR colour with its
/// intensity in alpha. Textures, samplers, integers and matrices are not offered.
class MaterialTargetSource : PropertyTargetSource
{
	/// The name a track saves as its source.
	public const String cId = "material";

	public override StringView Id => cId;
	public override bool NeedsEntity => true;

	/// The kind a property of `type` animates as; false for one that does not.
	public static bool TrackKindOf(MaterialPropertyType type, out TrackValueKind kind)
	{
		switch (type)
		{
		case .Float:
			kind = .Float;
			return true;
		case .Float2, .Float3:
			kind = .Float3;
			return true;
		case .Float4, .Color, .ColorHdr:
			kind = .Color;
			return true;
		default:
			kind = .Float;
			return false;
		}
	}

	public override bool Resolve(Sedulous.Scene.Scene scene, StringView target, TrackTarget outTarget)
	{
		let meshes = scene.GetSystem<MeshComponentManager>();
		if ((meshes == null) || !ParseSlot(target, ?))
			return false;
		outTarget.Object = Internal.UnsafeCastToPtr(meshes);
		outTarget.Type = null;
		return true;
	}

	/// By name: which properties there are depends on each entity's material, so the name is
	/// looked up on every read and write.
	public override void Bind(TrackTarget target, StringView propertyPath)
	{
		target.Binding.Clear();
		if (!propertyPath.IsEmpty)
			target.Binding.Key.Set(propertyPath);
	}

	public override PropertyValue Read(Sedulous.Scene.Scene scene, TrackTarget target, EntityHandle entity)
	{
		Found found;
		if (!FindProperty(target, entity, out found))
			return .Empty;
		var value = found.Own;
		let mesh = found.Meshes.Get(entity);
		if ((mesh != null) && mesh.FindMaterialProperty((uint32)found.Slot, target.Binding.Key, let set))
			value = set;
		return Channels(found.Kind, value);
	}

	public override bool Write(Sedulous.Scene.Scene scene, TrackTarget target, EntityHandle entity, PropertyValue value)
	{
		Found found;
		if (!FindProperty(target, entity, out found) || !value.HasValue || (value.Kind != found.Kind))
			return false;
		let mesh = found.Meshes.Edit(entity);
		if (mesh == null)
			return false;
		let channels = Channels(found.Kind, value.Channels).Channels;
		// The material's own value is no override: clearing it leaves the mesh drawing with the
		// shared material again.
		if (SameChannels(channels, found.Own, ChannelCount(found.Property.Type)))
		{
			mesh.ClearMaterialProperty((uint32)found.Slot, target.Binding.Key);
			return true;
		}
		mesh.SetMaterialProperty((uint32)found.Slot, target.Binding.Key, channels, found.Property.Size);
		return true;
	}

	/// One target per material slot of the entity's mesh, each listing its material's properties
	/// a track can key.
	public override void Targets(Sedulous.Scene.Scene scene, EntityHandle entity, List<PropertyTargetInfo> outTargets)
	{
		let meshes = scene.GetSystem<MeshComponentManager>();
		let mesh = (meshes != null) ? meshes.Get(entity) : null;
		if ((mesh == null) || (mesh.Materials == null))
			return;
		for (int i < mesh.Materials.Count)
		{
			let material = mesh.Materials[i].Get;
			if (material == null)
				continue;
			let info = new PropertyTargetInfo();
			info.Name.AppendF("{}", i);
			for (let property in material.Properties)
				Offer(property.Name, property, info.Properties);
			let path = scope String();
			for (let group in material.EffectGroups)
			{
				for (let property in group.Properties)
				{
					path.Set(group.Name);
					path.Append('.');
					path.Append(property.Name);
					Offer(path, property, info.Properties);
				}
			}
			outTargets.Add(info);
		}
	}

	/// The property a track names, on the material the entity draws the target's slot with.
	private struct Found
	{
		public MeshComponentManager Meshes;
		public int32 Slot;
		public MaterialPropertyDef Property;
		public TrackValueKind Kind;
		public Float4 Own;
	}

	private static bool FindProperty(TrackTarget target, EntityHandle entity, out Found found)
	{
		found = default;
		if (target.Object == null)
			return false;
		found.Meshes = (MeshComponentManager)Internal.UnsafeCastToObject(target.Object);
		if (!ParseSlot(target.Name, out found.Slot))
			return false;
		let material = found.Meshes.MaterialIn(entity, found.Slot);
		if (material == null)
			return false;
		if (!material.FindUniformDefault(target.Binding.Key, out found.Property, out found.Own))
			return false;
		return TrackKindOf(found.Property.Type, out found.Kind);
	}

	/// The slot a target's name gives ("0"); false for a name that is not one.
	private static bool ParseSlot(StringView text, out int32 slot)
	{
		slot = 0;
		if (text.IsEmpty || (text.Length > 4))
			return false;
		int32 parsed = 0;
		for (let c in text.RawChars)
		{
			if ((c < '0') || (c > '9'))
				return false;
			parsed = parsed * 10 + (int32)(c - '0');
		}
		slot = parsed;
		return true;
	}

	/// The value of `kind` from four channels: a float in X, a Float3 in X, Y and Z, the rest zero.
	private static PropertyValue Channels(TrackValueKind kind, Float4 v)
	{
		switch (kind)
		{
		case .Float: return .FromFloat(v.X);
		case .Float3: return .FromFloat3(.(v.X, v.Y, v.Z));
		case .Color: return .() { Kind = .Color, Channels = v, HasValue = true };
		case .Quat: return .Empty;
		}
	}

	private static int ChannelCount(MaterialPropertyType type)
	{
		switch (type)
		{
		case .Float: return 1;
		case .Float2: return 2;
		case .Float3: return 3;
		default: return 4;
		}
	}

	private static bool SameChannels(Float4 a, Float4 b, int count) =>
		(a.X == b.X) && ((count < 2) || (a.Y == b.Y)) && ((count < 3) || (a.Z == b.Z)) && ((count < 4) || (a.W == b.W));

	private static void Offer(StringView path, MaterialPropertyDef property, List<PropertyTargetProperty> outProperties)
	{
		TrackValueKind kind = .Float;
		if (!property.IsUniform || !TrackKindOf(property.Type, out kind))
			return;
		let offered = new PropertyTargetProperty();
		offered.Path.Set(path);
		offered.Kind = kind;
		outProperties.Add(offered);
	}
}

/// The render domain's property track sources (the material one), as a resource module so every
/// composition with the render knows them.
static class RenderPropertyTargets
{
	public static ResourceModule Module => sModule ?? (sModule = new .("render.targets", () => Register(), null));
	private static ResourceModule sModule ~ delete _;
	/// Kept for the process and registered borrowed, so registering again changes nothing.
	private static MaterialTargetSource sMaterial = new .() ~ delete _;

	/// Idempotent.
	public static void Register() => PropertyTargetSources.RegisterBorrowed(sMaterial);
}
