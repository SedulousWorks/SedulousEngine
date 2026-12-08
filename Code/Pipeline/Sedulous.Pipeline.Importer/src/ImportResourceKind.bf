using System;
using System.Collections;

namespace Sedulous.Pipeline.Importer;

/// What kind of asset an import plan entry would create, which is how the review dialog groups
/// them. The built-in kinds are named here; others are registered (ImportResourceKinds: a
/// plugin's part of a model import) and take values from FirstRegistered up, which differ between
/// runs, so a stored plan names a registered kind by its id.
enum ImportResourceKind : uint8
{
	case Texture = 0;
	case Material = 1;
	case Mesh = 2;
	case Skeleton = 3;
	case AnimationClip = 4;
	// 5 was a model's collision shapes, a kind physics registers now
	// (ImportResourceKinds.cFormerCollisionKindId); a stored plan's 5 reads as that.
	/// A single asset importer's one product, being a texture, an image, audio, a font, and so
	/// on: the whole file is the resource.
	case Asset = 6;
	/// The first value a registered kind takes.
	case FirstRegistered = 32;
}

extension ImportResourceKind
{
	/// The heading the review dialog puts this group under.
	public StringView Label
	{
		get
		{
			switch (this)
			{
			case .Texture: return "Textures";
			case .Material: return "Materials";
			case .Mesh: return "Meshes";
			case .Skeleton: return "Skeleton";
			case .AnimationClip: return "Animation Clips";
			case .Asset: return "Asset";
			default:
			}
			if (let info = ImportResourceKinds.Info(this))
				return info.Label;
			return "Resources";
		}
	}

	/// One resource of this kind, as a heading over it says ("Material", "Animation clip").
	public StringView ItemName
	{
		get
		{
			switch (this)
			{
			case .Texture: return "Texture";
			case .Material: return "Material";
			case .Mesh: return "Mesh";
			case .Skeleton: return "Skeleton";
			case .AnimationClip: return "Animation clip";
			case .Asset: return "Asset";
			default:
			}
			if (let info = ImportResourceKinds.Info(this))
				return info.Name;
			return "Resource";
		}
	}
}

/// A registered kind: its id (stable, stored), how a heading over its parts reads ("Collision")
/// and what one of them is called ("Collision shape").
class ImportResourceKindInfo
{
	public ImportResourceKind Kind = .FirstRegistered;
	public String Id = new .() ~ delete _;
	public String Label = new .() ~ delete _;
	public String Name = new .() ~ delete _;
	/// Registered now; an unregistered kind keeps its value for the run.
	public bool Live = true;
}

/// The kinds registered beside the built-in ones.
static class ImportResourceKinds
{
	/// The id a stored plan's kind 5 (from before the collision shapes were registered) reads as.
	public const String cFormerCollisionKindId = "physics.collision";

	/// Every kind registered this run, in the order first registered.
	private static List<ImportResourceKindInfo> sKinds = new .() ~ DeleteContainerAndItems!(_);

	/// Registers the kind `id`, or returns it when it is registered already (its label and name
	/// replaced). Its value stays the same for the run, unregistered or not.
	public static ImportResourceKind Register(StringView id, StringView label, StringView name)
	{
		for (let info in sKinds)
		{
			if (info.Id == id)
			{
				info.Label.Set(label);
				info.Name.Set(name);
				info.Live = true;
				return info.Kind;
			}
		}
		let info = new ImportResourceKindInfo();
		info.Kind = (ImportResourceKind)((int)ImportResourceKind.FirstRegistered + sKinds.Count);
		info.Id.Set(id);
		info.Label.Set(label);
		info.Name.Set(name);
		sKinds.Add(info);
		return info.Kind;
	}

	/// Removes `id` from the kinds shown (its value stays reserved); false when it is not there.
	public static bool Unregister(StringView id)
	{
		for (let info in sKinds)
		{
			if ((info.Id == id) && info.Live)
			{
				info.Live = false;
				return true;
			}
		}
		return false;
	}

	/// The kind registered as `id`; false when none is.
	public static bool Find(StringView id, out ImportResourceKind outKind)
	{
		for (let info in sKinds)
		{
			if ((info.Id == id) && info.Live)
			{
				outKind = info.Kind;
				return true;
			}
		}
		outKind = .Asset;
		return false;
	}

	/// The registered kind `kind`, or null (a built-in kind, or one unregistered).
	public static ImportResourceKindInfo Info(ImportResourceKind kind)
	{
		for (let info in sKinds)
		{
			if (info.Kind == kind)
				return info.Live ? info : null;
		}
		return null;
	}

	/// The registered kinds, in the order they were first registered, appended.
	public static void Registered(List<ImportResourceKind> outKinds)
	{
		for (let info in sKinds)
		{
			if (info.Live)
				outKinds.Add(info.Kind);
		}
	}

	/// Every kind a plan may hold, in the order the import window shows them, appended: the
	/// built-in ones, then the registered ones, then a single-asset import's.
	public static void InOrder(List<ImportResourceKind> outKinds)
	{
		outKinds.Add(.Mesh);
		outKinds.Add(.Material);
		outKinds.Add(.Texture);
		outKinds.Add(.Skeleton);
		outKinds.Add(.AnimationClip);
		Registered(outKinds);
		outKinds.Add(.Asset);
	}
}
