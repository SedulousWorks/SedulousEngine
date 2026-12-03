using System;
using Sedulous.Content;
using Sedulous.Core.IO;
using Sedulous.Core.Serialization;
using Sedulous.Engine.Composition;
using Sedulous.Engine.DefaultApp;
using Sedulous.Engine.Domain;
using Sedulous.Engine.DefaultApp.Tests.FactoriesProbe;
using Sedulous.Resource;
using Sedulous.Runtime;
using Sedulous.VFS;

namespace Sedulous.Engine.DefaultApp.Tests.FactoriesProbe
{
	/// The probe plugin's record: what its factory builds from.
	[Serializable]
	class ProbeRecord
	{
		public int32 Value;
	}

	[SerializableRegistry]
	static class ProbeSerializables
	{
	}

	/// The probe plugin's product, counted as it goes.
	class ProbeProduct
	{
		public static int Destroyed;

		public ~this()
		{
			Destroyed++;
		}
	}

	class ProbeFactory : IResourceFactory
	{
		public uint64 ProductTypeId => ResourceManager.ProductTypeIdOf<ProbeProduct>();
		public Type CookedType => typeof(ProbeRecord);
		public Object Create(ResourceManager manager, Instance instance) => new ProbeProduct();
	}

	/// The probe plugin's Engine part: it adds its domain, whose one resource module has the
	/// probe's factory.
	class FactoriesProbePart : PluginPart
	{
		/// The domain borrows the module, so both live for the process, as a plugin's would.
		private static ResourceModule sResources = new .("factories_probe", => RegisterTypes,
			new ResourceFactoryDesc[](ResourceFactoryDesc.ByDefault<ProbeProduct, ProbeRecord, ProbeFactory>())) ~ delete _;
		private static DomainModule sDomain = new .("factories_probe", null, new ResourceModule[](sResources)) ~ delete _;
		/// The host borrows its linked parts.
		public static FactoriesProbePart Part = new .() ~ delete _;

		public override StringView PluginId => "factories_probe";
		public override PluginPartKind Kind => .Engine;

		public override void Load(PluginContext context)
		{
			let services = context.Find<EnginePluginServices>();
			Test.Assert(services != null);
			Test.Assert(services.AddDomain(sDomain));
		}

		private static void RegisterTypes() => ProbeSerializables.RegisterAll();
	}
}

namespace Sedulous.Engine.DefaultApp.Tests
{
	/// A plugin's resource factories follow its domain: one that loads after the manager exists
	/// (as every player's does) has them as it loads, and one that unloads takes them, and what
	/// they made, with it.
	class PluginFactoriesTests
	{
		/// Loads the probe plugin into a fresh plugin host of `app`'s.
		private static void LoadProbe(DefaultApplication app)
		{
			let plugins = app.CreatePluginHost(.Player);
			Test.Assert(plugins != null);
			let manifest = scope PluginManifest();
			manifest.Id.Set("factories_probe");
			manifest.Version.Set("0.1.0");
			manifest.EngineVersion.Set("0.1");
			let part = new PluginManifestPart();
			part.Kind.Set("Engine");
			manifest.Parts.Add(part);
			let platform = new PluginPlatform();
			platform.Platform.Set(PluginHost.HostPlatform);
			manifest.Platforms.Add(platform);
			PluginPart[1] parts = .(FactoriesProbePart.Part);
			Test.Assert(plugins.AddLinked(manifest.Write(.. scope .()), parts) case .Ok);
			let report = scope PluginLoadReport();
			plugins.Load(scope StringView[]("factories_probe"), report);
			Test.Assert(report.Loaded.Count == 1, (report.Refused.Count > 0) ? report.Refused[0].Reason : "");
		}

		/// The player makes its manager and factories at startup and loads the project's plugins
		/// after, so a plugin's factories that came only with the startup set were never there: its
		/// resources failed to bind in every exported game.
		[Test]
		public static void APluginLoadedAfterTheManagerBringsItsFactoriesAndUnloadingTakesThemAndWhatTheyMade()
		{
			let root = "scratch_defaultapp_plugin_factories";
			RemoveDirectoryRecursive(root);
			CreateDirectory(root);
			defer RemoveDirectoryRecursive(root);
			ProbeSerializables.RegisterAll();
			let mount = scope NativeFileSystem(root);
			SerializerFactory serializers = new (stream, mode) => new BinarySerializerContext(stream, mode);
			defer delete serializers;
			let database = scope ContentDatabase(mount, serializers, "asset");
			let resources = scope ResourceManager(database, null);
			let host = scope StubHost();
			let app = scope DefaultApplication();
			app.Configure(host);
			app.AttachResourceManager(resources, host);
			let engineFactories = resources.FactoryCount;
			let productId = ResourceManager.ProductTypeIdOf<ProbeProduct>();
			Test.Assert(!resources.HasFactory(productId));

			LoadProbe(app);
			Test.Assert(resources.HasFactory(productId));
			Test.Assert(resources.FactoryCount == engineFactories + 1);

			let record = database.RootGroup.CreateInstance("probe", "Sedulous.Engine.DefaultApp.Tests.FactoriesProbe.ProbeRecord");
			Test.Assert(record != null);
			Test.Assert(record.WriteObject(scope ProbeRecord()) case .Ok);
			let product = resources.Bind<ProbeProduct>(record.Id);
			Test.Assert(product.Get != null);

			// Unloading the plugin takes its factory out before its code could go, and the product
			// with it.
			let destroyedBefore = ProbeProduct.Destroyed;
			app.DestroyPluginHost();
			Test.Assert(!resources.HasFactory(productId));
			Test.Assert(resources.FactoryCount == engineFactories);
			Test.Assert(product.Get == null);
			Test.Assert(ProbeProduct.Destroyed == destroyedBefore + 1);

			// Loaded again (the editor's Reload Project Plugins): the factory is back and the
			// product rebuilds.
			LoadProbe(app);
			Test.Assert(resources.HasFactory(productId));
			Test.Assert(resources.Bind<ProbeProduct>(record.Id).Get != null);
			app.DestroyPluginHost();
			app.AttachResourceManager(null, host);
			// The subsystems the app configured go while it is alive.
			host.Subsystems.Dispose();
		}

		/// A plugin loaded before there is a manager (the editor loads a project's plugins, then
		/// attaches its resources) is in the composition by then, and its factories come with the
		/// rest.
		[Test]
		public static void APluginLoadedBeforeTheManagerIsAttachedHasItsFactoriesOnceItIs()
		{
			let resources = scope ResourceManager(null);
			let host = scope StubHost();
			let app = scope DefaultApplication();
			app.Configure(host);
			LoadProbe(app);
			app.AttachResourceManager(resources, host);
			let productId = ResourceManager.ProductTypeIdOf<ProbeProduct>();
			Test.Assert(resources.HasFactory(productId));
			app.DestroyPluginHost();
			Test.Assert(!resources.HasFactory(productId));
			app.AttachResourceManager(null, host);
			host.Subsystems.Dispose();
		}
	}
}
