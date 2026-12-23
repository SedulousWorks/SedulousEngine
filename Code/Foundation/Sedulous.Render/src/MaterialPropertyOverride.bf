using System;
using Sedulous.Core;
using Sedulous.Materials;

namespace Sedulous.Render;

/// One material property set for one mesh alone, borrowed into its draw from the owner: the
/// draw's material in `Slot` gets an instance of its own carrying `Value`, as the material
/// authors it (a colour sRGB rgba, an HDR colour sRGB rgb with its intensity in w).
///
/// The owner keeps `Name` and frees it.
struct MaterialPropertyOverride
{
	public uint32 Slot = 0;
	/// The bytes written: 4 for a float, 8, 12 or 16 for a Float2, 3 or 4.
	public uint32 Size = sizeof(float);
	public Float4 Value = .(0, 0, 0, 0);
	public String Name = null;

	public this() {}

	/// Writes the value into `instance` at its width: a material instance refuses a write wider
	/// than its property, so a float3 written as a Float4 would leave it as it was.
	public void ApplyTo(MaterialInstance instance)
	{
		switch (Size)
		{
		case sizeof(float):
			instance.SetFloat(Name, Value.X);
		case 2 * sizeof(float):
			instance.SetFloat2(Name, .(Value.X, Value.Y));
		case 3 * sizeof(float):
			instance.SetFloat3(Name, .(Value.X, Value.Y, Value.Z));
		default:
			instance.SetFloat4(Name, Value);
		}
	}
}
