using System;
using Sedulous.Core;
using Sedulous.RHI;
using Sedulous.RHI.Null;

namespace Sedulous.RHI.Null.Tests;

/// Buffers by handle, and when a destroyed one is really freed. A destroyed buffer's handle is
/// stale at once; the buffer itself waits until every recording begun before the destroy has been
/// submitted or discarded, and until those submissions complete (the tracker's rule, on its own
/// and through the null device, whose submissions complete as they are made).
class BufferLifetimeTests
{
	/// An object the tracker frees: counts its frees.
	class Freed
	{
		public int Count;
	}

	static void CountFree(void* context, Object held)
	{
		((Freed)Internal.UnsafeCastToObject(context)).Count++;
	}

	static void CollectAt(SubmissionTracker tracker, uint64 completed)
	{
		uint64[1] values = .(completed);
		tracker.Collect(values);
	}

	static void Retire(SubmissionTracker tracker, Freed freed)
	{
		tracker.Retire(freed, => CountFree, Internal.UnsafeCastToPtr(freed));
	}

	static BufferHandle Make(IDevice device, uint64 size = 256)
	{
		var desc = BufferDesc();
		desc.Label = "BufferLifetimeTests";
		desc.Size = size;
		desc.Usage = .Uniform;
		return device.CreateBuffer(desc).Value;
	}

	static uint64 BufferBytes(IDevice device) => ((NullDevice)device).Counters().BufferBytes;

	[Test]
	public static void ARetiredObjectWaitsForTheSubmissionsMadeBeforeItAndNoOthers()
	{
		let tracker = scope SubmissionTracker();
		let queue = tracker.AddQueue();
		let freed = scope Freed();
		let first = tracker.NextSubmission(queue);
		Retire(tracker, freed);
		CollectAt(tracker, 0);
		Test.Assert(freed.Count == 0); // the submission before it has not completed
		let later = tracker.NextSubmission(queue);
		CollectAt(tracker, first);
		Test.Assert(freed.Count == 1); // a submission after the retire is not waited for
		Test.Assert(later > first);
		Test.Assert(tracker.RetiredCount == 0);
	}

	[Test]
	public static void OneRecordedBeforeTheDestroyAndSubmittedAfterItHoldsTheObjectToThatSubmission()
	{
		let tracker = scope SubmissionTracker();
		let queue = tracker.AddQueue();
		let freed = scope Freed();
		// A frame's commands are recorded, then an upload destroys a buffer and submits, then the
		// frame's commands are submitted.
		let frame = tracker.Begin();
		Retire(tracker, freed);
		let upload = tracker.Begin();
		let uploadValue = tracker.NextSubmission(queue);
		tracker.End(upload, queue, uploadValue);
		CollectAt(tracker, uploadValue);
		Test.Assert(freed.Count == 0); // the frame's commands are still open
		let frameValue = tracker.NextSubmission(queue);
		tracker.End(frame, queue, frameValue);
		CollectAt(tracker, uploadValue);
		Test.Assert(freed.Count == 0); // submitted, not complete
		CollectAt(tracker, frameValue);
		Test.Assert(freed.Count == 1);
	}

	[Test]
	public static void ARecordingDiscardedUnsubmittedHoldsNothingBackAndOneBegunAfterTheDestroyIsNotWaitedFor()
	{
		let tracker = scope SubmissionTracker();
		let queue = tracker.AddQueue();
		let freed = scope Freed();
		let abandoned = tracker.Begin();
		Retire(tracker, freed);
		let after = tracker.Begin(); // cannot name the destroyed object
		CollectAt(tracker, 0);
		Test.Assert(freed.Count == 0);
		tracker.End(abandoned); // discarded: never submitted
		CollectAt(tracker, 0);
		Test.Assert(freed.Count == 1); // the open later recording did not hold it
		tracker.End(after, queue, tracker.NextSubmission(queue));
		tracker.End(after, queue, 99); // a second end does nothing
	}

	[Test]
	public static void QueuesAreWaitedForEachOnItsOwn()
	{
		let tracker = scope SubmissionTracker();
		let graphics = tracker.AddQueue();
		let compute = tracker.AddQueue();
		let freed = scope Freed();
		let g = tracker.NextSubmission(graphics);
		let c = tracker.NextSubmission(compute);
		Retire(tracker, freed);
		uint64[2] completed = .(g, 0);
		tracker.Collect(completed);
		Test.Assert(freed.Count == 0); // compute's submission still running
		completed[1] = c;
		tracker.Collect(completed);
		Test.Assert(freed.Count == 1);
	}

	[Test]
	public static void TheTrackerFreesWhatItStillHoldsWhenItGoes()
	{
		let freed = scope Freed();
		{
			let tracker = scope SubmissionTracker();
			let queue = tracker.AddQueue();
			tracker.NextSubmission(queue);
			Retire(tracker, freed);
			Retire(tracker, freed);
		}
		Test.Assert(freed.Count == 2);
	}

	[Test]
	public static void ADestroyedBuffersHandleIsStaleAtOnceEveryCopyOfItAndEveryCallOnItDoesNothing()
	{
		let backend = NullRhi.CreateBackend();
		defer delete backend;
		let device = backend.EnumerateAdapters()[0].CreateDevice(.()).Value;
		var buffer = Make(device);
		let copy = buffer;
		Test.Assert(device.Describe(buffer) != null);
		Test.Assert(device.Describe(buffer).Size == 256);
		Test.Assert(device.Map(buffer) != null);
		device.Unmap(buffer);

		device.DestroyBuffer(ref buffer);
		Test.Assert(!buffer.IsValid); // the caller's own copy is cleared
		Test.Assert(device.Describe(copy) == null);
		Test.Assert(device.Map(copy) == null);
		device.Unmap(copy); // does nothing
		device.FlushRange(copy, 0, 16); // does nothing
		var again = copy;
		device.DestroyBuffer(ref again); // destroying twice does nothing
		Test.Assert(!again.IsValid);

		// A new buffer in the freed slot is a different handle; the old one still names nothing.
		var next = Make(device, 64);
		Test.Assert(next.Index == copy.Index);
		Test.Assert(next != copy);
		Test.Assert(device.Describe(copy) == null);
		Test.Assert(device.Describe(next).Size == 64);
		device.DestroyBuffer(ref next);
	}

	[Test]
	public static void ABufferDestroyedWhileARecordingMadeBeforeItIsOpenIsFreedAtThatRecordingsSubmit()
	{
		let backend = NullRhi.CreateBackend();
		defer delete backend;
		let device = backend.EnumerateAdapters()[0].CreateDevice(.()).Value;
		let before = BufferBytes(device);
		var buffer = Make(device, 1024);
		Test.Assert(BufferBytes(device) == before + 1024);

		var pool = device.CreateCommandPool(.Graphics).Value;
		var encoder = pool.CreateEncoder().Value; // recording begins
		device.DestroyBuffer(ref buffer);
		Test.Assert(BufferBytes(device) == before + 1024); // the open recording may name it
		let commandBuffer = encoder.Finish();
		pool.DestroyEncoder(ref encoder); // finished: its command buffer still holds the recording
		Test.Assert(BufferBytes(device) == before + 1024);
		ICommandBuffer[1] commandBuffers = .(commandBuffer);
		device.GetQueue(.Graphics, 0).Submit(commandBuffers);
		Test.Assert(BufferBytes(device) == before); // submitted and (here) complete: freed
		device.DestroyCommandPool(ref pool);
	}

	[Test]
	public static void APoolsResetDiscardsWhatItNeverSubmittedAndABufferItHeldBackGoes()
	{
		let backend = NullRhi.CreateBackend();
		defer delete backend;
		let device = backend.EnumerateAdapters()[0].CreateDevice(.()).Value;
		let before = BufferBytes(device);
		var buffer = Make(device, 512);
		var pool = device.CreateCommandPool(.Graphics).Value;
		let encoder = pool.CreateEncoder().Value;
		encoder.Finish(); // never submitted
		device.DestroyBuffer(ref buffer);
		Test.Assert(BufferBytes(device) == before + 512);
		pool.Reset();
		device.DestroyBuffer(ref buffer); // nothing: a collect happens on the next destroy or submit
		var other = Make(device, 16);
		device.DestroyBuffer(ref other); // collects
		Test.Assert(BufferBytes(device) == before);
		device.DestroyCommandPool(ref pool);
	}

	[Test]
	public static void ABufferHandleFromOneDeviceIsRefusedByAnother()
	{
		let backend = NullRhi.CreateBackend();
		defer delete backend;
		let a = backend.EnumerateAdapters()[0].CreateDevice(.()).Value;
		let b = backend.EnumerateAdapters()[0].CreateDevice(.()).Value;
		var fromA = Make(a, 32);
		var fromB = Make(b, 48);
		Test.Assert(fromA.Index == fromB.Index); // the same slot in each device's table
		Test.Assert(b.Describe(fromA) == null);
		Test.Assert(a.Describe(fromB) == null);
		Test.Assert(a.Describe(fromA).Size == 32);
		a.DestroyBuffer(ref fromA);
		b.DestroyBuffer(ref fromB);
	}

	[Test]
	public static void ABufferLeftWhenItsDeviceGoesIsFreedWithIt()
	{
		let backend = NullRhi.CreateBackend();
		defer delete backend;
		let device = backend.EnumerateAdapters()[0].CreateDevice(.()).Value;
		var pool = device.CreateCommandPool(.Graphics).Value;
		Test.Assert(pool.CreateEncoder() case .Ok); // a recording never ended holds a destroyed buffer back
		var held = Make(device, 8);
		device.DestroyBuffer(ref held);
		Make(device, 8); // never destroyed
		Test.Assert(((NullDevice)device).RetiredCount == 1);
		device.DestroyCommandPool(ref pool);
		// The device frees both as it goes; the leak checker would say otherwise.
	}
}
