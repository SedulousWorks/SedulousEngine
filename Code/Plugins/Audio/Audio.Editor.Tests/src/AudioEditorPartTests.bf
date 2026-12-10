using System;
using Sedulous.Audio.Pipeline;
using Sedulous.Editor.Core;
using Sedulous.Editor.App;

namespace Sedulous.Editor.Audio.Tests;

/// The audio editor's registration, which the Editor part runs as the plugin loads: the clip, sound
/// cue and bus layout pages, the sound files' import preview and the Game audio preference; and its
/// unregistration, as the plugin unloads, which takes every one back.
static class AudioEditorPartTests
{
	private static bool HasPreference(EditorContext context)
	{
		for (let contribution in context.EditorSettingsContributions)
		{
			if (contribution.Category == GameAudioEditorSettings.cCategory)
				return true;
		}
		return false;
	}

	[Test]
	public static void WhatTheAudioEditorAddsGoesWhenItIsUnregistered()
	{
		let none = scope AssetPageServicesSource();
		let context = scope EditorContext();
		let added = AudioEditor.Register(context, none);
		Test.Assert(context.Pages.FindFactory(typeof(AudioClipAsset)) != null);
		Test.Assert(context.Pages.FindFactory(typeof(SoundCueAsset)) != null);
		Test.Assert(context.Pages.FindFactory(typeof(AudioBusLayoutAsset)) != null);
		Test.Assert(context.ImportPreviews.Find(typeof(AudioClipAsset)) != null);
		Test.Assert(HasPreference(context));

		AudioEditor.Unregister(context, added);
		Test.Assert(context.Pages.FindFactory(typeof(AudioClipAsset)) == null);
		Test.Assert(context.Pages.FindFactory(typeof(SoundCueAsset)) == null);
		Test.Assert(context.Pages.FindFactory(typeof(AudioBusLayoutAsset)) == null);
		Test.Assert(context.ImportPreviews.Find(typeof(AudioClipAsset)) == null);
		Test.Assert(!HasPreference(context));
	}
}
