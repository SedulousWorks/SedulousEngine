using System;
using Sedulous.Audio.Resource;
using Sedulous.Engine.Domain;
using Sedulous.Resource;

namespace Sedulous.Engine.Audio;

/// The audio domain the plugin adds to the engine composition: the resource libraries it brings
/// (the clip's, the cue's and the bus layout's factories, and the sound sequence track). Its scene
/// managers come through the plugin's scene contributions. Built on first use, so no static
/// initialisation order matters.
static class AudioDomain
{
	public static DomainModule Module => sModule ?? (sModule = new .("audio", null,
		new .(
			AudioResources.Module,
			AudioSequenceTracks.Module)));
	private static DomainModule sModule ~ delete _;
}
