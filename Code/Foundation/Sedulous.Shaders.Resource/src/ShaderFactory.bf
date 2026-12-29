using System;
using Sedulous.Content;
using Sedulous.Core;
using Sedulous.Resource;
using System.Collections;
using Sedulous.Shaders;

namespace Sedulous.Shaders.Resource;

/// Builds a ShaderResource from an authored ShaderSource.
///
/// The build REGISTERS the sources with the shader system and invalidates the shader, so a
/// reload propagates on its own: stale variants are destroyed, the version moves, and any
/// pipeline cache watching that version rebuilds. A material depending on the shader is then
/// just an ordinary resource to resource edge.
class ShaderFactory : IResourceFactory
{
	private ShaderSystem mSystem;

	/// The system is BORROWED and must outlive this.
	public this(ShaderSystem system)
	{
		mSystem = system;
	}

	public uint64 ProductTypeId => ResourceManager.ProductTypeIdOf<ShaderResource>();
	public Type CookedType => typeof(ShaderSource);

	/// NOT async: registering sources and invalidating mutate the shared shader system, and
	/// the variants themselves compile lazily on the thread that asks for them anyway, so
	/// there is nothing here worth moving to a worker.
	public bool SupportsAsync => false;

	public Object Create(ResourceManager manager, Instance instance)
	{
		let stored = instance.ReadObject();
		if (stored == null)
			return null;
		defer delete stored;

		let source = stored as ShaderSource;
		if (source == null)
			return null;
		if (source.Name.IsEmpty)
			return null;

		// Each program, each stage with its entry point and the variant lattice the cook compiled,
		// so a request canonicalizes onto a variant the cook proved, as the corpus's do.
		let programs = scope List<ShaderProgram>();
		defer { ClearAndDeleteItems!(programs); }
		source.GetPrograms(programs);
		for (let program in programs)
		{
			mSystem.RegisterSource(program.Name, .Vertex, program.VertexSource, program.VertexEntryPoint,
				program.VertexVariantMask);
			mSystem.RegisterSource(program.Name, .Fragment, program.FragmentSource, program.FragmentEntryPoint,
				program.FragmentVariantMask);
			// Drops variants compiled from the PREVIOUS source and bumps the version, which is
			// what makes a reload observable rather than silently serving stale modules.
			mSystem.InvalidateShader(program.Name);
		}

		let product = new ShaderResource();
		product.Initialize(mSystem, source.Name);
		product.SetDepthPrograms(source.HasProgram(ShaderSource.cDepthProgramSuffix),
			source.HasProgram(ShaderSource.cPickProgramSuffix), source.DepthProgramsAlways);
		product.SetVertexVariants((ShaderFlags)source.VertexVariantMask);
		product.SetDistortionSurface(source.DistortionSurface);
		return product;
	}
}
