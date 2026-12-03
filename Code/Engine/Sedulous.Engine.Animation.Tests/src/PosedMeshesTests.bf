using System;
using Sedulous.Engine.Animation;
using Sedulous.Scene;

namespace Sedulous.Engine.Animation.Tests;

/// The meshes an animator manager poses, recorded afresh each frame: their version moves when
/// one starts or stops being posed, and stays when the same meshes are posed again (whoever
/// poses them).
class PosedMeshesTests
{
	/// One frame posing `meshes`, all by `animator`; the version after it.
	private static uint64 Frame(PosedMeshes posed, Span<EntityHandle> meshes, EntityHandle animator)
	{
		posed.Begin();
		for (let mesh in meshes)
			posed.Record(mesh, animator);
		posed.End();
		return posed.Version;
	}

	[Test]
	public static void TheVersionMovesWhenAMeshStartsOrStopsBeingPosedAndOnlyThen()
	{
		let mesh = EntityHandle(3, 1);
		let other = EntityHandle(7, 1);
		let reused = EntityHandle(3, 2); // mesh's index, taken by another entity
		let animator = EntityHandle(1, 1);
		let second = EntityHandle(2, 1);
		let posed = scope PosedMeshes();

		let none = Frame(posed, .(), animator);
		let one = Frame(posed, scope EntityHandle[](mesh), animator);
		Test.Assert(one != none); // starts being posed
		Test.Assert(Frame(posed, scope EntityHandle[](mesh), animator) == one); // the same again
		Test.Assert(Frame(posed, scope EntityHandle[](mesh), second) == one); // by another animator: still posed
		posed.Begin();
		posed.Record(mesh, animator);
		posed.Record(mesh, second); // two animators naming it in one frame
		posed.End();
		Test.Assert(posed.Version == one);

		let two = Frame(posed, scope EntityHandle[](mesh, other), animator);
		Test.Assert(two != one); // another starts
		let back = Frame(posed, scope EntityHandle[](mesh), animator);
		Test.Assert(back != two); // and stops
		let taken = Frame(posed, scope EntityHandle[](reused), animator);
		Test.Assert(taken != back); // the index posed is another entity's now
		Test.Assert(Frame(posed, .(), animator) != taken); // nothing posed
	}

	/// A mesh posed before its animator's player evaluates has no palette yet: the version moves
	/// when the palette arrives, though the same mesh stays posed by the same animator.
	[Test]
	public static void TheVersionMovesWhenAPosedMeshsPaletteArrives()
	{
		let posed = scope PosedMeshes();
		let mesh = EntityHandle(3, 1);
		let animator = EntityHandle(7, 1);
		posed.Begin();
		posed.Record(mesh, animator, false);
		posed.End();
		let waiting = posed.Version;
		posed.Begin();
		posed.Record(mesh, animator, false);
		posed.End();
		Test.Assert(posed.Version == waiting, "still waiting: nothing changed");
		posed.Begin();
		posed.Record(mesh, animator, true);
		posed.End();
		Test.Assert(posed.Version != waiting, "the palette arrived");
	}
}
