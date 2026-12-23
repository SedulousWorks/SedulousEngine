using System;
using Sedulous.Core;
using Sedulous.Scene;

namespace Sedulous.Scene.Tests;

/// The transform hierarchy: the sibling links, world matrix composition, the dirty
/// cascade, the previous frame snapshot, recursive destruction and the cycle guard.
class TransformTests
{
	private static bool Near(float a, float b) => Math.Abs(a - b) < 1e-4f;

	[Test]
	public static void ParentingLinksTheSiblingList()
	{
		let scene = scope Scene();
		let parent = scene.CreateEntity("p");
		let a = scene.CreateEntity("a");
		let b = scene.CreateEntity("b");

		Test.Assert(scene.GetParent(a) == EntityHandle.Invalid, "created as roots");

		scene.SetParent(a, parent);
		scene.SetParent(b, parent);

		Test.Assert(scene.GetParent(a) == parent);
		Test.Assert(scene.GetParent(b) == parent);
		Test.Assert(scene.GetChildCount(parent) == 2);
		Test.Assert(scene.GetFirstChild(parent) == a);
		Test.Assert(scene.GetNextSibling(a) == b);
		Test.Assert(scene.GetNextSibling(b) == EntityHandle.Invalid);

		scene.SetParent(b, EntityHandle.Invalid);
		Test.Assert(scene.GetParent(b) == EntityHandle.Invalid);
		Test.Assert(scene.GetChildCount(parent) == 1);
		Test.Assert(scene.GetNextSibling(a) == EntityHandle.Invalid);
	}

	[Test]
	public static void AWorldMatrixComposesTheLocalWithItsParent()
	{
		let scene = scope Scene();
		let parent = scene.CreateEntity();
		let child = scene.CreateEntity();
		scene.SetLocalPosition(parent, .(10, 0, 0));
		scene.SetLocalPosition(child, .(5, 0, 0));
		scene.SetParent(child, parent);

		scene.UpdateTransforms();

		Test.Assert(Near(scene.GetWorldPosition(parent).X, 10.0f));
		Test.Assert(Near(scene.GetWorldPosition(child).X, 15.0f), "the parent's ten and its own five");
		Test.Assert(scene.IsTransformUpdatedThisFrame(child));
		Test.Assert(scene.TransformsUpdatedThisFrame.Length == 2);
	}

	/// The world rotation composes the entity's own turn with its ancestors', their scale aside.
	[Test]
	public static void AWorldRotationComposesTheTurnWithItsAncestorsScaleAside()
	{
		let scene = scope Scene();
		let parent = scene.CreateEntity();
		let child = scene.CreateEntity();
		let quarter = Quaternion.FromAxisAngle(Float3.UnitY, 1.5707964f);
		var turned = scene.GetLocalTransform(parent);
		turned.Rotation = quarter;
		turned.Scale = .(2, 2, 2);
		scene.SetLocalTransform(parent, turned);
		var own = scene.GetLocalTransform(child);
		own.Rotation = quarter;
		scene.SetLocalTransform(child, own);
		scene.SetParent(child, parent);
		scene.UpdateTransforms();

		let parentTurn = scene.GetWorldRotation(parent);
		Test.Assert(Near(Math.Abs(Dot(parentTurn, quarter)), 1.0f));
		// Two quarter turns about Y: a half turn, which takes X to -X.
		let x = RotateVector(scene.GetWorldRotation(child), Float3.UnitX);
		Test.Assert(Near(x.X, -1.0f) && Near(x.Z, 0.0f));
		let none = scene.GetWorldRotation(.Invalid);
		Test.Assert(Near(Math.Abs(Dot(none, Quaternion.Identity)), 1.0f));
	}

	/// Moving a parent recomputes its descendants and NOTHING ELSE. That selectivity is
	/// the whole reason for the dirty flag: a scene recomputing everything every frame
	/// would not need one.
	[Test]
	public static void TheDirtyCascadeRecomputesDescendantsAndNothingElse()
	{
		let scene = scope Scene();
		let parent = scene.CreateEntity();
		let child = scene.CreateEntity();
		let other = scene.CreateEntity();
		scene.SetParent(child, parent);
		scene.UpdateTransforms();

		// A frame where nothing moved recomputes nothing at all.
		scene.UpdateTransforms();
		Test.Assert(scene.TransformsUpdatedThisFrame.Length == 0);

		scene.SetLocalPosition(parent, .(0, 7, 0));
		scene.UpdateTransforms();
		Test.Assert(scene.IsTransformUpdatedThisFrame(parent));
		Test.Assert(scene.IsTransformUpdatedThisFrame(child));
		Test.Assert(!scene.IsTransformUpdatedThisFrame(other));
		Test.Assert(Near(scene.GetWorldPosition(child).Y, 7.0f));
	}

	/// Marking dirty went up as well as down: a moved child dirtied its parent, and the parent
	/// its other children, so one entity moved recomputed everything under its root.
	[Test]
	public static void MovingAChildLeavesItsParentAndItsSiblingsClean()
	{
		let scene = scope Scene();
		let root = scene.CreateEntity();
		let a = scene.CreateEntity();
		let b = scene.CreateEntity();
		let aChild = scene.CreateEntity();
		scene.SetParent(a, root);
		scene.SetParent(b, root);
		scene.SetParent(aChild, a);
		scene.SetLocalPosition(root, .(1, 0, 0));
		scene.UpdateTransforms();
		scene.UpdateTransforms(); // settled

		scene.SetLocalPosition(a, .(0, 2, 0));
		scene.UpdateTransforms();
		Test.Assert(scene.IsTransformUpdatedThisFrame(a));
		Test.Assert(scene.IsTransformUpdatedThisFrame(aChild));
		Test.Assert(!scene.IsTransformUpdatedThisFrame(root), "the parent stays clean");
		Test.Assert(!scene.IsTransformUpdatedThisFrame(b), "and the sibling");
		Test.Assert(scene.TransformsUpdatedThisFrame.Length == 2);
		Test.Assert(Near(scene.GetWorldPosition(aChild).X, 1.0f), "still under the root's offset");
		Test.Assert(Near(scene.GetWorldPosition(aChild).Y, 2.0f));
	}

	/// The previous world matrix is what a motion vector is computed from, so it has to
	/// hold LAST frame's value while something moves, and catch up the frame after it
	/// stops. Otherwise a stopped object smears forever.
	[Test]
	public static void ThePreviousWorldMatrixSnapshotsThePriorFrame()
	{
		let scene = scope Scene();
		let entity = scene.CreateEntity();

		scene.SetLocalPosition(entity, .(1, 0, 0));
		scene.UpdateTransforms();
		Test.Assert(Near(scene.GetWorldPosition(entity).X, 1.0f));

		scene.SetLocalPosition(entity, .(4, 0, 0));
		scene.UpdateTransforms();
		Test.Assert(Near(scene.GetWorldPosition(entity).X, 4.0f));
		Test.Assert(Near(scene.GetPrevWorldMatrix(entity).M[3][0], 1.0f), "last frame's");

		// The frame it stops: previous catches up to current.
		scene.UpdateTransforms();
		Test.Assert(Near(scene.GetPrevWorldMatrix(entity).M[3][0], 4.0f));
	}

	[Test]
	public static void DestroyingAParentDestroysItsWholeSubtree()
	{
		let scene = scope Scene();
		let parent = scene.CreateEntity();
		let child = scene.CreateEntity();
		let grandchild = scene.CreateEntity();
		let bystander = scene.CreateEntity();
		scene.SetParent(child, parent);
		scene.SetParent(grandchild, child);
		Test.Assert(scene.EntityCount == 4);

		scene.DestroyEntity(parent);

		Test.Assert(!scene.IsValid(parent));
		Test.Assert(!scene.IsValid(child));
		Test.Assert(!scene.IsValid(grandchild));
		Test.Assert(scene.IsValid(bystander));
		Test.Assert(scene.EntityCount == 1);
	}

	/// A reparent that would form a cycle is REFUSED, not half applied. A cycle would make
	/// the transform walk recurse forever, so this guard is what keeps the update total.
	[Test]
	public static void AReparentUnderItsOwnDescendantIsRefused()
	{
		let scene = scope Scene();
		let a = scene.CreateEntity();
		let b = scene.CreateEntity();
		let c = scene.CreateEntity();
		scene.SetParent(b, a);
		scene.SetParent(c, b);

		scene.SetParent(a, c);
		Test.Assert(scene.GetParent(a) == EntityHandle.Invalid, "a stays a root");
		Test.Assert(scene.GetParent(c) == b, "the tree is intact");

		// And a normal move still works afterwards, without the update looping.
		scene.SetParent(a, EntityHandle.Invalid);
		scene.UpdateTransforms();
		Test.Assert(scene.GetChildCount(a) == 1);
	}

	[Test]
	public static void DestroyingAChildSplicesItOutOfTheSiblingList()
	{
		let scene = scope Scene();
		let parent = scene.CreateEntity();
		let a = scene.CreateEntity();
		let b = scene.CreateEntity();
		let c = scene.CreateEntity();
		scene.SetParent(a, parent);
		scene.SetParent(b, parent);
		scene.SetParent(c, parent);
		Test.Assert(scene.GetChildCount(parent) == 3);

		// The MIDDLE child, which is the case that needs both back and forward links.
		scene.DestroyEntity(b);

		Test.Assert(scene.GetChildCount(parent) == 2);
		Test.Assert(scene.GetFirstChild(parent) == a);
		Test.Assert(scene.GetNextSibling(a) == c);
	}

	/// The editor's reparent: the entity stays exactly where it is in the world, and its
	/// LOCAL transform absorbs the difference.
	[Test]
	public static void AKeepWorldReparentLeavesTheEntityWhereItIs()
	{
		let scene = scope Scene();
		let parentA = scene.CreateEntity("A");
		let parentB = scene.CreateEntity("B");
		let child = scene.CreateEntity("child");

		var transformA = Transform();
		transformA.Position = .(10.0f, 0.0f, 0.0f);
		transformA.Rotation = Quaternion.FromAxisAngle(.(0, 1, 0), 0.7f);
		scene.SetLocalTransform(parentA, transformA);

		var transformB = Transform();
		transformB.Position = .(-5.0f, 2.0f, 1.0f);
		transformB.Scale = .(2.0f, 2.0f, 2.0f);
		scene.SetLocalTransform(parentB, transformB);

		var transformChild = Transform();
		transformChild.Position = .(1.0f, 2.0f, 3.0f);
		scene.SetLocalTransform(child, transformChild);
		scene.SetParent(child, parentA);

		let before = scene.ComposeWorldMatrix(child);

		scene.SetParent(child, parentB, true);
		Test.Assert(scene.GetParent(child) == parentB);
		AssertMatricesMatch(scene.ComposeWorldMatrix(child), before);

		// The local DID change: the same place in the world, under a different parent.
		Test.Assert(Math.Abs(scene.GetLocalTransform(child).Position.X - 1.0f) > 0.0001f);

		// Out to the root, where the local becomes the world.
		scene.SetParent(child, EntityHandle.Invalid, true);
		AssertMatricesMatch(scene.ComposeWorldMatrix(child), before);

		// A REFUSED move leaves the local alone: nothing moved, so nothing is rewritten.
		scene.SetParent(parentB, parentB, true);
		Test.Assert(scene.GetParent(parentB) == EntityHandle.Invalid);
	}

	/// A child reparented under a CLEAN parent must still recompute.
	///
	/// The regression this pins: the update once walked only dirty ROOTS, so a freshly
	/// parented child under a settled parent kept its stale matrix until something moved
	/// the parent, and a pasted entity drew at the origin until the scene was reloaded.
	[Test]
	public static void AChildReparentedUnderACleanParentStillRecomputes()
	{
		let scene = scope Scene();
		let parent = scene.CreateEntity("parent");
		scene.SetLocalPosition(parent, .(10, 0, 0));
		scene.UpdateTransforms();

		// The paste sequence: create at the root, set the authored local, then parent.
		let child = scene.CreateEntity("child");
		scene.SetLocalPosition(child, .(0, 5, 0));
		scene.SetParent(child, parent);
		scene.UpdateTransforms();

		let world = scene.GetWorldMatrix(child);
		Test.Assert(Near(world.M[3][0], 10.0f), "the parent's offset is composed in");
		Test.Assert(Near(world.M[3][1], 5.0f), "and its own authored local");
	}

	private static void AssertMatricesMatch(Float4x4 actual, Float4x4 expected)
	{
		for (int row < 4)
		{
			for (int column < 4)
				Test.Assert(Math.Abs(actual.M[row][column] - expected.M[row][column]) < 0.001f);
		}
	}

	/// Read mid-update (a script after physics moved the entity, before UpdateTransforms), the
	/// world pose is this frame's: the cached matrix had answered last frame's. The previous
	/// matrix keeps last frame's, and after UpdateTransforms the cache agrees.
	[Test]
	public static void AWorldMatrixReadBeforeUpdateTransformsIsCurrent()
	{
		let scene = scope Scene();
		let parent = scene.CreateEntity();
		let child = scene.CreateEntity();
		let other = scene.CreateEntity();
		scene.SetLocalPosition(parent, .(10, 0, 0));
		scene.SetLocalPosition(child, .(5, 0, 0));
		scene.SetLocalPosition(other, .(0, 0, 3));
		scene.SetParent(child, parent);
		scene.UpdateTransforms();
		scene.UpdateTransforms(); // settled: the previous matrices caught up

		scene.SetLocalPosition(parent, .(20, 0, 0));
		Test.Assert(Near(scene.GetWorldPosition(parent).X, 20.0f), "moved: fresh");
		Test.Assert(Near(scene.GetWorldPosition(child).X, 25.0f), "under a moved parent: fresh");
		Test.Assert(Near(scene.GetWorldPosition(other).Z, 3.0f), "untouched: the cache");
		Test.Assert(Near(scene.GetPrevWorldMatrix(child).M[3][0], 15.0f), "last frame's, kept");

		scene.UpdateTransforms();
		Test.Assert(Near(scene.GetWorldPosition(child).X, 25.0f), "the cache agrees");
		Test.Assert(Near(scene.GetPrevWorldMatrix(child).M[3][0], 15.0f));
	}

	/// Each scene instance has its own serial, never reused (an address can be): what tells the
	/// renderer a view now shows another scene.
	[Test]
	public static void EachSceneHasItsOwnSerial()
	{
		let a = scope Scene();
		let b = scope Scene();
		Test.Assert((a.Serial != 0) && (b.Serial != 0) && (a.Serial != b.Serial));
		uint64 first;
		{
			let c = scope Scene();
			first = c.Serial;
		}
		let d = scope Scene();
		Test.Assert(d.Serial != first, "a later scene, in the same place, is another serial");
	}

	/// A scene's key is its serial as a value: the same for the same scene, another for
	/// another, a key kept past its scene matching no later one, and the zero key naming none.
	[Test]
	public static void ASceneKeyIsItsSerialAndNeverRepeats()
	{
		let first = scope Scene();
		Test.Assert(first.Key.IsAssigned);
		Test.Assert(first.Key == first.Key);
		Test.Assert(first.Key.Serial == first.Serial);
		SceneKey gone;
		{
			let going = scope Scene();
			gone = going.Key;
		}
		let later = scope Scene();
		Test.Assert(later.Key != gone);
		Test.Assert(later.Key != first.Key);
		Test.Assert(!SceneKey().IsAssigned);
	}

	/// How many times `entity` is in `moved`.
	private static int CountIn(Span<EntityHandle> moved, EntityHandle entity)
	{
		int count = 0;
		for (let listed in moved)
		{
			if (listed == entity)
				count++;
		}
		return count;
	}

	/// An entity moved in two updates before one read is listed once, with its subtree; cleared,
	/// it is listed again when it next moves.
	[Test]
	public static void AMovedListHoldsAnEntityMovedTwiceOnceWithItsSubtree()
	{
		let scene = scope Scene();
		let parent = scene.CreateEntity();
		let child = scene.CreateEntity();
		let still = scene.CreateEntity();
		scene.SetParent(child, parent);
		scene.UpdateTransforms(); // settled before the list exists: nothing to report
		let list = scene.AddMovedList();
		Test.Assert(list.IsValid);
		Test.Assert(scene.Moved(list).IsEmpty);

		scene.SetLocalPosition(parent, .(1, 0, 0));
		scene.UpdateTransforms();
		scene.SetLocalPosition(parent, .(2, 0, 0));
		scene.UpdateTransforms();
		Test.Assert(CountIn(scene.Moved(list), parent) == 1);
		Test.Assert(CountIn(scene.Moved(list), child) == 1, "moved with its parent");
		Test.Assert(CountIn(scene.Moved(list), still) == 0);
		Test.Assert(scene.Moved(list).Length == 2);

		scene.ClearMoved(list);
		Test.Assert(scene.Moved(list).IsEmpty);
		scene.UpdateTransforms(); // nothing moved
		Test.Assert(scene.Moved(list).IsEmpty);
		scene.SetLocalPosition(child, .(0, 1, 0));
		scene.UpdateTransforms();
		Test.Assert(scene.Moved(list).Length == 1, "listed again once cleared");
		Test.Assert(scene.Moved(list)[0] == child);
	}

	/// An update from outside the frame (a tool's) loses nothing a consumer reads once a frame,
	/// where the per-frame list holds only the last update's.
	[Test]
	public static void AMovedListKeepsAnUpdateFromOutsideTheFrame()
	{
		let scene = scope Scene();
		let first = scene.CreateEntity();
		let second = scene.CreateEntity();
		let list = scene.AddMovedList();
		scene.SetLocalPosition(first, .(1, 0, 0));
		scene.UpdateTransforms(); // a tool's update between two frames
		scene.SetLocalPosition(second, .(1, 0, 0));
		scene.UpdateTransforms(); // the frame's
		Test.Assert(scene.TransformsUpdatedThisFrame.Length == 1);
		Test.Assert(CountIn(scene.Moved(list), first) == 1);
		Test.Assert(CountIn(scene.Moved(list), second) == 1);
	}

	/// A destroyed entity's entry reads as invalid, and its slot's next entity is listed afresh.
	[Test]
	public static void AMovedListsDestroyedEntryReadsInvalidAndItsSlotsNextIsListedAfresh()
	{
		let scene = scope Scene();
		let gone = scene.CreateEntity();
		let list = scene.AddMovedList();
		scene.SetLocalPosition(gone, .(1, 0, 0));
		scene.UpdateTransforms();
		scene.DestroyEntity(gone);
		let next = scene.CreateEntity(); // takes the freed slot
		Test.Assert(next.Index == gone.Index);
		scene.SetLocalPosition(next, .(2, 0, 0));
		scene.UpdateTransforms();
		Test.Assert(scene.Moved(list).Length == 2);
		Test.Assert(!scene.IsValid(scene.Moved(list)[0]), "the destroyed one, never read as the next");
		Test.Assert(scene.Moved(list)[1] == next);
	}

	/// Lists are independent, a removed one is reused, and an unknown id reads empty.
	[Test]
	public static void MovedListsAreIndependentReusedAndAnUnknownIdReadsEmpty()
	{
		let scene = scope Scene();
		let entity = scene.CreateEntity();
		let a = scene.AddMovedList();
		let b = scene.AddMovedList();
		Test.Assert(!(a == b));
		scene.SetLocalPosition(entity, .(1, 0, 0));
		scene.UpdateTransforms();
		scene.ClearMoved(a);
		Test.Assert(scene.Moved(a).IsEmpty);
		Test.Assert(scene.Moved(b).Length == 1, "b's reader has not read yet");

		scene.RemoveMovedList(a);
		Test.Assert(scene.Moved(a).IsEmpty);
		let again = scene.AddMovedList();
		Test.Assert(again == a, "the slot reused, starting empty");
		Test.Assert(scene.Moved(again).IsEmpty);
		Test.Assert(scene.Moved(ChangeListId()).IsEmpty);
		scene.ClearMoved(ChangeListId()); // harmless
	}

	private static int CountOf(Span<EntityHandle> entries, EntityHandle entity)
	{
		int count = 0;
		for (let entry in entries)
		{
			if (entry == entity)
				count++;
		}
		return count;
	}

	/// An ancestor made inactive lists its subtree, each once, and one already inactive on its
	/// own is not listed.
	[Test]
	public static void AnAncestorMadeInactiveListsItsSubtreeOnce()
	{
		let scene = scope Scene();
		let root = scene.CreateEntity();
		let child = scene.CreateEntity();
		let grandchild = scene.CreateEntity();
		let off = scene.CreateEntity();
		scene.SetParent(child, root);
		scene.SetParent(grandchild, child);
		scene.SetParent(off, root);
		scene.SetActive(off, false); // inactive on its own already
		let list = scene.AddActivityList();
		Test.Assert(scene.ActivityChanged(list).IsEmpty);

		scene.SetActive(root, false);
		Test.Assert(scene.ActivityChanged(list).Length == 3, "root, child, grandchild; not off");
		Test.Assert(CountOf(scene.ActivityChanged(list), grandchild) == 1);
		Test.Assert(CountOf(scene.ActivityChanged(list), off) == 0);
		scene.SetActive(root, true); // flipped back before the read: still listed once
		Test.Assert(scene.ActivityChanged(list).Length == 3);
		Test.Assert(scene.IsEffectivelyActive(grandchild));

		scene.ClearActivityChanged(list);
		scene.SetActive(root, true); // no change: nothing listed
		Test.Assert(scene.ActivityChanged(list).IsEmpty);
		scene.SetParent(grandchild, root); // moved between active parents: still active
		Test.Assert(scene.ActivityChanged(list).IsEmpty, "a reparent that flips nothing lists nothing");
	}

	/// A reparent under an inactive parent lists the entity, though no flag of its own changed,
	/// and out from under one lists it again.
	[Test]
	public static void AReparentUnderAnInactiveParentListsTheEntity()
	{
		let scene = scope Scene();
		let hidden = scene.CreateEntity();
		let mover = scene.CreateEntity();
		scene.SetActive(hidden, false);
		let list = scene.AddActivityList();
		scene.SetParent(mover, hidden);
		Test.Assert(scene.ActivityChanged(list).Length == 1);
		Test.Assert(scene.ActivityChanged(list)[0] == mover);
		Test.Assert(!scene.IsEffectivelyActive(mover));
		scene.ClearActivityChanged(list);
		scene.SetParent(mover, .Invalid);
		Test.Assert(scene.ActivityChanged(list).Length == 1);
		Test.Assert(scene.IsEffectivelyActive(mover));

		scene.ClearActivityChanged(list);
		scene.SetActive(hidden, true);
		scene.SetActive(hidden, false);
		scene.DestroyEntity(hidden); // listed, then destroyed: its entry reads as invalid
		Test.Assert(scene.ActivityChanged(list).Length == 1);
		Test.Assert(!scene.IsValid(scene.ActivityChanged(list)[0]));
	}
}
