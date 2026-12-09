using System;
using Sedulous.Audio;

namespace Sedulous.Engine.DefaultApp.Tests;

/// The backend this suite's audio engines play through, registered as its plugin's part would be.
[AlwaysInclude]
static class SuiteAudioBackend
{
	static this() { MiniaudioAudioBackend.Register(); }
}
