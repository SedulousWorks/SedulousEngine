using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.Serialization;
using Sedulous.Runtime;
using Sedulous.Settings;
using Sedulous.Engine.Project;

namespace Sedulous.Engine.Project.Tests;

/// The fixture plugin's settings: one asset, a list of them, and a value that is no asset.
[Reflect(.All)]
class LampSettings : ISerializable
{
	[Setting("Bulb", "BulbAsset", "(none)", "Lamp")]
	public Guid BulbId = .();
	[Setting("Shades", "ShadeAsset", "(none)", "Lamp")]
	public List<Guid> ShadeIds = new .() ~ delete _;
	[Setting("Brightness", "Lamp")]
	public uint32 Brightness = 3;

	public void Serialize(ISerializer ar)
	{
		SerializeValue(ar, "bulbId", ref BulbId);
		ar.Key("shadeIds");
		SerializeList(ar, ShadeIds);
		SerializeValue(ar, "brightness", ref Brightness);
	}
}

/// The fixture plugin's part, which reads its settings as it loads.
class LampPart : PluginPart
{
	public LampSettings Settings;

	public override StringView PluginId => "lamp";
	public override PluginPartKind Kind => .Engine;
	public override void Load(PluginContext context) { Settings = context.Settings<LampSettings>(); }
	public override void Unload(PluginContext context) { Settings = null; }
}

/// The assets settings name: those of the plugins a host loaded, each with the plugin's id. A
/// plugin the host did not load names nothing here, as its settings are bytes no type reads.
class SettingAssetTests
{
	[Test]
	public static void TheAssetsALoadedPluginsSettingsNameEachWithItsPluginsId()
	{
		let lamp = scope LampPart();
		let xml = PluginsListTests.Manifest("lamp", "Linux64");
		defer delete xml;
		let subsystems = scope SubsystemManager();
		let host = scope PluginHost(subsystems, .Mcp, "0.1.0", "Linux64");
		Test.Assert(host.AddLinked(xml, scope PluginPart[](lamp)) case .Ok);

		let plugins = scope List<String>();
		let keys = scope List<String>();
		let ids = scope List<Guid>();
		defer { ClearAndDeleteItems!(plugins); ClearAndDeleteItems!(keys); }
		void Walk()
		{
			ClearAndDeleteItems!(plugins);
			ClearAndDeleteItems!(keys);
			ids.Clear();
			SettingFields.ForEachPluginAsset(host, scope [&] (plugin, key, id) =>
				{
					plugins.Add(new .(plugin));
					keys.Add(new .(key));
					ids.Add(id);
				});
		}

		// Not loaded: nothing.
		Walk();
		Test.Assert(ids.IsEmpty);

		// Loaded, with an asset and a list of two beside a nil entry; the value that is no asset is
		// not named.
		let entries = scope List<EnabledPlugin>();
		defer { ClearAndDeleteItems!(entries); }
		let entry = new EnabledPlugin();
		entry.Id.Set("lamp");
		entries.Add(entry);
		host.Load((Span<EnabledPlugin>)entries, scope .());
		Test.Assert(lamp.Settings != null);
		var rng = Sedulous.Core.Random(9);
		let bulb = Guid.Generate(ref rng);
		let shadeA = Guid.Generate(ref rng);
		let shadeB = Guid.Generate(ref rng);
		lamp.Settings.BulbId = bulb;
		lamp.Settings.ShadeIds.Add(shadeA);
		lamp.Settings.ShadeIds.Add(.());
		lamp.Settings.ShadeIds.Add(shadeB);

		Walk();
		Test.Assert(ids.Count == 3, scope $"{ids.Count} named");
		Test.Assert((plugins[0] == "lamp") && (keys[0] == "bulbId") && (ids[0] == bulb));
		Test.Assert((keys[1] == "shadeIds") && (ids[1] == shadeA));
		Test.Assert((keys[2] == "shadeIds") && (ids[2] == shadeB));

		host.Unload();
		Walk();
		Test.Assert(ids.IsEmpty, "unloaded: nothing");
	}
}
