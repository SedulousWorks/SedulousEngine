using System;
using System.Collections;
using System.Reflection;

namespace Sedulous.Core.Serialization;

/// Generates a Serialize body that walks the type's public instance fields, and adds
/// ISerializable.
///
/// This is the default way to make a type serializable. Comptime reflection reads the
/// fields that are already declared, so the declaration IS the description and the two
/// cannot drift, where a hand-written field list or an external registration would.
///
/// A key is emitted for every field whatever the backend is. Binary ignores it and stays
/// positional; a text backend needs it. One shape serves both.
///
/// FIELD ORDER IS THE BINARY FORMAT. Fields are walked in declaration order, so inserting
/// one in the middle changes what old data means. Add at the end, and use dataVersion plus
/// a hand-written body when the shape has to change. Marking the type [Ordered] pins the
/// layout to the declaration order as well.
///
/// The opt-out is to implement ISerializable yourself and not apply this: for a type whose
/// stored shape is not its field list, a hand-written body still wins.
///
/// `afterRead` has the body call the type's `AfterRead(uint32 readVersion)` once its fields are
/// read: the one place a record brings data stored under an older rule in line with the
/// current one (a material's colours typed as its template declares them), on every path that
/// reads it. `readVersion` is the version the data was stored at (nought for an unversioned
/// type, or data with no version recorded), so a change that a field's value alone cannot show
/// (a project written before a system left the engine) is still known. Asked for explicitly,
/// since a type's own methods cannot be read while it is being built.
///
/// Its fields are reflected at run time too, as a component's are: the editor's asset pages read
/// an asset's fields onto their grids from the live object (FieldPropertySource).
[AttributeUsage(.Class, .NotInherited | .ReflectAttribute | .DisallowAllowMultiple, ReflectUser = .Type | .NonStaticFields)]
struct SerializableAttribute : Attribute, IComptimeTypeApply
{
	private uint32 mDataVersion;
	private bool mAfterRead;
	private uint32 mMinReadVersion;

	/// dataVersion is the version this type's data is written with. Zero, the default,
	/// means unversioned and writes no envelope at all, so nothing can be checked when it
	/// is read back: a record whose layout has ever changed wants a real version.
	///
	/// Any other value brackets the payload with its version chain, and ONE LAYOUT is
	/// supported per type: a payload stamped with a different version is REFUSED rather
	/// than migrated or guessed at. Bump this when the wire changes, and re-save what was
	/// written under the old one.
	///
	/// `minReadVersion` is the exception: the oldest version a LEGACY READER still decodes,
	/// for a layout that only grew at its end. The fields added since are [Appended(version)],
	/// so data stored before them reads with those fields at their defaults.
	/// The version this type's data is written with (nought: unversioned).
	public uint32 DataVersion => mDataVersion;

	public this(uint32 dataVersion = 0, bool afterRead = false, uint32 minReadVersion = 0)
	{
		mDataVersion = dataVersion;
		mAfterRead = afterRead;
		mMinReadVersion = minReadVersion;
	}

	[Comptime]
	public void ApplyToType(Type type)
	{
		// A union has no single field list to walk, so there is nothing honest to emit.
		Runtime.Assert(!type.IsUnion, "[Serializable] cannot describe a union");

		let qualifiedName = scope String();
		type.GetFullName(qualifiedName);

		// A derived stored type has its OWN identity and its own version, so hiding the
		// base's constants is the intent rather than an accident. Said explicitly, because
		// otherwise every serializable subclass compiles with two warnings.
		let hides = InheritsSerializable(type) ? "new " : "";

		let body = scope String();
		body.AppendF("public {}const uint64 TypeId = 0x{:X}UL;\n", hides, Sedulous.Core.Serialization.TypeIdOf(qualifiedName));
		body.AppendF("public {}const uint32 DataVersion = {};\n\n", hides, mDataVersion);
		body.Append("void Sedulous.Core.Serialization.ISerializable.Serialize(Sedulous.Core.Serialization.ISerializer ar)\n{\n");

		// A version envelope costs bytes in every payload, so declaring a version is how
		// you opt into one. An unversioned type writes exactly its fields.
		// A refused payload is not read: it is in another layout, and reading it as this one
		// only walks garbage (and overwrites the fields with it).
		if (mDataVersion > 0)
		{
			body.AppendF("\tSedulous.Core.Serialization.BeginVersionedPayload(ar, TypeId, DataVersion, {});\n", mMinReadVersion);
			body.Append("\tif (!ar.IsPayloadOk)\n\t{\n\t\tSedulous.Core.Serialization.EndVersionedPayload(ar);\n\t\treturn;\n\t}\n");
		}

		body.Append("\tar.BeginObject();\n");

		// Base first, then this type. An inherited field is part of what this object IS,
		// so leaving it out writes an object that cannot be reconstructed: the base state
		// simply vanishes, and a binary read is positional, so it vanishes SILENTLY.
		//
		// The whole chain is walked here rather than delegating to the base's own
		// Serialize, so the object gets ONE version envelope and one key order. A base
		// that also declares [Serializable] keeps its own envelope for when it is stored
		// on its own; it is not nested inside this one.
		let chain = scope List<Type>();
		for (var walk = type; walk != null; walk = walk.BaseType)
		{
			// Object itself declares nothing worth storing, and stopping there keeps the
			// walk off corlib.
			if (walk == typeof(Object))
				break;
			chain.Add(walk);
		}

		for (int i = chain.Count - 1; i >= 0; i--)
		{
			let declaring = chain[i];
			for (let field in declaring.GetFields())
			{
				// Fields declared by THIS link of the chain. Every type reports inherited
				// fields too, so without the filter a base field is written once per
				// level below it.
				if (!field.IsInstanceField || (field.DeclaringType != declaring))
					continue;

				// Deliberately left out: state that is not part of what the object IS, or bulk
				// that travels beside the envelope rather than inside it.
				if (field.GetCustomAttribute<NotSerializedAttribute>() case .Ok)
					continue;

				// The statement that moves the value, by what the field's type is.
				let move = scope String();

				// A field that IS serializable goes through the interface, checked before the
				// self Serialize below: [Serializable] emits an EXPLICIT implementation, which
				// a direct call cannot reach, so naming the method would emit code that does
				// not compile. The overload takes the handle and dispatches.
				if (field.FieldType.ImplementsInterface(typeof(ISerializable)))
					move.AppendF("Sedulous.Core.Serialization.Serialize(ar, {});", field.Name);
				// A type that knows how to describe ITSELF does, without implementing the
				// interface. That is the escape hatch for anything the dispatcher cannot know
				// about: a resource reference stores only its identity, and Core cannot be told
				// what a resource is.
				else if (HasSelfSerialize(field.FieldType))
					move.AppendF("{}.Serialize(ar);", field.Name);
				// A list is count prefixed and walks its elements through the dispatcher.
				// It has to be spelled out here because a List is a reference type, and
				// the reference overload below takes the object itself.
				else if (IsList(field.FieldType))
					move.AppendF("Sedulous.Core.Serialization.SerializeList(ar, {});", field.Name);
				// A value type goes through the dispatcher, which covers enums too; a
				// reference type IS the handle its overload takes.
				else if (field.FieldType.IsValueType)
					move.AppendF("Sedulous.Core.Serialization.SerializeValue(ar, ref {});", field.Name);
				else
					move.AppendF("Sedulous.Core.Serialization.Serialize(ar, {});", field.Name);

				let key = WireKey(field.Name, .. scope String());
				// Retired: read from data stored before the version that dropped it, never written.
				if (field.GetCustomAttribute<RetiredAttribute>() case .Ok(let retired))
				{
					let storedKey = (retired.Key != null) ? retired.Key : key;
					// Renamed before it retired: data stored before the rename carries it under the
					// former key, data after under the one it retired with.
					if (field.GetCustomAttribute<RenamedAttribute>() case .Ok(let renamedBefore))
					{
						body.AppendF("\tif ((ar.Mode == .Read) && (ar.Version < {}) && (ar.HasKey(\"{}\") || ar.HasKey(\"{}\")))\n\t{{\n\t\tar.Key(((ar.Version < {}) && ar.HasKey(\"{}\")) ? \"{}\" : \"{}\");\n\t\t{}\n\t}}\n",
							retired.Until, storedKey, renamedBefore.FormerKey, renamedBefore.Since, renamedBefore.FormerKey, renamedBefore.FormerKey, storedKey, move);
						continue;
					}
					body.AppendF("\tif ((ar.Mode == .Read) && (ar.Version < {}) && ar.HasKey(\"{}\"))\n\t{{\n\t\tar.Key(\"{}\");\n\t\t{}\n\t}}\n", retired.Until, storedKey, storedKey, move);
					continue;
				}
				// Renamed: data stored before the version that renamed it carries it under its
				// former key. Only a keyed payload has that key; a positional one reads in place.
				if (field.GetCustomAttribute<RenamedAttribute>() case .Ok(let renamed))
				{
					body.AppendF("\tar.Key(((ar.Mode == .Read) && (ar.Version < {}) && ar.HasKey(\"{}\")) ? \"{}\" : \"{}\");\n\t{}\n", renamed.Since, renamed.FormerKey, renamed.FormerKey, key, move);
					continue;
				}
				// Appended: a keyed payload from before the field has no key for it, and the
				// field keeps its default rather than failing the read.
				// Appended at a version: read only from data stored at it or later, which a
				// positional payload can be told as well as a keyed one.
				if ((field.GetCustomAttribute<AppendedAttribute>() case .Ok(let appended)) && (appended.Since > 0))
					body.AppendF("\tif ((ar.Mode != .Read) || (ar.Version >= {}))\n\t{{\n\t\tar.Key(\"{}\");\n\t\t{}\n\t}}\n", appended.Since, key, move);
				else if (field.GetCustomAttribute<AppendedAttribute>() case .Ok)
					body.AppendF("\tif ((ar.Mode != .Read) || ar.HasKey(\"{}\"))\n\t{{\n\t\tar.Key(\"{}\");\n\t\t{}\n\t}}\n", key, key, move);
				else
					body.AppendF("\tar.Key(\"{}\");\n\t{}\n", key, move);
			}
		}

		body.Append("\tar.EndObject();\n");
		// The version read, taken while the payload's scope is still open.
		if (mAfterRead)
			body.Append((mDataVersion > 0) ? "\tlet readVersion = ar.Version;\n" : "\tlet readVersion = (uint32)0;\n");
		if (mDataVersion > 0)
			body.Append("\tSedulous.Core.Serialization.EndVersionedPayload(ar);\n");
		if (mAfterRead)
			body.Append("\tif (ar.Mode == .Read)\n\t\tAfterRead(readVersion);\n");
		body.Append("}");

		Compiler.EmitTypeBody(type, body);
		Compiler.EmitAddInterface(type, typeof(ISerializable));
	}

	/// Whether any ancestor also carries [Serializable], and so declares the constants
	/// this type is about to declare again.
	[Comptime]
	private static bool InheritsSerializable(Type type)
	{
		for (var walk = type.BaseType; walk != null; walk = walk.BaseType)
		{
			if (walk.HasCustomAttribute<SerializableAttribute>())
				return true;
		}
		return false;
	}

	/// Whether a type is a List<T>, which serializes as a counted array rather than as an
	/// object. Matched by name because comptime has no generic definition to compare to.
	[Comptime]
	private static bool IsList(Type type)
	{
		let name = scope String();
		type.GetFullName(name);
		return name.StartsWith("System.Collections.List<");
	}

	/// The key a field is stored under: its name with the first letter lowercased.
	///
	/// The stored form is camelCase because that is what the ENGINE'S FORMAT is, and a
	/// hand-written Serialize body has always written it that way. A generated body that
	/// emitted the declaration verbatim would make the same field read "Width" in one
	/// record and "width" in the next, which a text envelope shows and a person editing one
	/// has to keep straight.
	///
	/// Only the first letter, so an inner capital survives: "BaseColor" stores as
	/// "baseColor".
	[Comptime]
	private static void WireKey(StringView name, String outKey)
	{
		outKey.Set(name);
		if (!outKey.IsEmpty)
			outKey[0] = outKey[0].ToLower;
	}

	/// Whether a type carries its own Serialize, taking just the serializer.
	[Comptime]
	private static bool HasSelfSerialize(Type type)
	{
		if (let instance = type as TypeInstance)
		{
			for (let method in instance.GetMethods())
			{
				if ((method.Name == "Serialize") && (method.ParamCount == 1))
					return true;
			}
		}
		return false;
	}
}
