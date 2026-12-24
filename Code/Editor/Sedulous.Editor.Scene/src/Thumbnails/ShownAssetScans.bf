using System;
using System.Collections;
using Sedulous.Content;
using Sedulous.Resource;
using Sedulous.Editor.Core;
using Sedulous.Editor.Project;

namespace Sedulous.Editor.Scene;

/// The assets a scene's or a prefab's thumbnail shows, as the export's reference scan finds them
/// (the document loaded into a scratch scene, its prefabs spawned, nothing bound or built),
/// remembered per document version, since a scan loads the whole document. One per generator.
class ShownAssetScans
{
	private class Scan
	{
		/// The document's hash when it was scanned.
		public uint64 Document;
		public List<Guid> Assets = new .() ~ delete _;
	}

	private Dictionary<Guid, Scan> mScans = new .() ~ DeleteDictionaryAndValues!(_);

	/// Appends what `instance` shows to `outIds`, scanning it again only when it changed. With no
	/// project or no scanner wired, it shows nothing.
	public void Collect(EditorContext context, Instance instance, List<Guid> outIds)
	{
		let document = ThumbnailStaging.DocumentHash(instance);
		Scan known = null;
		if (!mScans.TryGetValue(instance.Id, out known) || (known.Document != document))
		{
			if (known == null)
			{
				known = new Scan();
				mScans[instance.Id] = known;
			}
			known.Document = document;
			known.Assets.Clear();
			if ((context != null) && (context.Project != null) && (context.SceneRefScanner != null))
			{
				let references = scope SceneReferences(); // the prefabs' contents are spawned into the scan already
				context.SceneRefScanner(instance, context.Project.SourceDb, references);
				known.Assets.AddRange(references.Resources);
			}
		}
		outIds.AddRange(known.Assets);
	}

	/// Whether the thumbnail waits for the cook: those of what it shows the cook has not made yet
	/// (none while a cook runs, which settles them) are asked for, since a thumbnail drawn now
	/// would miss them and stay so; it is drawn when the cook finishes.
	public bool WaitForUncooked(EditorContext context, Instance instance)
	{
		if (context == null)
			return false;
		let shown = scope List<Guid>();
		Collect(context, instance, shown);
		let waiting = scope List<Guid>();
		for (let id in shown)
		{
			if (context.WaitsForCook(id))
				waiting.Add(id);
		}
		if (waiting.IsEmpty)
			return false;
		context.RequestCookFor(waiting);
		return true;
	}

	/// Whether the thumbnail waits for what the shown assets' builds bound in turn that the cook
	/// has not made yet: references only a product names (a terrain's splat weights), which no
	/// scan of the document finds and which appear only once the stage has bound it. Asked for
	/// as the shown assets are, and the thumbnail drawn when the cook finishes.
	public bool WaitForRevealed(EditorContext context, Instance instance, ResourceManager resources)
	{
		if (context == null)
			return false;
		let shown = scope List<Guid>();
		Collect(context, instance, shown);
		let unresolved = scope List<Guid>();
		resources.CollectUnresolvedUnder(shown, unresolved);
		let waiting = scope List<Guid>();
		for (let id in unresolved)
		{
			if (context.WaitsForCook(id))
				waiting.Add(id);
		}
		if (waiting.IsEmpty)
			return false;
		context.RequestCookFor(waiting);
		return true;
	}
}
