using System;
using System.Collections;
using Sedulous.Core.Serialization;
using Sedulous.Geometry;
using Sedulous.Materials;
using Sedulous.Resource;
using Sedulous.RHI;
using Sedulous.Scene;

using Sedulous.Core;

namespace Particles;

/// What a particle effect's player last asked of it.
enum ParticlePlayRequest : uint8
{
	/// Nothing yet: the component's AutoPlay decides.
	None,
	Play,
	Stop
}

/// Attaches a particle effect to an entity.
///
/// TWO ways in. Code hands over an effect it owns, which is what a sample or a test does.
/// Authoring binds a cooked one by id, and the component then CLONES it: two entities running
/// the same effect must not share live particle state, and a clone is what keeps their
/// emitters independent.
///
/// The instance, the clone and the caches are OWNED BY THE MANAGER, because a component is a
/// struct in a packed pool and cannot own heap data.
[SerializableComponent("particle_effect", 4, 1)] // v2: AutoPlay, a v1 record plays; v3: SizeScale; v4: PostTonemap
[DisplayName("Particle Effect")]
[Category("Effects")]
[Scriptable]
[Description("Plays a particle effect at the entity: billboards, trails, meshes or lights.")]
struct ParticleEffectComponent : ISerializable, IComponentResources
{
	/// BORROWED on the code path, and the clone below on the authored one. Code only; a script
	/// sets the asset.
	[Hidden]
	public ParticleEffect Effect = null;
	/// The runtime simulation, created when an effect attaches.
	[Hidden]
	public ParticleEffectInstance Instance = null;

	/// The billboard atlas, BORROWED. Null draws the renderer's soft dot.
	[Hidden]
	public TextureViewHandle Texture = .Invalid;

	/// A mesh mode system draws this per particle through the instanced mesh path. The
	/// COMPONENT's mesh wins over the effect's, which is what makes it a per placement
	/// override.
	[Scriptable]
	public Ref<StaticMesh> Mesh = .(Guid());
	[Scriptable]
	public Ref<Material> Material = .(Guid());
	[Scriptable]
	public float MeshScale = 1.0f;
	/// How large this placement draws its particles against the effect's own sizes: one hit
	/// effect, scaled up on a large target and down on a small one, without a second asset.
	/// Billboards, mesh particles and trail widths alike; where they go is the emitter's.
	[Scriptable]
	[Description("How large this placement draws its particles, against the effect's own sizes.")]
	public float SizeScale = 1.0f;

	/// A light mode system adds a point light per particle, capped, so particles illuminate
	/// what is around them. The intensity scales with the particle's alpha, so a light fades
	/// out with the particle rather than snapping off; the range is per emitter.
	[Scriptable]
	public float LightIntensity = 4.0f;
	[Scriptable]
	public float LightRange = 4.0f;

	[Scriptable]
	public bool Visible = true;
	/// Billboards and trails drawn after tonemap, in their authored colours, sorted among the
	/// Post Tonemap sprites (a board's effects over pictures that keep their painted colours).
	/// Still hidden behind the scene. Mesh systems keep their material's pass, and a distorting
	/// system its own.
	[Scriptable, DisplayName("Post Tonemap"), Description("Draws the billboards and trails after tone mapping, in their authored colours, sorted with the Post Tonemap sprites. Still hidden behind the scene.")]
	public bool PostTonemap = false;

	/// Emits as soon as the effect attaches. Off, it waits for play: an attack's effect that
	/// starts idle.
	[Scriptable]
	[Description("Emits as soon as the effect loads. Off, it waits for play.")]
	public bool AutoPlay = true;
	/// What play, stop or restart last asked for (runtime only). Kept so that a call made before
	/// the effect attaches (from a behavior's start) or across a re-attach (a reload) still holds.
	[Hidden]
	public ParticlePlayRequest PlayRequest = .None;

	// ---- the cooked path ----

	[Scriptable]
	public Ref<ParticleEffectResource> EffectAsset = .(Guid());
	/// This component's OWN clone, which the instance simulates.
	[Hidden]
	public ParticleEffect OwnedEffect = null;
	/// What the clone was made from, compared by reference so a pick or a reload re attaches.
	[Hidden]
	public ParticleEffectResource AttachedResource = null;
	/// Keeps AttachedResource loaded while it is attached from EffectAsset (the extract reads it
	/// every frame), whatever EffectAsset names meanwhile; null when attached otherwise.
	[Hidden]
	public ResourceHold AttachedHold = null;

	/// Runtime scratch, never serialized: the resolved per system materials, refreshed at
	/// extract so a mesh system's render data can borrow a stable per submesh array for the
	/// frame. This mirrors the mesh component's own material cache, and for the same reason: a
	/// late cook heals rather than staying null until the scene is reopened.
	[Hidden]
	public List<List<Material>> EffectMaterialCache = null;

	public this() {}

	public void ResolveResources(ResourceManager manager) mut
	{
		EffectAsset.Bind(manager);
		Mesh.Bind(manager);
		Material.Bind(manager);
	}

	/// The references and the tunables persist. The live instance, the clone and the raw view
	/// are runtime only.
	public void Serialize(ISerializer ar) mut
	{
		SerializeValue(ar, "effect", ref EffectAsset.Id);
		SerializeValue(ar, "mesh", ref Mesh.Id);
		SerializeValue(ar, "material", ref Material.Id);
		SerializeValue(ar, "meshScale", ref MeshScale);
		SerializeValue(ar, "lightIntensity", ref LightIntensity);
		SerializeValue(ar, "lightRange", ref LightRange);
		SerializeValue(ar, "visible", ref Visible);
		if ((ar.Mode == .Write) || (ar.Version >= 2)) // a v1 record reads as playing
			SerializeValue(ar, "autoPlay", ref AutoPlay);
		if ((ar.Mode == .Write) || (ar.Version >= 3)) // older records draw the effect's sizes
			SerializeValue(ar, "sizeScale", ref SizeScale);
		if ((ar.Mode == .Write) || (ar.Version >= 4)) // older records draw before tonemap
			SerializeValue(ar, "postTonemap", ref PostTonemap);
	}

	/// A fresh instance emits; this stops it when the player asked it to, or when nothing has
	/// been asked and the component does not play on its own.
	public void HoldUnlessPlaying()
	{
		let play = (PlayRequest == .Play) || ((PlayRequest == .None) && AutoPlay);
		if (!play && (Instance != null))
			Instance.Stop();
	}
}
