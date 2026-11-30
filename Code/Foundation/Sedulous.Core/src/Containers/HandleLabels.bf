using System;
using System.Collections;
using System.Threading;

namespace Sedulous.Core;

/// What a debugger shows beside a handle: its owner's words for it (a resource's label, and
/// whether it is live). Each owner of a pool registers a function that describes a handle of it,
/// by the handle type's noun ("Buffer", "TextureView") and the pool's id; DebugHandleLabel, which
/// gdb or the IDE's immediate window can call in a live process, finds the one for a handle.
static class HandleLabels
{
	/// Appends the owner's description of the handle with this index and generation to `outText`.
	public typealias DescribeFn = function void(void* context, uint32 index, uint32 generation, String outText);

	private class Owner
	{
		public String Noun ~ delete _;
		public uint32 PoolId;
		public DescribeFn Describe;
		public void* Context;
	}

	private static Monitor sLock = new .() ~ delete _;
	private static List<Owner> sOwners = new .() ~ DeleteContainerAndItems!(_);
	/// What DebugHandleLabel answers in: one buffer, overwritten by the next call.
	private static char8[256] sAnswer;

	public static void Register(StringView noun, uint32 poolId, DescribeFn describe, void* context)
	{
		let owner = new Owner();
		owner.Noun = new String(noun);
		owner.PoolId = poolId;
		owner.Describe = describe;
		owner.Context = context;
		using (sLock.Enter())
			sOwners.Add(owner);
	}

	public static void Unregister(StringView noun, uint32 poolId)
	{
		using (sLock.Enter())
		{
			for (let owner in sOwners)
			{
				if ((owner.PoolId == poolId) && (owner.Noun == noun))
				{
					@owner.Remove();
					delete owner;
					return;
				}
			}
		}
	}

	/// The owner's description of a handle of type `noun` with this index and generation,
	/// appended to `outText`; nothing when no owner of its pool is registered.
	public static void Describe(StringView noun, uint32 index, uint32 generation, String outText)
	{
		let poolId = generation >> HandlePoolIds.cPoolIdShift;
		using (sLock.Enter())
		{
			for (let owner in sOwners)
			{
				if ((owner.PoolId == poolId) && (owner.Noun == noun))
				{
					owner.Describe(owner.Context, index, generation, outText);
					return;
				}
			}
		}
	}

	/// For debuggers: Describe, as a C string in one buffer the next call overwrites. Not for code.
	[Export, CLink]
	public static char8* DebugHandleLabel(char8* noun, uint32 index, uint32 generation)
	{
		let text = scope String();
		Describe(StringView(noun), index, generation, text);
		let length = Math.Min(text.Length, sAnswer.Count - 1);
		Internal.MemCpy(&sAnswer[0], text.Ptr, length);
		sAnswer[length] = 0;
		return &sAnswer[0];
	}
}
