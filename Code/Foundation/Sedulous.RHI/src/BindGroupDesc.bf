using System;

namespace Sedulous.RHI;

struct BindGroupDesc
{
	public BindGroupLayoutHandle Layout = .Invalid;
	public Span<BindGroupEntry> Entries = default;
	public StringView Label = default;

	public this() {}
}
