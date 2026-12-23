using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Engine.Run;

namespace Sedulous.Engine.Run.Tests;

/// Each player's slots in a folder of their own, the global store shared by all: setting a player,
/// what a switch lets go of, listing and deleting players, taking older slots into a player's, and
/// the key's rule and length.
class RunSavesPlayerTests
{
	private const String cKeyA = "0f8fad5bd9cb469fa16570867728950e";
	private const String cKeyB = "7c9e6679742540de944be07fc1f90ae7";

	private static int64 PlayerClock() => 1000;

	private static void PlayerTestFolder(StringView name, String outFolder)
	{
		PathJoin("scratch_saves_players", name, outFolder);
		RemoveDirectoryRecursive(outFolder);
		CreateDirectory(outFolder);
	}

	private static void OpenPlayers(RunSaves saves, StringView folder)
	{
		saves.SetClock(=> PlayerClock);
		saves.Open(folder);
	}

	[Test]
	public static void APlayersSlotsAreTheirOwnAndTheGlobalStoreIsShared()
	{
		let folder = PlayerTestFolder("own", .. scope .());
		let saves = scope RunSaves();
		OpenPlayers(saves, folder);
		let global = saves.GlobalHandle;

		Test.Assert(saves.SetPlayer(scope String(cKeyA)..ToUpper()));
		Test.Assert(saves.Player == cKeyA);
		saves.Resolve(saves.OpenSlot("1")).Values.SetInt("level", 3);
		saves.Global.Values.SetText("lastPlayer", cKeyA);
		Test.Assert(saves.Flush());
		let playerFolder = RunSaves.PlayerFolder(folder, cKeyA, .. scope .());
		Test.Assert(FileExists(PathJoin(playerFolder, "slot-1.save.xml", .. scope .())));

		Test.Assert(saves.SetPlayer(cKeyB));
		Test.Assert(!saves.HasSlot("1"), "the other player has no slot 1");
		let slots = scope List<String>();
		defer { ClearAndDeleteItems!(slots); }
		saves.Slots(slots);
		Test.Assert(slots.IsEmpty);
		Test.Assert(saves.GlobalHandle == global);
		Test.Assert(saves.Resolve(global) != null);
		Test.Assert(saves.Global.Values.GetText("lastPlayer", "") == cKeyA);

		Test.Assert(saves.SetPlayer(cKeyA));
		let read = saves.Resolve(saves.ReadSlot("1"));
		Test.Assert(read != null);
		Test.Assert(read.Values.GetInt("level", 0) == 3);

		Test.Assert(saves.SetPlayer(""));
		Test.Assert(saves.Player.IsEmpty);
		Test.Assert(!saves.HasSlot("1"), "the folder's own slots are apart from every player's");
	}

	[Test]
	public static void APlayerSwitchWritesTheOpenSlotAndLeavesNoHandleOfThePlayerBefore()
	{
		let folder = PlayerTestFolder("switch", .. scope .());
		let saves = scope RunSaves();
		OpenPlayers(saves, folder);
		Test.Assert(saves.SetPlayer(cKeyA));
		let open = saves.OpenSlot("1");
		saves.Resolve(open).Values.SetInt("coins", 9);
		let read = saves.ReadSlot("1");
		Test.Assert(saves.Resolve(read) != null);

		Test.Assert(saves.SetPlayer(cKeyB));
		Test.Assert(saves.Resolve(open) == null);
		Test.Assert(saves.Resolve(read) == null);
		Test.Assert(saves.OpenedSlotName.IsEmpty);

		Test.Assert(saves.SetPlayer(cKeyA));
		let again = saves.Resolve(saves.ReadSlot("1"));
		Test.Assert(again != null);
		Test.Assert(again.Values.GetInt("coins", 0) == 9);

		// The same player again lets nothing go.
		let kept = saves.OpenSlot("1");
		Test.Assert(saves.SetPlayer(cKeyA));
		Test.Assert(saves.Resolve(kept) != null);
	}

	[Test]
	public static void PlayersAreListedAndDeletedButNotTheOneSet()
	{
		let folder = PlayerTestFolder("list", .. scope .());
		let saves = scope RunSaves();
		OpenPlayers(saves, folder);
		Test.Assert(saves.SetPlayer(cKeyB));
		saves.OpenSlot("1");
		Test.Assert(saves.SetPlayer(cKeyA));
		saves.OpenSlot("1");

		let players = scope List<String>();
		defer { ClearAndDeleteItems!(players); }
		saves.Players(players);
		Test.Assert(players.Count == 2);
		Test.Assert(players[0] == cKeyA);
		Test.Assert(players[1] == cKeyB);

		Test.Assert(!saves.DeletePlayer(cKeyA), "the player set now");
		Test.Assert(saves.DeletePlayer(cKeyB));
		Test.Assert(!saves.DeletePlayer(cKeyB), "none left");
		ClearAndDeleteItems!(players);
		saves.Players(players);
		Test.Assert(players.Count == 1);
		Test.Assert(players[0] == cKeyA);
	}

	[Test]
	public static void ASlotFromBeforePlayersIsCopiedIntoAPlayers()
	{
		let folder = PlayerTestFolder("adopt", .. scope .());
		let saves = scope RunSaves();
		OpenPlayers(saves, folder);
		saves.Resolve(saves.OpenSlot("old")).Values.SetInt("level", 5);
		saves.CloseSlot();

		Test.Assert(saves.SetPlayer(cKeyA));
		Test.Assert(saves.CopySlotFromPlayer("", "old", "1"));
		let copied = saves.Resolve(saves.ReadSlot("1"));
		Test.Assert(copied != null);
		Test.Assert(copied.Values.GetInt("level", 0) == 5);
		Test.Assert(!saves.CopySlotFromPlayer(cKeyB, "1", "2"), "that player has no such slot");
	}

	[Test]
	public static void APlayersKeyBreakingTheRuleOrTooLongForTheSystemIsRefused()
	{
		let folder = PlayerTestFolder("refused", .. scope .());
		let saves = scope RunSaves();
		OpenPlayers(saves, folder);
		Test.Assert(!saves.SetPlayer("a/b"));
		Test.Assert(!saves.SetPlayer("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")); // 33
		Test.Assert(saves.SetPlayer(cKeyA));

		// A system whose paths stop short of where this player's slot files would reach.
		saves.SetPathLimit(40);
		Test.Assert(!saves.SetPlayer(cKeyB));
		Test.Assert(saves.Player == cKeyA);
	}
}
