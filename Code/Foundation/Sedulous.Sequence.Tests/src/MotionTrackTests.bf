using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Serialization;
using Sedulous.Scene;
using Sedulous.Sequence;

namespace Sedulous.Sequence.Tests;

/// The kinds that move a part without keying a property: show and hide it, turn it toward another
/// part, shake it on top of what else moves it.
class MotionTrackTests
{
	private static bool Near(float a, float b, float epsilon = 1e-4f) => Math.Abs(a - b) < epsilon;

	/// One binding, Mentor, and nothing else. Held by the caller.
	private static Sequence ForMentor(float duration)
	{
		let sequence = new Sequence();
		sequence.Bindings.Add(new .("Mentor"));
		sequence.Duration = duration;
		return sequence;
	}

	[Test]
	public static void AShowHideTrackHidesThenShowsItsPartAndARestoreBringsBackWhatItWas()
	{
		let stage = scope SequenceStage();
		let sequence = ForMentor(1.5f);
		defer delete sequence;
		let track = new ShowHideSequenceTrack();
		track.Binding = 0;
		Test.Assert(track.InsertKey(0, 0.5f) == 0);
		Test.Assert(track.InsertKey(0, 1.0f) == 1);
		Test.Assert(!track.Keys[0].Shown, "the first key hides");
		Test.Assert(track.Keys[1].Shown, "the next flips it back");
		sequence.Tracks.Add(track);

		{
			let play = scope SequencePlay(stage.World, sequence);
			play.Finish = .Restore;
			Test.Assert(play.Bind("Mentor", stage.Mentor));
			play.Play();
			Test.Assert(stage.World.IsActive(stage.Mentor), "before the first key, as it was");
			play.Advance(0.6f);
			Test.Assert(!stage.World.IsActive(stage.Mentor));
			play.Advance(0.6f);
			Test.Assert(stage.World.IsActive(stage.Mentor));
		}

		track.Keys[1].Shown = false;
		let again = scope SequencePlay(stage.World, sequence);
		again.Finish = .Restore;
		Test.Assert(again.Bind("Mentor", stage.Mentor));
		again.Play();
		again.Advance(1.2f);
		Test.Assert(!stage.World.IsActive(stage.Mentor));
		again.Advance(1.0f);
		Test.Assert(again.IsFinished);
		Test.Assert(stage.World.IsActive(stage.Mentor), "restored");
	}

	[Test]
	public static void ALookAtTrackTurnsItsPartToFaceAnotherPartDuringItsSections()
	{
		let stage = scope SequenceStage();
		stage.World.SetLocalPosition(stage.Lamp, .(10.0f, 0.0f, 0.0f));
		stage.World.UpdateTransforms();
		let sequence = ForMentor(2.0f);
		defer delete sequence;
		sequence.Bindings.Add(new .("Lamp"));
		let track = new LookAtSequenceTrack();
		track.Binding = 0;
		track.Sections.Add(new .(0.5f, 1.0f, "Lamp"));
		sequence.Tracks.Add(track);

		let play = scope SequencePlay(stage.World, sequence);
		play.Finish = .Restore;
		Test.Assert(play.Bind("Mentor", stage.Mentor));
		Test.Assert(play.Bind("Lamp", stage.Lamp));
		play.Play();
		Test.Assert(Near(stage.World.GetLocalTransform(stage.Mentor).Rotation.W, 1.0f));
		play.Advance(1.0f);

		// Its forward, minus Z, now points along plus X, at the lamp.
		let forward = RotateVector(stage.World.GetLocalTransform(stage.Mentor).Rotation, .(0.0f, 0.0f, -1.0f));
		Test.Assert(Near(forward.X, 1.0f), scope $"forward {forward.X} {forward.Y} {forward.Z}");
		Test.Assert(Math.Abs(forward.Z) < 1e-4f);

		play.Advance(2.0f);
		Test.Assert(Near(stage.World.GetLocalTransform(stage.Mentor).Rotation.W, 1.0f), "restored");
		Test.Assert(Near(LookAtSequenceTrack.Facing(.Zero).W, 1.0f));
	}

	[Test]
	public static void AShakeTremblesItsPartOnTopOfWhatElseMovesItAndLeavesNothingBehind()
	{
		let stage = scope SequenceStage();
		let sequence = ForMentor(1.0f);
		defer delete sequence;
		let track = new ShakeSequenceTrack();
		track.Binding = 0;
		Test.Assert(track.AddSection(0.0f) == 0);
		track.Sections[0].Duration = 1.0f;
		track.Sections[0].Amplitude = .(0.5f, 0.5f, 0.0f);
		sequence.Tracks.Add(track);

		stage.World.SetLocalPosition(stage.Mentor, .(3.0f, 0.0f, 0.0f));
		let play = scope SequencePlay(stage.World, sequence);
		Test.Assert(play.Bind("Mentor", stage.Mentor));
		play.Play();
		play.Advance(0.13f);
		let shaken = stage.World.GetLocalTransform(stage.Mentor).Position;
		Test.Assert(!(shaken == Float3(3.0f, 0.0f, 0.0f)));
		Test.Assert(Math.Abs(shaken.X - 3.0f) <= 0.5f);

		// Something else places the part between frames: the shake goes on top of the new place.
		stage.World.SetLocalPosition(stage.Mentor, .(7.0f, 0.0f, 0.0f));
		play.Advance(0.1f);
		Test.Assert(Math.Abs(stage.World.GetLocalTransform(stage.Mentor).Position.X - 7.0f) <= 0.5f);

		play.Advance(1.0f);
		Test.Assert(play.IsFinished);
		let left = stage.World.GetLocalTransform(stage.Mentor);
		Test.Assert(Length(left.Position - Float3(7.0f, 0.0f, 0.0f)) < 1e-5f);
		Test.Assert(Math.Abs(Dot(left.Rotation, Quaternion.Identity)) > 1.0f - 1e-6f);
	}

	[Test]
	public static void TheMotionKindsReadBackWhatTheyWrote()
	{
		SequenceTracks.RegisterTypes();
		let sequence = ForMentor(2.0f);
		defer delete sequence;
		let shown = new ShowHideSequenceTrack();
		shown.Keys.Add(new .(0.25f, false));
		let look = new LookAtSequenceTrack();
		look.Sections.Add(new .(0.5f, 2.0f, "Lamp"));
		let shake = new ShakeSequenceTrack();
		var section = ShakeSection();
		section.Start = 1.0f;
		section.Duration = 0.75f;
		section.Frequency = 9.0f;
		section.Amplitude = .(1.0f, 2.0f, 3.0f);
		shake.Sections.Add(section);
		sequence.Tracks.Add(shown);
		sequence.Tracks.Add(look);
		sequence.Tracks.Add(shake);

		let stream = scope MemoryStream();
		{
			let writer = scope BinarySerializer(stream, .Write);
			sequence.Serialize(writer);
			Test.Assert(writer.IsOk);
		}
		Test.Assert(stream.Seek(0, .Begin) == 0);
		let read = scope Sequence();
		{
			let reader = scope BinarySerializer(stream, .Read);
			read.Serialize(reader);
			Test.Assert(reader.IsOk);
		}

		Test.Assert(read.Tracks.Count == 3);
		let readShown = read.Tracks[0] as ShowHideSequenceTrack;
		Test.Assert((readShown != null) && (readShown.Keys.Count == 1) && !readShown.Keys[0].Shown);
		let readLook = read.Tracks[1] as LookAtSequenceTrack;
		Test.Assert((readLook != null) && (readLook.Sections.Count == 1) && (readLook.Sections[0].Target == "Lamp"));
		let readShake = read.Tracks[2] as ShakeSequenceTrack;
		Test.Assert((readShake != null) && (readShake.Sections.Count == 1));
		Test.Assert(Near(readShake.Sections[0].Frequency, 9.0f));
		Test.Assert(readShake.Sections[0].Amplitude == Float3(1.0f, 2.0f, 3.0f));
	}
}
