using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Serialization;

namespace Particles;

/// The effect's wire, in ONE bidirectional body per level.
///
/// The modules are POLYMORPHIC, which is why this is hand written rather than generated: an
/// effect is a graph of systems holding module lists whose element types are only known at
/// run time. Each module records its type NAME and its own parameters, and a read rebuilds it
/// through the serializable registry, which is the same machinery a content instance uses for
/// its record.
///
/// The GLOBAL registry, because a Serialize body is handed a serializer and nothing else: the
/// registry a content database was given does not reach this far. Registering the modules is
/// therefore a startup step, which is what ParticleResources.RegisterAll is for.
static class ParticleEffectSerialization
{
	/// The effect's layout, which the authoring asset stores as its data version so an older asset
	/// reads in the layout it was written in. 0: the effect held the sub-emitter links, each into a
	/// system on every other system's births or deaths. 1: each system its sub-emitters. 2: each
	/// system its stretch scale (older systems keep the 0.1 every stretched billboard drew with).
	/// 3: each emitter its start delay (older ones start at once). 4: each system its offset (older
	/// ones emit from their entity). 5: each system its depth bias (older ones have none). 6: the
	/// colour and alpha lifetime curves scale the start colour, where they replaced it (see
	/// KeepOlderCurveColours). 7: a flipbook's random start (older ones start every particle
	/// alike). 8: a sub-emitter's Every, for the interval and distance triggers. 9: a trail's
	/// texture mode (older trails keep the column). 10: each system its distortion settings (older
	/// ones have the defaults). A cooked product is always written and read in this one.
	public const uint32 cLayout = 10;

	/// The object behind an interface reference. Beef has no direct conversion between an
	/// interface and an unrelated class, so a polymorphic read has to come back through the
	/// object before it can be tested against the module base types.
	private static Object AsObject(ISerializable value) =>
		(value != null) ? Internal.UnsafeCastToObject(Internal.UnsafeCastToPtr(value)) : null;

	/// Reads or writes one module list.
	///
	/// Each module's parameters sit in a FRAMED REGION, so a module whose type this build does
	/// not know can be skipped: the frame records its length, and ending it lands on the next
	/// module whatever was left unread. Without the frame a binary stream is positional, and
	/// an unknown module would not be skipped but would silently shift everything after it.
	private static void SerializeInitializers(ISerializer ar, ParticleSystem system)
	{
		let reading = (ar.Mode == .Read);
		uint32 count = reading ? 0 : (uint32)system.InitializerCount;
		ar.Key("initializers");
		ar.BeginArray(ref count);

		let typeName = scope String();
		for (uint32 i = 0; i < count; i++)
		{
			ar.BeginObject();

			ParticleInitializer module = null;
			typeName.Clear();
			if (!reading)
			{
				module = system.GetInitializer((int32)i);
				module.GetType().GetFullName(typeName);
			}
			ar.Key("type");
			ar.Text(typeName);

			// Through Object, because Beef will not cast between an interface and an
			// unrelated class directly even when the runtime type satisfies both.
			if (reading)
			{
				// The registry hands OWNERSHIP over, so a type that constructs into the wrong
				// kind has to be freed here: the cast below drops the only reference to it,
				// and nothing downstream ever sees it.
				let created = AsObject(GlobalSerializableRegistry.Create(TypeIdOf(typeName)));
				module = created as ParticleInitializer;
				if ((created != null) && (module == null))
					delete created;
			}

			ar.BeginFramedRegion();
			if (module != null)
				((ISerializable)module).Serialize(ar);
			ar.EndFramedRegion();
			ar.EndObject();

			// Added AFTER its parameters are read, because adding declares its streams and a
			// module that was never constructed has none to declare.
			if (reading && (module != null))
				system.AddInitializer(module);
		}

		ar.EndArray();
	}

	private static void SerializeBehaviors(ISerializer ar, ParticleSystem system)
	{
		let reading = (ar.Mode == .Read);
		uint32 count = reading ? 0 : (uint32)system.BehaviorCount;
		ar.Key("behaviors");
		ar.BeginArray(ref count);

		let typeName = scope String();
		for (uint32 i = 0; i < count; i++)
		{
			ar.BeginObject();

			ParticleBehavior module = null;
			typeName.Clear();
			if (!reading)
			{
				module = system.GetBehavior((int32)i);
				module.GetType().GetFullName(typeName);
			}
			ar.Key("type");
			ar.Text(typeName);

			if (reading)
			{
				// Freed for the same reason the initializer slot frees it.
				let created = AsObject(GlobalSerializableRegistry.Create(TypeIdOf(typeName)));
				module = created as ParticleBehavior;
				if ((created != null) && (module == null))
					delete created;
			}

			ar.BeginFramedRegion();
			if (module != null)
				((ISerializable)module).Serialize(ar);
			ar.EndFramedRegion();
			ar.EndObject();

			if (reading && (module != null))
				system.AddBehavior(module);
		}

		ar.EndArray();
	}

	/// A system from before the lifetime curves scaled the start colour draws as it did: a colour
	/// curve replaced the whole colour, so its colour initializers become white; an alpha curve
	/// replaced the alpha, so theirs becomes one. (Both curves in one system set the alpha in their
	/// order before, and now multiply.)
	private static void KeepOlderCurveColours(ParticleSystem system)
	{
		bool colourCurve = false;
		bool alphaCurve = false;
		for (int32 i < system.BehaviorCount)
		{
			let behavior = system.GetBehavior(i);
			if (let colour = behavior as ColorOverLifetimeBehavior)
				colourCurve = colourCurve || colour.Curve.IsActive;
			if (let alpha = behavior as AlphaOverLifetimeBehavior)
				alphaCurve = alphaCurve || alpha.Curve.IsActive;
		}
		if (!colourCurve && !alphaCurve)
			return;
		for (int32 i < system.InitializerCount)
		{
			let initializer = system.GetInitializer(i) as ColorInitializer;
			if (initializer == null)
				continue;
			if (colourCurve)
			{
				initializer.Color = .Constant(.(1.0f, 1.0f, 1.0f, 1.0f));
			}
			else
			{
				initializer.Color.Min.W = 1.0f;
				initializer.Color.Max.W = 1.0f;
			}
		}
	}

	/// One system. The budget and the seed come FIRST, because on a read they are what the
	/// system has to be constructed with before anything else can be poured into it.
	/// In `layout` (cLayout).
	public static void SerializeSystem(ISerializer ar, ParticleEffect effect, int32 index, uint32 layout = cLayout)
	{
		let reading = (ar.Mode == .Read);
		int32 maxParticles = reading ? 0 : effect.GetSystem(index).MaxParticles;
		uint64 seed = reading ? 0 : effect.GetSystem(index).Seed;
		SerializeValue(ar, "maxParticles", ref maxParticles);
		SerializeValue(ar, "seed", ref seed);

		let system = reading ? effect.AddSystem(maxParticles, seed) : effect.GetSystem(index);

		Serialize(ar, "name", system.Name);
		ar.Key("desiredMode");
		SerializeEnum(ar, ref system.DesiredMode);
		ar.Key("simSpace");
		SerializeEnum(ar, ref system.SimulationSpace);
		ar.Key("blend");
		SerializeEnum(ar, ref system.BlendMode);
		ar.Key("render");
		SerializeEnum(ar, ref system.RenderMode);
		if (layout >= 4)
			SerializeValue(ar, "offset", ref system.Offset);

		// The references are stored as the ids they name (nil is none); a read leaves them unbound.
		var textureId = system.TextureRef.Id;
		SerializeValue(ar, "textureRef", ref textureId);
		var meshId = system.MeshRef.Id;
		SerializeValue(ar, "meshRef", ref meshId);
		SerializeValue(ar, "meshScale", ref system.MeshScale);
		let materialIds = scope List<Guid>();
		for (let material in system.MaterialRefs)
			materialIds.Add(material.Id);
		ar.Key("materialRefs");
		SerializeList(ar, materialIds);
		if (reading)
		{
			system.TextureRef = .(textureId);
			system.MeshRef = .(meshId);
			system.MaterialRefs.Clear();
			for (let id in materialIds)
				system.MaterialRefs.Add(.(id));
		}

		SerializeValue(ar, "sort", ref system.SortParticles);
		SerializeValue(ar, "soft", ref system.SoftParticles);
		SerializeValue(ar, "softDistance", ref system.SoftDistance);
		if (layout >= 5)
			SerializeValue(ar, "depthBias", ref system.DepthBias);
		if (layout >= 2)
			SerializeValue(ar, "stretch", ref system.StretchScale);

		ar.Key("trail");
		system.Trail.Serialize(ar, layout);
		ar.Key("flipbook");
		system.Flipbook.Serialize(ar, layout);

		SerializeValue(ar, "prewarm", ref system.PrewarmTime);
		SerializeValue(ar, "lodStart", ref system.LodStartDistance);
		SerializeValue(ar, "lodCull", ref system.LodCullDistance);
		SerializeValue(ar, "lodMinRate", ref system.LodMinRate);
		if (layout >= 10)
		{
			ar.Key("distortionShape");
			SerializeEnum(ar, ref system.DistortionShape);
			SerializeValue(ar, "distortionStrength", ref system.DistortionStrength);
			SerializeValue(ar, "distortionScroll", ref system.DistortionScroll);
			SerializeValue(ar, "distortionRadius", ref system.DistortionRadius);
			SerializeValue(ar, "distortionWidth", ref system.DistortionWidth);
		}

		ar.Key("emitter");
		ar.BeginObject();
		ar.Key("mode");
		SerializeEnum(ar, ref system.Emitter.Mode);
		SerializeValue(ar, "spawnRate", ref system.Emitter.SpawnRate);
		SerializeValue(ar, "burstCount", ref system.Emitter.BurstCount);
		SerializeValue(ar, "burstInterval", ref system.Emitter.BurstInterval);
		SerializeValue(ar, "burstCycles", ref system.Emitter.BurstCycles);
		SerializeValue(ar, "isEmitting", ref system.Emitter.IsEmitting);
		SerializeValue(ar, "duration", ref system.Emitter.Duration);
		SerializeValue(ar, "looping", ref system.Emitter.Looping);
		if (layout >= 3)
			SerializeValue(ar, "startDelay", ref system.Emitter.StartDelay);
		ar.EndObject();

		SerializeInitializers(ar, system);
		SerializeBehaviors(ar, system);
		if (reading && (layout < 6))
			KeepOlderCurveColours(system);
		if (!ar.IsPayloadOk || (layout < 1))
			return;

		// Its sub-emitters, each into the system it names.
		uint32 linkCount = reading ? 0 : (uint32)system.SubEmitters.Count;
		ar.Key("subEmitters");
		ar.BeginArray(ref linkCount);
		if (reading)
			system.SubEmitters.Clear();
		for (uint32 i = 0; i < linkCount; i++)
		{
			ar.BeginObject();
			var link = reading ? SubEmitterLink() : system.SubEmitters[(int)i];
			link.Serialize(ar, layout);
			ar.EndObject();
			if (reading)
				system.SubEmitters.Add(link);
		}
		ar.EndArray();
	}

	/// The whole effect. A read replaces what the effect had (an editor's whole-asset undo reads
	/// over the effect it shows), in `layout` (a write takes the current one). Layout 0's effect
	/// links read as sub-emitters of every system but the one each spawns into, as they behaved,
	/// and one into nothing (which did nothing) is dropped.
	public static void SerializeEffect(ISerializer ar, ParticleEffect effect, uint32 layout = cLayout)
	{
		let reading = (ar.Mode == .Read);
		if (reading)
			effect.Clear(); // read over an effect, not added to what it had
		Serialize(ar, "name", effect.Name);

		uint32 systemCount = reading ? 0 : (uint32)effect.SystemCount;
		ar.Key("systems");
		ar.BeginArray(ref systemCount);
		for (uint32 i = 0; i < systemCount; i++)
		{
			ar.BeginObject();
			SerializeSystem(ar, effect, (int32)i, layout);
			ar.EndObject();
		}
		ar.EndArray();

		if (layout >= 1)
			return;
		uint32 linkCount = 0;
		ar.Key("links");
		ar.BeginArray(ref linkCount);
		for (uint32 i = 0; i < linkCount; i++)
		{
			ar.BeginObject();
			var link = SubEmitterLink();
			link.Serialize(ar, layout);
			ar.EndObject();
			if ((link.ChildSystemIndex < 0) || (link.ChildSystemIndex >= effect.SystemCount))
				continue; // into nothing, it did nothing: dropped
			for (int32 s < effect.SystemCount)
			{
				if (s != link.ChildSystemIndex)
					effect.GetSystem(s).SubEmitters.Add(link);
			}
		}
		ar.EndArray();
	}

	/// A deep copy through a serialize round trip, which is what the cook clones an authored
	/// effect with.
	///
	/// A round trip rather than a copy constructor because the modules are polymorphic: this
	/// is the one piece of code that already knows how to rebuild every one of them, and a
	/// hand written clone would be a second place to forget a new module type.
	public static Result<void, ErrorCode> CloneEffect(ParticleEffect source,
		ParticleEffect destination, SerializerFactory factory)
	{
		destination.Clear();

		let buffer = scope MemoryStream();
		{
			let context = factory(buffer, .Write);
			if (context == null)
				return .Err(.Internal);
			defer delete context;
			SerializeEffect(context.Serializer, source);
			context.Flush(buffer);
			if (!context.Serializer.IsPayloadOk)
				return .Err(.Internal);
		}

		buffer.Seek(0, .Begin);
		let context = factory(buffer, .Read);
		if (context == null)
			return .Err(.Internal);
		defer delete context;
		SerializeEffect(context.Serializer, destination);
		return context.Serializer.IsPayloadOk ? .Ok : .Err(.Internal);
	}
}
