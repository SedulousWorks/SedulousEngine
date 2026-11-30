using System;
using Sedulous.Core;

namespace Sedulous.Script;

/// A number carried as text (a sequence event's value, a line of a data file), as globals beside
/// Print: `ParseFloat(text)` reads the whole text, spaces at either end aside, as a decimal, the
/// same in every locale. Text that is not one gives `otherwise`, nought when left out, so a script
/// can tell a bad value apart.
static
{
	[Scriptable]
	public static float ParseFloat(StringView text) => ParseFloat(text, 0.0f);

	[Scriptable]
	public static float ParseFloat(StringView text, float otherwise)
	{
		var trimmed = text;
		trimmed.Trim();
		if (trimmed.IsEmpty)
			return otherwise;
		if (double.Parse(trimmed) case .Ok(let value))
			return (float)value;
		return otherwise;
	}
}
