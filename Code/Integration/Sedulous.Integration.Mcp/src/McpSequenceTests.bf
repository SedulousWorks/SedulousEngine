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

/// sequence_read and sequence_edit: an agent authors a cutscene through the real JSON-RPC path,
/// whatever the track kinds (each says what it holds), and reads it back; a refused edit refuses the
/// call and writes nothing.
static class McpSequenceTests
{
	static JsonValue Edits(StringView text) => JsonValue.Parse(text);

	static JsonValue Which(StringView guid) => With(Obj(), "guid", guid);

	[Test]
	public static void AnAgentAuthorsACutsceneWithSequenceEditAndReadsItBack()
	{
		let dir = Scratch("mcp_sequence_project", .. scope .());
		defer RemoveDirectoryRecursive(dir);
		PipelineRegistration.RegisterPipelineTypes(); // the domains' track kinds among them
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
		delete CallOk(server, "project_create", With(With(Obj(), "directory", dir), "name", "Cut"));
		delete CallOk(server, "project_open", With(Obj(), "directory", dir));

		let made = CallOk(server, "asset_create", With(With(Obj(), "creator", "Sequence"), "name", "Arrival"));
		defer delete made;
		let guid = scope String(made.Get("guid").AsString());
		var announced = 0;
		session.OnAssetWritten = new [&announced] (id) => { announced++; };

		let args = Which(guid);
		args.Set("edits", Edits("""
			[
			{"op":"add_part","name":"Hero"},
			{"op":"add_track","kind":"Property","part":"Hero","target":"Transform","property":"Position"},
			{"op":"key","track":0,"channel":"x","time":0,"value":0},
			{"op":"key","track":0,"channel":"x","time":2,"value":10},
			{"op":"add_track","kind":"Clip","part":"Hero"},
			{"op":"section","track":1,"start":0.5,"length":1,"fields":{"Speed":2,"Loop":true}},
			{"op":"add_track","kind":"EventSequenceTrack"},
			{"op":"key","track":2,"time":1.5},
			{"op":"set","track":2,"path":"Keys.0.Name","value":"cue"},
			{"op":"set","track":2,"path":"Keys.0.Value","value":"gate"},
			{"op":"marker","time":1,"name":"line","hold":true},
			{"op":"add_track","kind":"Property","source":"settings","target":"environment","property":"AmbientIntensity","valueKind":"Float"}
			]
			"""));
		let edited = CallOk(server, "sequence_edit", args);
		defer delete edited;
		Test.Assert(announced == 1);
		Test.Assert(edited.Get("results").At(5).Get("section").AsInt() == 0);

		let sequence = CallOk(server, "sequence_read", Which(guid));
		defer delete sequence;
		Test.Assert(sequence.Get("parts").At(0).AsString() == "Hero");
		Test.Assert(Math.Abs(sequence.Get("length").AsNumber() - 2.0) < 1e-4);
		Test.Assert(sequence.Get("tracks").Count == 4);
		let walk = sequence.Get("tracks").At(0);
		Test.Assert(walk.Get("kindName").AsString() == "Property");
		Test.Assert(walk.Get("part").AsString() == "Hero");
		Test.Assert(walk.Get("source").AsString() == "component");
		Test.Assert(walk.Get("target").AsString() == "Transform");
		// A scene's settings: a property track on no part.
		let light = sequence.Get("tracks").At(3);
		Test.Assert(light.Get("part").IsNull);
		Test.Assert(light.Get("source").AsString() == "settings");
		Test.Assert(light.Get("target").AsString() == "environment");

		Test.Assert(Math.Abs(walk.Get("channels").At(0).Get("keys").At(1).Get("value").AsNumber() - 10.0) < 1e-4);
		let clip = sequence.Get("tracks").At(1);
		Test.Assert(clip.Get("kind").AsString() == "ClipSequenceTrack");
		Test.Assert(Math.Abs(clip.Get("sections").At(0).Get("start").AsNumber() - 0.5) < 1e-4);
		Test.Assert(Math.Abs(clip.Get("fields").Get("Sections").At(0).Get("Speed").AsNumber() - 2.0) < 1e-4);
		Test.Assert(clip.Get("fields").Get("Sections").At(0).Get("Loop").AsBool());
		let cues = sequence.Get("tracks").At(2);
		Test.Assert(cues.Get("part").IsNull);
		Test.Assert(cues.Get("fields").Get("Keys").At(0).Get("Name").AsString() == "cue");
		Test.Assert(sequence.Get("markers").At(0).Get("hold").AsBool());
		var clipKind = false;
		for (int i < sequence.Get("kinds").Count)
			clipKind |= sequence.Get("kinds").At(i).Get("kindName").AsString() == "Clip";
		Test.Assert(clipKind);

		// A refused edit (a field the kind does not have) refuses the call; the edits before it in the
		// same call are not written either.
		let bad = Which(guid);
		bad.Set("edits", Edits("[{\"op\":\"add_part\",\"name\":\"Mentor\"},{\"op\":\"set\",\"track\":1,\"path\":\"Sections.0.Nothing\",\"value\":1}]"));
		let refused = CallErr(server, "sequence_edit", bad, .. scope .());
		Test.Assert(refused.Contains("Nothing was written"));
		Test.Assert(announced == 1);
		let again = CallOk(server, "sequence_read", Which(guid));
		defer delete again;
		Test.Assert(again.Get("parts").Count == 1);

		// A kind that plays on a part asks for one; an unknown kind names the known ones.
		let partless = Which(guid);
		partless.Set("edits", Edits("[{\"op\":\"add_track\",\"kind\":\"Clip\"}]"));
		Test.Assert(CallErr(server, "sequence_edit", partless, .. scope .()).Contains("give `part`"));
		// So does a property track of a component; a source nobody registered is named.
		let componentless = Which(guid);
		componentless.Set("edits", Edits("[{\"op\":\"add_track\",\"kind\":\"Property\",\"target\":\"Transform\",\"property\":\"Position\"}]"));
		Test.Assert(CallErr(server, "sequence_edit", componentless, .. scope .()).Contains("give `part`"));
		let sourceless = Which(guid);
		sourceless.Set("edits", Edits("[{\"op\":\"add_track\",\"kind\":\"Property\",\"source\":\"weather\",\"target\":\"rain\",\"property\":\"Amount\",\"valueKind\":\"Float\"}]"));
		Test.Assert(CallErr(server, "sequence_edit", sourceless, .. scope .()).Contains("no target source 'weather'"));
		// A component named by its shown name is refused, pointed at its type name; one named by
		// nothing too.
		let shownName = Which(guid);
		shownName.Set("edits", Edits("[{\"op\":\"add_track\",\"kind\":\"Property\",\"part\":\"Hero\",\"target\":\"Light\",\"property\":\"Intensity\",\"valueKind\":\"Float\"}]"));
		Test.Assert(CallErr(server, "sequence_edit", shownName, .. scope .()).Contains("'LightComponent'"));
		let nameless = Which(guid);
		nameless.Set("edits", Edits("[{\"op\":\"add_track\",\"kind\":\"Property\",\"part\":\"Hero\",\"target\":\"Lamp\",\"property\":\"Intensity\",\"valueKind\":\"Float\"}]"));
		Test.Assert(CallErr(server, "sequence_edit", nameless, .. scope .()).Contains("no component 'Lamp'"));
		// The type name is a component. Its field is looked up as playback finds it: one named in
		// another case is corrected to the real name, which the result reports, its kind the field's
		// own; an unknown one is refused with the target's animatable fields; a kind that is not the
		// field's too.
		let typeName = Which(guid);
		typeName.Set("edits", Edits("[{\"op\":\"add_track\",\"kind\":\"Property\",\"part\":\"Hero\",\"target\":\"LightComponent\",\"property\":\"intensity\"}]"));
		let corrected = CallOk(server, "sequence_edit", typeName);
		defer delete corrected;
		let fixedUp = corrected.Get("results").At(0);
		Test.Assert(fixedUp.Get("track").AsInt() == 4);
		Test.Assert(fixedUp.Get("property").AsString() == "Intensity");
		Test.Assert(fixedUp.Get("valueKind").AsString() == "Float");
		Test.Assert(fixedUp.Get("corrected").AsString().Contains("'intensity' is the field 'Intensity'"));
		Test.Assert(corrected.Get("tracks").At(4).Get("property").AsString() == "Intensity");
		let misnamed = Which(guid);
		misnamed.Set("edits", Edits("[{\"op\":\"add_track\",\"kind\":\"Property\",\"part\":\"Hero\",\"target\":\"LightComponent\",\"property\":\"Brightness\",\"valueKind\":\"Float\"}]"));
		let misnamedError = CallErr(server, "sequence_edit", misnamed, .. scope .());
		Test.Assert(misnamedError.Contains("no animatable field 'Brightness'"));
		Test.Assert(misnamedError.Contains("Intensity"));
		let mistyped = Which(guid);
		mistyped.Set("edits", Edits("[{\"op\":\"add_track\",\"kind\":\"Property\",\"part\":\"Hero\",\"target\":\"LightComponent\",\"property\":\"Intensity\",\"valueKind\":\"Color\"}]"));
		Test.Assert(CallErr(server, "sequence_edit", mistyped, .. scope .()).Contains("is a Float, not a Color"));
		let unknown = Which(guid);
		unknown.Set("edits", Edits("[{\"op\":\"add_track\",\"kind\":\"Juggle\"}]"));
		Test.Assert(CallErr(server, "sequence_edit", unknown, .. scope .()).Contains("Camera Cut"));

		// A key's interpolation and tangent are set by name and read back; a name that is neither is
		// refused.
		let eased = Which(guid);
		eased.Set("edits", Edits("[{\"op\":\"key\",\"track\":3,\"time\":0,\"value\":0.3,\"tangent\":\"Flat\"},{\"op\":\"key\",\"track\":3,\"time\":2,\"value\":0.1,\"tangent\":\"Flat\",\"interpolation\":\"Constant\"}]"));
		let flat = CallOk(server, "sequence_edit", eased);
		defer delete flat;
		let afterKeys = CallOk(server, "sequence_read", Which(guid));
		defer delete afterKeys;
		let keys = afterKeys.Get("tracks").At(3).Get("channels").At(0).Get("keys");
		Test.Assert(keys.At(0).Get("tangent").AsString() == "Flat");
		Test.Assert(keys.At(0).Get("interpolation").AsString() == "Cubic");
		Test.Assert(keys.At(1).Get("interpolation").AsString() == "Constant");
		let wobbly = Which(guid);
		wobbly.Set("edits", Edits("[{\"op\":\"key\",\"track\":3,\"time\":1,\"tangent\":\"Wobbly\"}]"));
		Test.Assert(CallErr(server, "sequence_edit", wobbly, .. scope .()).Contains("Auto, Smooth, Flat"));

		// A rotation keyed by its value or by degrees, read back both ways; an event named and
		// given its value with its key; a rotation on a channel of numbers is refused.
		let turned = Which(guid);
		turned.Set("edits", Edits("""
			[{"op":"add_track","kind":"Property","part":"Hero","target":"Transform","property":"Rotation"},
			{"op":"key","track":5,"time":0,"value":[0,0,0,1]},
			{"op":"key","track":5,"time":1,"degrees":{"yaw":90,"pitch":0,"roll":0}},
			{"op":"key","track":2,"time":0.5,"fields":{"Name":"door","Value":"open"}}]
			"""));
		let turn = CallOk(server, "sequence_edit", turned);
		defer delete turn;
		Test.Assert(turn.Get("results").At(0).Get("track").AsInt() == 5);
		let rotations = turn.Get("tracks").At(5).Get("channels").At(0).Get("keys");
		Test.Assert(rotations.Count == 2);
		Test.Assert(Math.Abs(rotations.At(1).Get("degrees").Get("yaw").AsNumber() - 90.0) < 1e-3);
		Test.Assert(Math.Abs(rotations.At(1).Get("value").At(1).AsNumber() - 0.70710678) < 1e-4);
		let events = turn.Get("tracks").At(2).Get("channels").At(0).Get("keys");
		JsonValue door = null;
		for (int i < events.Count)
		{
			let fields = events.At(i).Get("fields");
			if ((fields != null) && (fields.Get("Name").AsString() == "door"))
				door = events.At(i);
		}
		Test.Assert(door != null);
		Test.Assert(door.Get("fields").Get("Value").AsString() == "open");
		let numbers = Which(guid);
		numbers.Set("edits", Edits("[{\"op\":\"key\",\"track\":0,\"channel\":\"x\",\"time\":1,\"value\":[0,0,0,1]}]"));
		Test.Assert(CallErr(server, "sequence_edit", numbers, .. scope .()).Contains("hold no rotation"));
	}
}
