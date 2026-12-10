using System;
using Sedulous.Audio.Pipeline;
using Sedulous.Editor.Core;
using Sedulous.Editor.App;

namespace Sedulous.Editor.Audio;

/// What AudioEditor.Register added, for Unregister to take back.
struct AudioEditorRegistration
{
	public uint64 ClipPage = 0;
	public uint64 CuePage = 0;
	public uint64 BusLayoutPage = 0;
	/// The clip thumbnail generator while registered (the service owns it).
	public AudioClipThumbnailGenerator Thumbnails = null;
	public bool Registered = false;

	public this() {}
}

/// The audio editor's composition: the asset serializables, the clip, sound cue and bus layout
/// pages, the sound files' import preview, the clip thumbnails when the context has a thumbnail
/// service, and the game audio preference.
static class AudioEditor
{
	/// A page asks `services` (borrowed: the editor's, or a test's, which outlives the context) for
	/// its services when it is made (the window exists by then). What it added, for Unregister.
	public static AudioEditorRegistration Register(EditorContext context, AssetPageServicesSource services)
	{
		AudioPipeline.RegisterAll();
		AudioEditorSerializables.Register();
		var added = AudioEditorRegistration();
		added.ClipPage = context.Pages.Register(new AudioClipPageFactory(services));
		added.CuePage = context.Pages.Register(new SoundCuePageFactory(services));
		added.BusLayoutPage = context.Pages.Register(new AudioBusLayoutPageFactory(services));
		context.ImportPreviews.Register(new SoundFilePreviewFactory(typeof(AudioClipAsset), services));
		if (context.Thumbnails != null)
		{
			added.Thumbnails = new AudioClipThumbnailGenerator();
			context.Thumbnails.RegisterGenerator(added.Thumbnails);
		}
		GameAudioEditorSettings.Register(context, services);
		added.Registered = true;
		return added;
	}

	/// Takes back what Register added: the pages, the import preview, the thumbnails (clips fall
	/// back to their icon) and the Game audio preference.
	public static void Unregister(EditorContext context, AudioEditorRegistration added)
	{
		if (!added.Registered)
			return;
		context.RemovePageFactory(added.ClipPage);
		context.RemovePageFactory(added.CuePage);
		context.RemovePageFactory(added.BusLayoutPage);
		context.ImportPreviews.Remove(typeof(AudioClipAsset));
		if ((added.Thumbnails != null) && (context.Thumbnails != null))
			context.Thumbnails.RemoveGenerator(added.Thumbnails);
		context.RemoveEditorSettingsContribution(GameAudioEditorSettings.cCategory);
	}
}
