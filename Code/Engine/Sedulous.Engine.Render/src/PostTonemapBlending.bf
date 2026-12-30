using System;
using Sedulous.Core;

namespace Sedulous.Engine.Render;

/// How what a camera draws after the tone map (world space sprites, interface and particles, and
/// the scene's GUI canvases) blends onto the image.
[Scriptable(.AllPublic)]
enum PostTonemapBlending : uint8
{
	/// In linear light, as the scene is lit: a half transparent white over black shows as a light
	/// grey (73%), and soft edges look heavier on a dark background.
	case Linear = 0;
	/// On the values the screen stores, as a browser composites a page: a half transparent white
	/// over black shows as a 50% grey, so interface art matches what its editor showed.
	case Encoded = 1;
}
