using Sedulous.Core;

namespace Sedulous.Engine.Render;

/// How a sprite meets what is behind it.
[Scriptable(.AllPublic)]
enum SpriteBlend : uint32
{
	/// Drawn over, by its alpha.
	case Alpha = 0;
	/// Added, weighted by its alpha: a glow.
	case Additive = 1;
	/// Draws no colour: it moves the picture behind it, as its distortion settings say.
	case Distortion = 2;
}
