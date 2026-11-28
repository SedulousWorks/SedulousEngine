using System;

namespace Sedulous.Core;

/// What a Guid member is the id of: the type a reference to it would point at (a collision
/// shape's source mesh names what a mesh cooks to), so an editor's slot offers what can fill it.
///
/// Only a plain Guid needs it, or a list of them (its elements' target): a Ref<T> says its T
/// itself.
[AttributeUsage(.Field | .Property,
	.NotInherited | .ReflectAttribute | .DisallowAllowMultiple)]
struct ReferencesAttribute : Attribute
{
	public Type Target;
	/// The target's full name, for a library that cannot see the type it points at (a particle
	/// system's texture names "mDevice.TextureOf(Sedulous.Texture)"); empty when Target says it.
	public String TargetName;

	public this(Type target)
	{
		Target = target;
		TargetName = "";
	}

	public this(String targetName)
	{
		Target = null;
		TargetName = targetName;
	}
}
