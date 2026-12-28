using System;
using Sedulous.Scene;
using Sedulous.Core;
using Sedulous.Core.Serialization;
using Sedulous.RHI;
using Sedulous.Resource;
using Sedulous.Sprites.Resource;
using Sedulous.Texture.Resource;

namespace Sedulous.Engine.Render;

/// A textured billboard drawn at the entity: a whole texture sized in world units, or a named
/// frame of a sprite atlas, sized by the atlas's pixels per unit. The pivot is the point of the
/// picture that sits on the entity.
///
/// Data version 2 adds the atlas, the frame and the pivot; a version 1 record reads as the
/// centred texture it was. Version 3 saves PostTonemap; an older record draws before tone mapping.
/// Version 4 saves Roll; an older record reads unturned.
[SerializableComponent("sprite", 4, 1)]
[DisplayName("Sprite")]
[Category("Rendering")]
[Scriptable]
[Description("Draws a textured billboard at the entity, facing the camera or fixed in the world: a whole texture, or a frame of a sprite atlas.")]
struct SpriteComponent : ISerializable, IComponentResources
{
	/// A runtime override for a sample or procedural art, which WINS over the asset.
	/// BORROWED: whoever made it keeps it alive while the component is attached. Code only;
	/// a script sets the asset.
	[Hidden]
	public TextureViewHandle Texture = .Invalid;
	/// The cooked texture, which is what an editor picks, what a script sets and what
	/// serializes.
	[Scriptable]
	public Ref<Texture> TextureAsset = .(Guid());
	/// A sprite atlas: with a frame named, the frame is drawn instead of the texture.
	[Scriptable]
	public Ref<SpriteAtlas> Atlas = .(Guid());
	/// The atlas frame drawn, which a sprite animator sets as its clip plays. OWNED, created
	/// and freed by the manager.
	[Scriptable]
	public String Frame = null;
	/// Width and height in world units; for an atlas frame, a scale on its own size.
	[Scriptable]
	public Float2 Size = .(1.0f, 1.0f);
	/// The point of the picture on the entity, from (0, 0) its bottom left to (1, 1) its top
	/// right: (0.5, 0) stands a character on its feet. For an atlas frame, a point of the frame
	/// before trimming, so every frame of a clip keeps it in place.
	[Scriptable]
	public Float2 Pivot = .(0.5f, 0.5f);
	/// The texture's sub rect, as u, v, w, h. The whole texture by default; an atlas frame sets
	/// its own.
	[Scriptable]
	public Float4 UvRect = .(0.0f, 0.0f, 1.0f, 1.0f);
	[Scriptable]
	public Color Tint = .(1.0f, 1.0f, 1.0f, 1.0f);
	[Scriptable]
	public SpriteOrientation Orientation = .CameraFacing;
	/// A turn of the picture about the quad's normal, in radians, counter clockwise as seen from
	/// the front. Every orientation takes it, so a camera facing sprite turns while it still faces
	/// the camera.
	[Scriptable, Range(-3.15f, 3.15f, 0.01f), Description("Turns the picture about its own facing, in radians, counter clockwise as seen from the front.")]
	public float Roll = 0.0f;
	/// False is alpha over, true is additive, which is what a glow wants.
	[Scriptable]
	public bool Additive = false;
	/// Drawn after tonemap, in its authored colours (world UI, pixel art). Still hidden behind the
	/// scene, but sorted only among the other sprites drawn after it.
	[Scriptable, DisplayName("Post Tonemap"), Description("Draws the sprite after tone mapping, in its authored colours. It is still hidden behind the scene, but sorted only with other Post Tonemap sprites.")]
	public bool PostTonemap = false;
	[Scriptable]
	public bool Visible = true;

	public this() {}

	/// The raw view override is runtime only, so only the ASSET reference binds.
	public void ResolveResources(ResourceManager manager) mut
	{
		TextureAsset.Bind(manager);
		Atlas.Bind(manager);
	}

	public void Serialize(ISerializer ar) mut
	{
		SerializeValue(ar, "texture", ref TextureAsset.Id);
		ar.Key("size");
		Sedulous.Core.Serialization.Serialize(ar, ref Size);
		ar.Key("uvRect");
		Sedulous.Core.Serialization.Serialize(ar, ref UvRect);
		ar.Key("tint");
		Sedulous.Core.Serialization.Serialize(ar, ref Tint);

		var orientation = (uint32)Orientation;
		SerializeValue(ar, "orientation", ref orientation);
		Orientation = (SpriteOrientation)orientation;

		SerializeValue(ar, "additive", ref Additive);
		SerializeValue(ar, "visible", ref Visible);
		if ((ar.Mode == .Write) || (ar.Version >= 2))
		{
			SerializeValue(ar, "atlas", ref Atlas.Id);
			Sedulous.Core.Serialization.Serialize(ar, "frame", Frame);
			SerializeValue(ar, "pivot", ref Pivot);
		}
		if ((ar.Mode == .Write) || (ar.Version >= 3)) // older records draw before tonemap
			SerializeValue(ar, "postTonemap", ref PostTonemap);
		if ((ar.Mode == .Write) || (ar.Version >= 4)) // older records are unturned
			SerializeValue(ar, "roll", ref Roll);
	}
}
