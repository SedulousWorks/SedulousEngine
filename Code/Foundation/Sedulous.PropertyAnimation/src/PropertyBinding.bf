using System;
using System.Collections;
using System.Reflection;

namespace Sedulous.PropertyAnimation;

/// A resolved property path: the chain of fields from the component's type down to the leaf.
///
/// The field descriptions are STATIC type metadata, so caching the chain is safe. The nested
/// sub object ADDRESSES are not cached and are re-derived from the live instance on every read
/// and write: a cached sub object pointer is a stale pointer the moment anything structural
/// changes underneath it.
///
/// A source whose properties are not fields (a material's, named by its shader) binds a Key
/// instead, with the type a track writes, or none when that depends on each entity (its source
/// then refuses a write of the wrong kind). An empty chain and key means unresolved.
class PropertyBinding
{
	private List<FieldInfo> mChain = new .() ~ delete _;

	/// The chain, outermost first.
	public Span<FieldInfo> Chain => mChain;
	/// The path as a source that binds it itself keeps it; empty for a chain.
	public String Key = new .() ~ delete _;
	/// The type a track of the key writes; null when it varies by entity.
	public Type KeyType = null;

	public bool IsResolved => !mChain.IsEmpty || !Key.IsEmpty;
	/// The type a track writes: the chain's last field's, or the key's (null when it varies).
	public Type LeafType => !mChain.IsEmpty ? mChain[mChain.Count - 1].FieldType : KeyType;

	public void Add(FieldInfo field) => mChain.Add(field);

	public void Clear()
	{
		mChain.Clear();
		Key.Clear();
		KeyType = null;
	}
}
