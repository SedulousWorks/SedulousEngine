using System;
using Sedulous.Audio;

namespace Sedulous.Engine.DefaultApp.Tests;

/// The application plays audio through the active backend, and registers miniaudio for itself when
/// nothing registered one, taking it out again as it shuts down; one registered before it stays.
class AudioBackendRegistrationTests
{
	private static void RunApplication(delegate void() whileRunning)
	{
		let host = scope StubHost();
		let app = scope DefaultApplication();
		app.Configure(host);
		host.Subsystems.Startup();
		app.OnStartup(host);
		whileRunning();
		host.Subsystems.Shutdown();
		app.OnShutdown(host);
		host.Subsystems.Dispose();
	}

	[Test]
	public static void WithNoBackendTheApplicationRegistersMiniaudioUntilItShutsDown()
	{
		// The suite's backend, out of the way.
		Test.Assert(MiniaudioAudioBackend.Unregister());
		defer MiniaudioAudioBackend.Register();
		Test.Assert(AudioBackends.Active == null);

		RunApplication(scope () =>
			{
				Test.Assert(AudioBackends.Active != null, "the application registered one");
				Test.Assert(AudioBackends.Active.Id == MiniaudioAudioBackend.Id);
			});
		Test.Assert(AudioBackends.Active == null, "and took it out again");
	}

	[Test]
	public static void ABackendRegisteredBeforeTheApplicationStays()
	{
		Test.Assert(AudioBackends.Active.Id == MiniaudioAudioBackend.Id); // the suite's
		RunApplication(scope () => { Test.Assert(AudioBackends.Active.Id == MiniaudioAudioBackend.Id); });
		Test.Assert(AudioBackends.Active != null, "not the application's to take out");
		Test.Assert(AudioBackends.Active.Id == MiniaudioAudioBackend.Id);
	}
}
