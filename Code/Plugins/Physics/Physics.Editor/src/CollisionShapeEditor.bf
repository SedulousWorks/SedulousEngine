using System;
using Sedulous.Physics.Pipeline;
using Sedulous.Editor.Core;
using Sedulous.Editor.App;

namespace Sedulous.Editor.Physics;

/// The collision shape editor's composition: the asset serializables, its page and its
/// thumbnail generator when the context has a thumbnail service.
static class CollisionShapeEditor
{
	/// The thumbnail generator while registered (the service owns it).
	private static CollisionThumbnailGenerator sThumbnails = null;

	/// A page asks `services` (borrowed: the editor's, or a test's, which outlives the context) for
	/// its services when it is made (the window exists by then). The factory's key, for Unregister.
	public static uint64 Register(EditorContext context, AssetPageServicesSource services)
	{
		PhysicsPipeline.RegisterAll();
		let key = context.Pages.Register(new CollisionShapeEditorPageFactory(services));
		if ((context.Thumbnails != null) && (sThumbnails == null))
		{
			sThumbnails = new CollisionThumbnailGenerator();
			context.Thumbnails.RegisterSceneGenerator(sThumbnails);
		}
		return key;
	}

	/// Removes the page factory `key` names and the thumbnail generator: collision shapes fall back
	/// to their icon.
	public static void Unregister(EditorContext context, uint64 key)
	{
		context.RemovePageFactory(key);
		if ((sThumbnails != null) && (context.Thumbnails != null))
			context.Thumbnails.RemoveSceneGenerator(sThumbnails);
		sThumbnails = null;
	}
}
