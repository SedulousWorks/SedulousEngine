using System;
using System.Collections;

namespace Sedulous.Shaders;

/// One stage to cook: what its variants share. It holds its own copies, so a gathered stage
/// outlives the reading of its file.
class StageCook
{
	public String Name = new .() ~ delete _;
	public ShaderStage Stage = .Vertex;
	public String Source = new .() ~ delete _;
	public String EntryPoint = new .() ~ delete _;
	/// Names the source in errors.
	public String SourceName = new .() ~ delete _;
	public List<String> IncludePaths = new .() ~ DeleteContainerAndItems!(_);
}

/// One variant of a gathered stage in one format: what to cook, then its blob or its error.
class VariantCook
{
	/// Into ShaderCooks.Stages.
	public int StageIndex = 0;
	public ShaderFlags Flags = .None;
	public CookedShaderFormat Format = .SpirV;
	public bool Success = false;
	public List<uint8> Blob = new .() ~ delete _;
	public String Error = new .() ~ delete _;
}

/// The stages and variants a cook gathers before it compiles any of them.
class ShaderCooks
{
	public List<StageCook> Stages = new .() ~ DeleteContainerAndItems!(_);
	public List<VariantCook> Variants = new .() ~ DeleteContainerAndItems!(_);
}
