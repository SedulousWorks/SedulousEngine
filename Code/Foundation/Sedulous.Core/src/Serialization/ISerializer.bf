using System;
using System.Collections;

namespace Sedulous.Core.Serialization;

/// The serialization contract: mode aware, format agnostic.
///
/// One Serialize body runs either direction, and the interface speaks in intent, meaning
/// typed scalars, named fields and structured scopes, rather than in bytes. That is what
/// lets a positional binary backend and a keyed text backend implement the same thing.
///
/// Backends extend Serializer rather than implementing this directly, since Serializer
/// supplies the no-op defaults for the naming and scope operations an unkeyed format
/// ignores.
interface ISerializer
{
	SerializeMode Mode { get; }

	/// The version the CURRENT payload's data carries, for its concrete type.
	uint32 Version { get; }
	/// The version the current payload's data carries for one type in its chain, or zero
	/// when that type is absent. Unversioned data reads as zero.
	uint32 VersionOf(uint64 typeId);
	void PushVersionScope(Span<SerializedDataVersion> chain);
	void PopVersionScope();

	/// Names the next value within the current object. Unkeyed formats ignore it.
	void Key(StringView name);
	/// Reading: whether the current object has a value under `name` still to be read, so an
	/// [Appended] field can tell a payload from before it. A positional format cannot tell,
	/// and says yes, reading on as it always does.
	bool HasKey(StringView name) => true;

	void BeginObject();
	void EndObject();
	/// Moves the element count: written on write, read on read.
	void BeginArray(ref uint32 count);
	void EndArray();

	/// Moves one typed scalar between memory and the backing store.
	void Scalar(void* value, ScalarKind kind);
	/// Moves a string. First class, so a text format can store it natively.
	void Text(String value);
	/// Moves an opaque blob: raw in binary, encoded in text.
	void Blob(void* data, int size);

	/// True when a run of scalar elements is laid out EXACTLY as its raw bytes, which the
	/// binary backend is: a list of them then moves as one Blob rather than one virtual call
	/// per element. The bytes are the same either way, so nothing about the format changes.
	bool BulkScalarArrays => false;

	/// True for a text format (XML). A payload kept verbatim (RawRemainder) can be written back
	/// only by the format it was read from: the caller asks which one it holds.
	bool IsText => false;

	/// Moves a guid as whatever primitive the backend prefers. Binary stores the raw
	/// sixteen bytes, which is compact; text stores the canonical thirty six character
	/// form, which is readable and copyable as one value.
	void GuidValue(ref Guid value);

	/// Fails the whole payload. A Serialize body that reads structurally invalid data, a
	/// cross-field invariant a positional format cannot express, calls this so corrupt
	/// data loads loudly rather than silently.
	void FailPayload(ErrorCode code);
	bool IsPayloadOk { get; }

	/// Brackets a self-delimiting sub-region, so a payload whose type this build cannot
	/// instantiate can be captured (RawRemainder) or skipped uniformly. On the interface beside
	/// RawRemainder because every Serialize body holds an ISerializer: a body that keeps an unread
	/// payload frames it here, in binary as much as in a self-describing format. No frames by
	/// default; Serializer's backends override (binary length-prefixes; regions may nest).
	void BeginFramedRegion() {}
	void EndFramedRegion() {}

	/// Captures on read, or re-injects on write, the current framed region's remaining
	/// content verbatim, so a payload whose type this build cannot instantiate survives a
	/// round trip. False where an unknown region cannot be preserved.
	bool RawRemainder(List<uint8> blob);
}
