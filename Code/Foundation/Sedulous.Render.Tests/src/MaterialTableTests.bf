using System;
using Sedulous.Core;
using Sedulous.RHI;
using Sedulous.RHI.Null;
using Sedulous.Render;

namespace Sedulous.Render.Tests;

/// The material table: each material's constants in rows of their own in one buffer, uploaded when
/// they change and not otherwise, their rows taken again once given back.
class MaterialTableTests
{
	/// A Null device and the table; Upload records one frame's copy.
	private class Bed
	{
		public NullDevice Device = new .() ~ delete _;
		public MaterialTable Table;
		private ICommandPool mPool;
		private uint32 mFrame = 0;

		public this()
		{
			Table = new .(Device, 2);
			mPool = Device.CreateCommandPool(.Graphics).Value;
		}

		public ~this()
		{
			delete Table;
			Table = null;
			Device.DestroyCommandPool(ref mPool);
		}

		public InstanceTableFrameStats Upload()
		{
			var encoder = mPool.CreateEncoder().Value;
			Table.Upload(encoder, mFrame++ % 2);
			mPool.DestroyEncoder(ref encoder);
			return Table.FrameStats;
		}
	}

	private static Span<uint8> Bytes(float* values, int count) => .((uint8*)values, count * sizeof(float));

	[Test]
	public static void ConstantsKeepTheirConstantBuffersRowsAShortLastOnePaddedWithZeros()
	{
		let bed = scope Bed();
		Test.Assert(MaterialTable.RowsFor(0) == 0);
		Test.Assert(MaterialTable.RowsFor(16) == 1);
		Test.Assert(MaterialTable.RowsFor(24) == 2);
		let other = bed.Table.Allocate(1);
		let first = bed.Table.Allocate(2);
		Test.Assert(first != other);
		float[6] constants = .(1, 2, 3, 4, 5, 6);
		bed.Table.Write(first, Bytes(&constants, 6));
		Test.Assert(bed.Table.Row(first).X == 1.0f);
		Test.Assert(bed.Table.Row(first).W == 4.0f);
		Test.Assert(bed.Table.Row(first + 1).Y == 6.0f);
		Test.Assert(bed.Table.Row(first + 1).Z == 0.0f);
		Test.Assert(bed.Table.Row(other).X == 0.0f);
		Test.Assert(bed.Table.Allocate(0) == MaterialTable.cNoRow);
	}

	[Test]
	public static void OnlyRowsThatChangedAreUploadedAndAFrameWithoutOneRecordsNothing()
	{
		let bed = scope Bed();
		let a = bed.Table.Allocate(4);
		let b = bed.Table.Allocate(4);
		float[16] constants = .();
		constants[0] = 1.0f;
		bed.Table.Write(a, Bytes(&constants, 16));
		bed.Table.Write(b, Bytes(&constants, 16));
		Test.Assert(bed.Upload().Bytes == 8 * MaterialTable.cRowBytes);
		Test.Assert(bed.Table.Buffer.IsValid);

		// The same constants again change nothing.
		bed.Table.Write(a, Bytes(&constants, 16));
		let rest = bed.Upload();
		Test.Assert(rest.Written == 0);
		Test.Assert(rest.Copies == 0);
		Test.Assert(rest.Transitions == 0);

		// One value of one material: its row alone, once, however often it was written.
		constants[5] = 2.0f;
		bed.Table.Write(b, Bytes(&constants, 16));
		constants[5] = 3.0f;
		bed.Table.Write(b, Bytes(&constants, 16));
		let edited = bed.Upload();
		Test.Assert(edited.Written == 1);
		Test.Assert(edited.Bytes == MaterialTable.cRowBytes);
		Test.Assert(bed.Table.Row(b + 1).Y == 3.0f);
		Test.Assert(bed.Table.Row(a + 1).Y == 0.0f);
	}

	[Test]
	public static void RowsGivenBackAreTakenAgainByTheSameLengthZeroedAndNoOther()
	{
		let bed = scope Bed();
		let a = bed.Table.Allocate(2);
		let b = bed.Table.Allocate(2);
		float[8] constants = .(1, 2, 3, 4, 5, 6, 7, 8);
		bed.Table.Write(a, Bytes(&constants, 8));
		bed.Upload();
		bed.Table.Free(a, 2);
		bed.Table.Free(MaterialTable.cNoRow, 2); // none to give back

		let longer = bed.Table.Allocate(3);
		Test.Assert(longer != a);
		Test.Assert(longer != b);
		let rows = bed.Table.RowCount;
		Test.Assert(bed.Table.Allocate(2) == a);
		Test.Assert(bed.Table.RowCount == rows);
		Test.Assert(bed.Table.Row(a).X == 0.0f);
		Test.Assert(bed.Upload().Written == 5, "the three new rows and the two taken again");
	}

	[Test]
	public static void OutgrownTheBufferIsMadeAgainAndFilledWhole()
	{
		let bed = scope Bed();
		let first = bed.Table.Allocate(4);
		bed.Upload();
		let generation = bed.Table.Generation;
		let capacity = GpuRecordBuffer<Float4>.cInitialSlots;
		while (bed.Table.RowCount <= capacity)
			bed.Table.Allocate(4);
		let grown = bed.Upload();
		Test.Assert(grown.Grew);
		Test.Assert(bed.Table.Generation == generation + 1);
		Test.Assert(grown.Bytes == (uint64)bed.Table.RowCount * MaterialTable.cRowBytes);
		Test.Assert(first == 0);
	}
}
