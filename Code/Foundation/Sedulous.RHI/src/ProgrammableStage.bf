using System;

namespace Sedulous.RHI;

/// One programmable stage: a module, the function within it, and which stage it is. An empty
/// EntryPoint means the module's own (ShaderModuleDesc.EntryPoint); see ResolvedEntryPoint.
struct ProgrammableStage
{
	public ShaderModuleHandle Module = .Invalid;
	public StringView EntryPoint = default;
	public ShaderStage Stage = .None;

	public this() {}

	/// A stage that runs its module's own entry point, the one the module was compiled for.
	public this(ShaderModuleHandle module, ShaderStage stage)
	{
		Module = module; Stage = stage;
	}

	public this(ShaderModuleHandle module, StringView entryPoint, ShaderStage stage)
	{
		Module = module; EntryPoint = entryPoint; Stage = stage;
	}

	/// The entry point this stage runs: the one it names, else its module's own. Empty when
	/// neither says, which a backend refuses (a module of several entries needs the stage to
	/// choose).
	public StringView ResolvedEntryPoint(IDevice device)
	{
		if (!EntryPoint.IsEmpty)
			return EntryPoint;
		return Module.IsValid ? device.EntryPointOf(Module) : default;
	}

	/// The same, for a backend that holds the module itself: `moduleEntryPoint` is its own.
	public StringView ResolvedEntryPoint(StringView moduleEntryPoint) => EntryPoint.IsEmpty ? moduleEntryPoint : EntryPoint;
}
