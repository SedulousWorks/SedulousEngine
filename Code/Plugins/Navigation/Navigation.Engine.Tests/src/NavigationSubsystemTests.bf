using System;
using Sedulous.Runtime;
using Sedulous.Scene;
using Sedulous.Engine.Scene;
using internal Sedulous.Engine.Navigation;

namespace Sedulous.Engine.Navigation.Tests;

/// The subsystem a run gets with the plugin: it watches every scene for the debug overlay, the ones
/// already live when it joins (the plugin enabled after they were made) included.
static class NavigationSubsystemTests
{
	[Test]
	public static void JoiningARunningHostItWatchesTheScenesAlreadyLiveAndLetsADestroyedOneGo()
	{
		let context = scope SubsystemManager();
		let scenes = context.AddSubsystem<SceneSubsystem>();
		let sceneManager = scope SceneManager();
		scenes.RegisterManager(sceneManager);
		context.Startup();
		defer context.Dispose();

		let live = sceneManager.CreateScene("live");
		let navigation = context.AddSubsystem<NavigationSubsystem>();
		Test.Assert(navigation.WatchedSceneCount == 1, "the scene made before it joined");
		let later = sceneManager.CreateScene("later");
		Test.Assert(navigation.WatchedSceneCount == 2);

		sceneManager.DestroyScene(live);
		Test.Assert(navigation.WatchedSceneCount == 1);
		sceneManager.DestroyScene(later);
		Test.Assert(navigation.WatchedSceneCount == 0);
		context.RemoveSubsystem<NavigationSubsystem>();
	}
}
