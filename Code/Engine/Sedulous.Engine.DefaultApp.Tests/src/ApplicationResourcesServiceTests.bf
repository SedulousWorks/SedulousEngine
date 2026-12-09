using System;
using Sedulous.Resource;

namespace Sedulous.Engine.DefaultApp.Tests;

/// The application offers its subsystems its current resource manager (the audio subsystem reads
/// the project's bus layout through it), from Configure until it shuts down.
class ApplicationResourcesServiceTests
{
	[Test]
	public static void TheApplicationOffersItsResourcesUntilItShutsDown()
	{
		let host = scope StubHost();
		let app = scope DefaultApplication();
		app.Configure(host);
		host.Subsystems.Startup();
		app.OnStartup(host);
		let service = host.Subsystems.GetService<ApplicationResources>();
		Test.Assert(service != null);
		Test.Assert(service.Get() === app.Resources);
		host.Subsystems.Shutdown();
		app.OnShutdown(host);
		Test.Assert(host.Subsystems.GetService<ApplicationResources>() == null);
		host.Subsystems.Dispose();
	}
}
