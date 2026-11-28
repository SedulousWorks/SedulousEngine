using System;

namespace Sedulous.RHI;

struct ComputePipelineDesc
{
	public PipelineLayoutHandle Layout = .Invalid;
	public ProgrammableStage Compute = .();
	public PipelineCacheHandle Cache = .Invalid;
	public StringView Label = default;

	public this() {}
}
