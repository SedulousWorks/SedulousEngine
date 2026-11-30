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
	/// The lines the device reports a stale use with that name `needle`.
	public class StaleLines
	{
		public String Needle = new .() ~ delete _;
		public int Count;

		public void Take(StringView line)
		{
			if (line.Contains("[RHI] stale") && line.Contains(Needle))
				Count++;
		}
	}

	/// A resource's label is the device's to tell, before and after its destroy, and a stale use
	/// is reported once per handle, by that label. A liveness question is never reported.
	[Test]
	public static void ALabelIsKeptPastTheDestroyAndAStaleUseIsReportedOnceByIt()
	{
		let device = scope NullDevice();
		var desc = BufferDesc();
		desc.Size = 64;
		desc.Usage = .Uniform;
		desc.Label = "label.probe.buffer";
		var buffer = device.CreateBuffer(desc).Value;
		let label = scope String();
		device.GetLabel(buffer, label);
		Test.Assert(label == "label.probe.buffer");
		let kept = buffer;
		device.DestroyBuffer(ref buffer);
		label.Clear();
		device.GetLabel(kept, label);
		Test.Assert(label == "label.probe.buffer", "remembered after the destroy");

		let lines = scope StaleLines();
		lines.Needle.Set("label.probe.buffer");
		RhiLog.SetSink(scope => lines.Take);
		defer RhiLog.SetSink(null);
		Test.Assert(device.Describe(kept) == null);
		Test.Assert(device.Map(kept) == null);
		var again = kept;
		device.DestroyBuffer(ref again); // a second destroy is a stale use too
		Test.Assert(lines.Count == 1, "once per handle, named");

		// A label is copied at creation: the caller's string may go.
		let transient = scope String("label.probe.copied");
		desc.Label = transient;
		var copied = device.CreateBuffer(desc).Value;
		transient.Set("something else");
		label.Clear();
		device.GetLabel(copied, label);
		Test.Assert(label == "label.probe.copied");
		device.DestroyBuffer(ref copied);

		// One made without a label is reported as that, not as long gone.
		desc.Label = default;
		var unlabelled = device.CreateBuffer(desc).Value;
		let unlabelledKept = unlabelled;
		device.DestroyBuffer(ref unlabelled);
		lines.Needle.Set("last created as '(no label)'");
		lines.Count = 0;
		Test.Assert(device.Map(unlabelledKept) == null);
		Test.Assert(lines.Count == 1, "named as having no label");
		// One the table never knew (another slot of its pool) is long gone, or another device's.
		lines.Needle.Set(": destroyed long ago, or another device's");
		Test.Assert(device.Map(BufferHandle(40, kept.Generation)) == null);
		Test.Assert(lines.Count == 2, "named as long gone");
		lines.Count = 1; // as the view checks below expect

		// Whether a view is live is a question that expects a stale one: never reported.
		var textureDesc = TextureDesc.RenderTarget(.RGBA8Unorm, 4, 4);
		var texture = device.CreateTexture(textureDesc).Value;
		var viewDesc = TextureViewDesc();
		viewDesc.Label = "label.probe.view";
		var view = device.CreateTextureView(texture, viewDesc).Value;
		let keptView = view;
		device.DestroyTextureView(ref view);
		device.DestroyTexture(ref texture);
		lines.Needle.Set("label.probe.view");
		Test.Assert(!device.IsLive(keptView));
		Test.Assert(lines.Count == 1, "IsLive reported nothing");
		Test.Assert(device.TextureOf(keptView) == .Invalid);
		Test.Assert(lines.Count == 2, "a use of it is");
	}

	/// A debugger reads a handle's label through Core, by the handle type's noun and its pool.
	[Test]
	public static void ADebuggerReadsAHandlesLabelThroughCoreByItsNounAndPool()
	{
		let device = scope NullDevice();
		var desc = BufferDesc();
		desc.Size = 64;
		desc.Usage = .Uniform;
		desc.Label = "debugger.probe";
		var buffer = device.CreateBuffer(desc).Value;
		Test.Assert(StringView(HandleLabels.DebugHandleLabel("Buffer", buffer.Index, buffer.Generation)) == "'debugger.probe'");
		let kept = buffer;
		device.DestroyBuffer(ref buffer);
		Test.Assert(StringView(HandleLabels.DebugHandleLabel("Buffer", kept.Index, kept.Generation)) == "stale (was 'debugger.probe')");
		// Another type's pool of the same id knows nothing of it.
		Test.Assert(StringView(HandleLabels.DebugHandleLabel("Texture", kept.Index, kept.Generation)) == "stale");
		// A pool nothing registered answers empty.
		Test.Assert(StringView(HandleLabels.DebugHandleLabel("NoSuchThing", 0, 1 << 24)).IsEmpty);
	}
}
