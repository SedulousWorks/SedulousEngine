using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Json;
using Sedulous.Mcp;
using Sedulous.Settings;
using Sedulous.Editor.Project;
using Sedulous.Engine.Run; // RunSaves, SaveFile: the stores as the game reads them

namespace Sedulous.Editor.Mcp;

/// save_list, save_read, save_write and save_delete: play in editor's saves for the open project
/// (its Editor/<project>.saves folder: the global store and the slots), so a test save (a story set
/// just before a beat) is written by a tool, not by hand. A game with player profiles keeps each
/// player's slots apart (`player`, the key the game gives Saves.SetPlayer); the global store is
/// every player's. A store's values are typed, each `{key, kind, value}` with kind bool, int,
/// float, text or floats. The writes are refused on the editor
/// host while a Game tab plays, since its run would write over them as it stops; the headless host
/// has no Game tab. A player's saves (in the user data directory) are never touched.
static class SaveTools
{
	/// How many tools Register registers (part of EngineTools.cEngineToolCount).
	public const int cToolCount = 4;

	private const String[5] cKindNames = .("bool", "int", "float", "text", "floats");
	private const String cPlayerDescription = "the player whose slots these are (the key the game gives Saves.SetPlayer); none: the folder's own slots";

	public static void Register(McpServer server, ProjectSession session)
	{
		server.RegisterTool("save_list",
			"Play in editor's saves for the open project (its Editor/<project>.saves folder; a player's are never touched): the global store (`global`: whether it exists, `savedAt` in Unix seconds), every player with slots of their own (`players`, the keys the game gave Saves.SetPlayer), and the slots of `player`, or the folder's own without it (`slots`: `name`, `savedAt`, 0 for never saved), the slot saved last first, as Saves.Slots orders them. save_read shows a store's values.",
			scope SchemaBuilder()..Str("player", cPlayerDescription).Build(), .ReadOnly,
			new (arguments, outResult, outError) => List(session, arguments, outResult, outError));

		server.RegisterTool("save_read",
			"One of play in editor's save stores: `slot` (a slot's name) or none for the global store. Returns `exists`, `savedAt` (Unix seconds, 0 for never saved) and `values`, each `{key, kind, value}` (kind bool, int, float, text or floats) as save_write takes them. The dialogue plugin's flags are `flag.<name>` bools in the store the game gives it.",
			scope SchemaBuilder()
				..Str("slot", "a slot's name; none: the global store")
				..Str("player", cPlayerDescription)
				.Build(), .ReadOnly,
			new (arguments, outResult, outError) => Read(session, arguments, outResult, outError));

		server.RegisterTool("save_write",
			"Writes one of play in editor's save stores: `slot` (made when there is none) or none for the global store. `clear` (true) empties its values first; `remove` lists keys to take out; `values` sets each `{key, kind, value}` (kind bool, int, float, text or floats). Checked in full before anything is written, then saved with the current time, so the slot becomes the one saved last (Continue's). The player's bindings in the global store are kept. Refused while a Game tab plays: its run would write over it as it stops. The next play reads it.",
			scope SchemaBuilder()
				..Str("slot", "a slot's name; none: the global store")
				..Str("player", cPlayerDescription)
				..Boolean("clear", "empty the store's values first")
				..Arr("remove", "string", "keys to take out")
				..Arr("values", "object", "{key, kind, value} to set")
				.Build(), .Overwrites,
			new (arguments, outResult, outError) => Write(session, arguments, outResult, outError));

		server.RegisterTool("save_delete",
			"Deletes one of play in editor's saves: `slot` (a slot's name, of `player` when given), `player` alone for every slot of that player, or `all` (true) for the whole saves folder (the global store, with the player's bindings, and every player's slots): a new game. Refused while a Game tab plays. Returns whether there was anything to delete.",
			scope SchemaBuilder()
				..Str("slot", "the slot to delete")
				..Str("player", "the player whose slot it is; without `slot`, every slot of that player")
				..Boolean("all", "delete the whole saves folder")
				.Build(), .Deletes,
			new (arguments, outResult, outError) => Delete(session, arguments, outResult, outError));
	}

	private static bool List(ProjectSession session, JsonValue arguments, JsonValue outResult, String outError)
	{
		if (!session.IsOpen)
		{
			outError.Append(McpTools.cNoProject);
			return false;
		}
		let player = scope String();
		if (!PlayerOf(arguments, player, outError))
			return false;
		let folder = session.Project.PlaySavesFolder(.. scope String());
		let saves = scope RunSaves();
		saves.Open(folder); // reads only: nothing is written unless flushed
		if (!saves.SetPlayer(player))
		{
			outError.AppendF("the player '{}''s slots cannot be reached (see the log)", player);
			return false;
		}
		outResult.Set("folder", JsonValue.MakeString(folder));
		let keys = scope List<String>();
		defer { ClearAndDeleteItems!(keys); }
		saves.Players(keys);
		let players = JsonValue.MakeArray();
		for (let key in keys)
			players.Add(JsonValue.MakeString(key));
		outResult.Set("players", players);
		outResult.Set("player", JsonValue.MakeString(player));
		let global = JsonValue.MakeObject();
		global.Set("exists", JsonValue.MakeBool(FileExists(RunSaves.GlobalFile(folder, .. scope String()))));
		global.Set("savedAt", JsonValue.MakeNumber((double)saves.Global.SavedAt));
		outResult.Set("global", global);
		let names = scope List<String>();
		defer { ClearAndDeleteItems!(names); }
		saves.Slots(names);
		let slots = JsonValue.MakeArray();
		for (let name in names)
		{
			let slot = JsonValue.MakeObject();
			slot.Set("name", JsonValue.MakeString(name));
			slot.Set("savedAt", JsonValue.MakeNumber((double)saves.SlotTime(name)));
			slots.Add(slot);
		}
		outResult.Set("slots", slots);
		return true;
	}

	private static bool Read(ProjectSession session, JsonValue arguments, JsonValue outResult, String outError)
	{
		if (!session.IsOpen)
		{
			outError.Append(McpTools.cNoProject);
			return false;
		}
		let file = scope String();
		if (!StoreFile(session.Project.PlaySavesFolder(.. scope String()), arguments, file, outError))
			return false;
		let store = scope SaveFile();
		let exists = FileExists(file);
		if (exists && !store.Read(file))
		{
			outError.AppendF("could not read '{}'", file);
			return false;
		}
		outResult.Set("exists", JsonValue.MakeBool(exists));
		outResult.Set("savedAt", JsonValue.MakeNumber((double)store.SavedAt));
		outResult.Set("values", ValuesJson(store.Values));
		return true;
	}

	private static bool Write(ProjectSession session, JsonValue arguments, JsonValue outResult, String outError)
	{
		if (!CanWrite(session, outError))
			return false;
		let file = scope String();
		if (!StoreFile(session.Project.PlaySavesFolder(.. scope String()), arguments, file, outError))
			return false;
		let store = scope SaveFile();
		if (!store.Open(file))
		{
			outError.AppendF("could not read '{}', nor move it aside", file);
			return false;
		}
		let values = store.Values;
		if (Flag(arguments, "clear"))
			values.Clear();
		let remove = arguments.Get("remove");
		if ((remove != null) && remove.IsArray)
		{
			for (int i < remove.Count)
				values.Remove(remove.At(i).AsString());
		}
		let set = arguments.Get("values");
		if ((set != null) && set.IsArray)
		{
			for (int i < set.Count)
			{
				let reason = scope String();
				if (!SetValue(values, set.At(i), reason))
				{
					outError.AppendF("{}. Nothing was written.", reason);
					return false;
				}
			}
		}
		store.MarkChanged(); // saved now, so it is the store saved last
		if (!store.Flush(GetUnixTime()))
		{
			outError.AppendF("could not write '{}'", file);
			return false;
		}
		outResult.Set("file", JsonValue.MakeString(file));
		outResult.Set("savedAt", JsonValue.MakeNumber((double)store.SavedAt));
		outResult.Set("values", ValuesJson(store.Values));
		return true;
	}

	private static bool Delete(ProjectSession session, JsonValue arguments, JsonValue outResult, String outError)
	{
		if (!CanWrite(session, outError))
			return false;
		let folder = session.Project.PlaySavesFolder(.. scope String());
		if (Flag(arguments, "all"))
		{
			let had = DirectoryExists(folder);
			if (had && !RemoveDirectoryRecursive(folder))
			{
				outError.AppendF("could not delete '{}'", folder);
				return false;
			}
			outResult.Set("deleted", JsonValue.MakeBool(had));
			return true;
		}
		let slot = arguments.Get("slot");
		if ((slot == null) || slot.IsNull)
		{
			let player = scope String();
			if (!PlayerOf(arguments, player, outError))
				return false;
			if (player.IsEmpty)
			{
				outError.Append("give `slot` (a slot's name), `player` for every slot of a player, or `all` for the whole saves folder");
				return false;
			}
			let playerFolder = RunSaves.PlayerFolder(folder, player, .. scope String());
			let had = DirectoryExists(playerFolder);
			if (had && !RemoveDirectoryRecursive(playerFolder))
			{
				outError.AppendF("could not delete '{}'", playerFolder);
				return false;
			}
			outResult.Set("deleted", JsonValue.MakeBool(had));
			return true;
		}
		let file = scope String();
		if (!StoreFile(folder, arguments, file, outError))
			return false;
		// A missing file deletes "fine" in Core: there was nothing to delete.
		outResult.Set("deleted", JsonValue.MakeBool(FileExists(file) && DeleteFile(file)));
		return true;
	}

	private static bool Flag(JsonValue arguments, StringView name)
	{
		let value = arguments.Get(name);
		return (value != null) && value.AsBool();
	}

	/// No project, or a Game tab playing: the reason a write is refused now.
	private static bool CanWrite(ProjectSession session, String outError)
	{
		if (!session.IsOpen)
		{
			outError.Append(McpTools.cNoProject);
			return false;
		}
		if ((session.SavesInUse != null) && session.SavesInUse())
		{
			outError.Append("a Game tab is playing, and its run writes the saves as it stops: pie_stop first");
			return false;
		}
		return true;
	}

	/// The `player` a call names (folded) into `outPlayer`, empty for none; the reason when it
	/// breaks the key's rule.
	private static bool PlayerOf(JsonValue arguments, String outPlayer, String outError)
	{
		let player = arguments.Get("player");
		if ((player == null) || player.IsNull || (player.IsString && player.AsString().IsEmpty))
			return true;
		let key = player.AsString();
		if (!RunSaves.IsSlotName(key))
		{
			outError.AppendF("`player` '{}' is not a player's key (1 to 32 letters, digits, '-' and '_')", key);
			return false;
		}
		RunSaves.FoldSlotName(key, outPlayer);
		return true;
	}

	/// The file of the store a call names: `slot` (a slot name, of `player` when given) or none for
	/// the global store. The reason when a name breaks its rule.
	private static bool StoreFile(StringView folder, JsonValue arguments, String outFile, String outError)
	{
		let slot = arguments.Get("slot");
		if ((slot == null) || slot.IsNull || (slot.IsString && slot.AsString().IsEmpty))
		{
			RunSaves.GlobalFile(folder, outFile);
			return true;
		}
		let name = slot.AsString();
		if (!RunSaves.IsSlotName(name))
		{
			outError.AppendF("`slot` '{}' is not a slot name (1 to 32 letters, digits, '-' and '_')", name);
			return false;
		}
		let player = scope String();
		if (!PlayerOf(arguments, player, outError))
			return false;
		if (player.IsEmpty)
		{
			RunSaves.SlotFile(folder, name, outFile);
			return true;
		}
		let playerFolder = RunSaves.PlayerFolder(folder, player, .. scope String());
		RunSaves.SlotFile(playerFolder, name, outFile);
		return true;
	}

	private static JsonValue ValuesJson(SaveValues values)
	{
		let result = JsonValue.MakeArray();
		for (int i < values.Count)
		{
			let entry = values[i];
			let v = JsonValue.MakeObject();
			v.Set("key", JsonValue.MakeString(entry.Key));
			v.Set("kind", JsonValue.MakeString(cKindNames[(int)entry.Kind]));
			switch (entry.Kind)
			{
			case .Bool: v.Set("value", JsonValue.MakeBool(entry.BoolValue));
			case .Int: v.Set("value", JsonValue.MakeNumber((double)entry.IntValue));
			case .Float: v.Set("value", JsonValue.MakeNumber((double)entry.FloatValue));
			case .Text: v.Set("value", JsonValue.MakeString(entry.TextValue));
			case .Floats:
				let list = JsonValue.MakeArray();
				for (let f in entry.FloatsValue)
					list.Add(JsonValue.MakeNumber((double)f));
				v.Set("value", list);
			}
			result.Add(v);
		}
		return result;
	}

	/// Sets one `{key, kind, value}` in `values`; the reason when it is not one.
	private static bool SetValue(SaveValues values, JsonValue entry, String outReason)
	{
		let keyValue = entry.Get("key");
		let key = (keyValue != null) ? keyValue.AsString() : StringView();
		let kindValue = entry.Get("kind");
		let kind = (kindValue != null) ? kindValue.AsString() : StringView();
		let value = entry.Get("value");
		if (key.IsEmpty)
		{
			outReason.Append("each of `values` needs a `key`");
			return false;
		}
		if (value != null)
		{
			if ((kind == "bool") && value.IsBool)
			{
				values.SetBool(key, value.AsBool());
				return true;
			}
			if ((kind == "int") && value.IsNumber)
			{
				values.SetInt(key, (int32)value.AsInt());
				return true;
			}
			if ((kind == "float") && value.IsNumber)
			{
				values.SetFloat(key, (float)value.AsNumber());
				return true;
			}
			if ((kind == "text") && value.IsString)
			{
				values.SetText(key, value.AsString());
				return true;
			}
			if ((kind == "floats") && value.IsArray)
			{
				let list = scope List<float>();
				for (int i < value.Count)
					list.Add((float)value.At(i).AsNumber());
				values.SetFloats(key, list);
				return true;
			}
		}
		outReason.AppendF("'{}': `kind` is bool, int, float, text or floats, with a `value` of that kind", key);
		return false;
	}
}
