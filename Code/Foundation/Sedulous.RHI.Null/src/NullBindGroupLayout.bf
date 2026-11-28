using System;
using System.Collections;
using Sedulous.RHI;

namespace Sedulous.RHI.Null;

class NullBindGroupLayout : IBindGroupLayout
{
	private List<BindGroupLayoutEntry> mEntries = new .() ~ delete _;

	/// What it was made with, so a device's LayoutEntries answers as a GPU backend's does.
	public Span<BindGroupLayoutEntry> Entries => mEntries;

	public this(Span<BindGroupLayoutEntry> entries = default)
	{
		mEntries.AddRange(entries);
	}
}
