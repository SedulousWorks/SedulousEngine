using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.RHI;
using Sedulous.RHI.TestSupport;
using Sedulous.RHI.Vulkan;
using Sedulous.Runtime;
using Sedulous.Shaders;
using Sedulous.VFS;

namespace Particles.Tests;

/// A real Vulkan device and the engine's own shaders, the particle plugin's among them.
///
/// SKIPS rather than fails where there is no device or no shader directory: a box without a GPU
/// has not answered the question wrongly.
class ParticleProbeFixture
{
	/// The data root with the official plugins' data laid over it (their packages beside it in the
	/// checkout), as a host's data mount reads it: the particle shaders are in its package.
	public LayeredFileSystem DataMount ~ delete _;
	public IBackend Backend;
	public IDevice Device;
	public ShaderSystemHost Host ~ delete _;

	public bool Ready { get; private set; }

	public this()
	{
		if (!(VulkanRhi.CreateBackend(false) case .Ok(let backend)))
			return;
		Backend = backend;

		Device = RhiTestSupport.MakeTestDevice(Backend);
		if (Device == null)
			return;

		let dataRoot = scope String();
		FindDataRoot(dataRoot);
		if (dataRoot.IsEmpty)
			return;
		DataMount = new LayeredFileSystem(new NativeFileSystem(dataRoot), "the data root");
		{
			let plugins = scope List<PluginDataFolder>();
			defer { ClearAndDeleteItems!(plugins); }
			PluginPackages.FindSourcePluginDataFolders(PathParent(dataRoot, .. scope .()), plugins);
			for (let plugin in plugins)
				DataMount.AddLayer(plugin.Id, new NativeFileSystem(plugin.Folder)).IgnoreError();
		}

		Host = new ShaderSystemHost();
		if (Host.Initialize(Device, DataMount) case .Err)
			return;

		Ready = true;
	}

	public ~this()
	{
		if (Host != null)
			Host.Shutdown();

		if (Device != null)
			Device.Destroy();
		if (Backend != null)
		{
			Backend.Destroy();
			delete Backend;
		}
	}

	public ShaderSystem Shaders => Host.System;
}
