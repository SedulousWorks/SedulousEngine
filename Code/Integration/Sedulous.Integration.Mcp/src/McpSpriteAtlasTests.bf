using System;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Json;
using Sedulous.Mcp;
using Sedulous.Pipeline.Core;
using Sedulous.Pipeline.Importer;
using Sedulous.Pipeline.Registration;
using Sedulous.Editor.Project;
using Sedulous.Editor.Mcp;
using Sedulous.VFS;
using static Sedulous.Integration.Mcp.McpCalls;

namespace Sedulous.Integration.Mcp;

/// An agent brings in a sprite sheet's property list, reads the frames and sheet size the atlas
/// holds, authors its clips with sprite_atlas_edit and cooks it.
static class McpSpriteAtlasTests
{
	private const String cHeroSheet = """
		<?xml version="1.0" encoding="UTF-8"?>
		<plist version="1.0"><dict><key>frames</key><dict>
		<key>hero_run_1.png</key><dict><key>frame</key><string>{{0,0},{1,1}}</string>
		<key>offset</key><string>{0,0}</string><key>rotated</key><false/><key>sourceSize</key><string>{1,1}</string></dict>
		<key>hero_run_2.png</key><dict><key>frame</key><string>{{1,0},{1,1}}</string>
		<key>offset</key><string>{0,0}</string><key>rotated</key><false/><key>sourceSize</key><string>{1,1}</string></dict>
		<key>hero_run_10.png</key><dict><key>frame</key><string>{{0,1},{1,1}}</string>
		<key>offset</key><string>{0,0}</string><key>rotated</key><true/><key>sourceSize</key><string>{1,1}</string></dict>
		<key>hero_idle.png</key><dict><key>frame</key><string>{{1,1},{1,1}}</string>
		<key>offset</key><string>{0,0}</string><key>rotated</key><false/><key>sourceSize</key><string>{1,1}</string></dict>
		</dict><key>metadata</key><dict><key>format</key><integer>2</integer>
		<key>size</key><string>{2,2}</string><key>textureFileName</key><string>hero.png</string></dict></dict></plist>
		""";

	static JsonValue Which(StringView guid) => With(Obj(), "guid", guid);

	[Test]
	public static void AnAgentBringsInASpriteSheetAuthorsItsClipsAndCooksIt()
	{
		let dir = Scratch("mcp_sprites", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		let drop = Scratch("mcp_sprites_drop", .. scope .());
		defer RemoveDirectoryRecursive(drop);
		Test.Assert(CreateDirectory(drop));
		PipelineRegistration.RegisterPipelineTypes();
		defer PipelineRegistration.Teardown();
		let builders = scope BuilderRegistry();
		let importers = scope ImporterRegistry();
		PipelineRegistration.RegisterAllBuilders(builders, FindDataRoot(.. scope .()));
		PipelineRegistration.RegisterAllImporters(importers);
		let creators = scope AssetCreatorRegistry();
		PipelineRegistration.RegisterAllCreators(creators);

		let server = scope McpServer();
		AllowScratch(server);
		let logBuffer = scope EditorLogBuffer();
		let session = scope ProjectSession();
		let owner = scope ProjectOwner();
		let operations = scope InlineProjectOperations(session, builders, "", "");
		EngineTools.Register(server, session, builders, importers, creators, logBuffer, scope EngineToolPaths(), operations);
		ProjectOpenTools.Register(server, session, owner);

		let plist = PathJoin(drop, "hero.plist", .. scope .());
		Test.Assert(WriteFile(plist, .((uint8*)cHeroSheet.Ptr, cHeroSheet.Length)) case .Ok);
		// A 1x1 PNG, the smallest valid one.
		uint8[?] png = .(0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
			0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53,
			0xDE, 0x00, 0x00, 0x00, 0x0C, 0x49, 0x44, 0x41, 0x54, 0x08, 0xD7, 0x63, 0xF8, 0xCF, 0xC0, 0x00,
			0x00, 0x03, 0x01, 0x01, 0x00, 0x18, 0xDD, 0x8D, 0xB0, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E,
			0x44, 0xAE, 0x42, 0x60, 0x82);
		Test.Assert(WriteFile(PathJoin(drop, "hero.png", .. scope .()), .(&png[0], png.Count)) case .Ok);

		delete CallOk(server, "project_create", With(With(Obj(), "directory", dir), "name", "Sheets"));
		delete CallOk(server, "project_open", With(Obj(), "directory", dir));
		let imported = CallOk(server, "asset_import", With(Obj(), "source", plist));
		defer delete imported;
		let guid = scope String(imported.Get("guid").AsString());
		Test.Assert(!guid.IsEmpty);

		// The read: the sheet's frames, narrowed by a prefix, and no clips yet.
		let read = CallOk(server, "sprite_atlas_read", With(Which(guid), "framePrefix", "hero_run"));
		defer delete read;
		Test.Assert(read.Get("frames").Count == 3);
		Test.Assert(!read.Get("texture").IsNull);
		Test.Assert(read.Get("clips").Count == 0);
		Test.Assert(read.Get("sheetWidth").AsNumber() == 2.0);
		Test.Assert(read.Get("sheetHeight").AsNumber() == 2.0);

		// Clips by prefix (ordered by their numbers) and by name, with an event, and the scale.
		let editArgs = With(Which(guid), "pixelsPerUnit", 16);
		editArgs.Set("clips", JsonValue.Parse("""
			[{"name":"run","framePrefix":"hero_run_","secondsPerFrame":0.05,"events":[{"frame":1,"name":"step"}]},
			 {"name":"idle","frames":["hero_idle.png"],"loop":false}]
			"""));
		let edited = CallOk(server, "sprite_atlas_edit", editArgs);
		defer delete edited;
		Test.Assert(edited.Get("pixelsPerUnit").AsNumber() == 16.0);
		let run = edited.Get("clips").At(0);
		Test.Assert(run.Get("frames").At(0).AsString() == "hero_run_1.png");
		Test.Assert(run.Get("frames").At(2).AsString() == "hero_run_10.png");
		Test.Assert(run.Get("events").At(0).Get("name").AsString() == "step");
		Test.Assert(!edited.Get("clips").At(1).Get("loop").AsBool(true));
		Test.Assert(edited.Get("frames") == null, "the edit's answer leaves the frames out");

		// A clip naming a frame the sheet does not have refuses the call, and nothing is written.
		let refusedArgs = Which(guid);
		refusedArgs.Set("removeClips", JsonValue.Parse("[\"idle\"]"));
		refusedArgs.Set("clips", JsonValue.Parse("[{\"name\":\"jump\",\"frames\":[\"hero_jump.png\"]}]"));
		let refused = scope String();
		CallErr(server, "sprite_atlas_edit", refusedArgs, refused);
		Test.Assert(refused.Contains("Nothing was written"));
		let after = CallOk(server, "sprite_atlas_read", Which(guid));
		defer delete after;
		Test.Assert(after.Get("clips").Count == 2);

		// Removed by name, then the project cooks.
		let removeArgs = Which(guid);
		removeArgs.Set("removeClips", JsonValue.Parse("[\"idle\"]"));
		let removed = CallOk(server, "sprite_atlas_edit", removeArgs);
		defer delete removed;
		Test.Assert(removed.Get("clips").Count == 1);
		let cooked = CallOk(server, "asset_cook", Obj());
		defer delete cooked;
		Test.Assert(cooked.Get("failed").AsNumber() == 0.0);
		Test.Assert(cooked.Get("cooked").AsNumber() >= 2.0, "the atlas and its texture");
	}
}
