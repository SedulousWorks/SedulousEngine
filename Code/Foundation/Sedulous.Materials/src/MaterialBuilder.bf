using System;
using Sedulous.Core;
using Sedulous.RHI;
using Sedulous.Shaders;

namespace Sedulous.Materials;

/// A fluent builder for authoring a material in code.
///
/// It does the two things that are tedious and easy to get subtly wrong by hand: laying the
/// uniform buffer out with the alignment the shader side expects, and handing out binding
/// ordinals in declaration order.
///
/// The builder OWNS the material until Build takes it, so a builder abandoned part way
/// through frees what it had started.
class MaterialBuilder
{
	private Material mMaterial ~ delete _;
	private uint32 mUniformOffset = 0;
	private uint32 mBinding = 0;

	public this(StringView name)
	{
		mMaterial = new Material();
		mMaterial.Name.Set(name);
	}

	public MaterialBuilder Shader(StringView shaderName)
	{
		mMaterial.ShaderName.Set(shaderName);
		// The config's view points at the material's OWN storage, so the two cannot drift
		// and the view lives exactly as long as the material.
		mMaterial.Pipeline.ShaderName = mMaterial.ShaderName;
		return this;
	}

	public MaterialBuilder Flags(ShaderFlags flags)
	{
		mMaterial.ShaderFlags = flags;
		mMaterial.Pipeline.ShaderFlags = flags;
		return this;
	}

	public MaterialBuilder VertexLayout(VertexLayoutType layout)
	{
		mMaterial.Pipeline.VertexLayout = layout;
		return this;
	}

	/// The group of an effect the material's shader declares (its variant flag in the shader's
	/// vertex variants), at the effect's defaults, from the effect's table: the shader system's
	/// (ShaderSystem.FindEffect, EffectForFlag). A builder without one makes a material without
	/// the group.
	public MaterialBuilder Effect(ShaderEffect effect)
	{
		mMaterial.AddEffectGroup(effect);
		return this;
	}

	public MaterialBuilder Blend(BlendMode mode)
	{
		mMaterial.Pipeline.BlendMode = mode;
		return this;
	}

	public MaterialBuilder Depth(DepthMode mode)
	{
		mMaterial.Pipeline.DepthMode = mode;
		return this;
	}

	public MaterialBuilder Cull(CullModeConfig mode)
	{
		mMaterial.Pipeline.CullMode = mode;
		return this;
	}

	public MaterialBuilder DoubleSided()
	{
		mMaterial.Pipeline.CullMode = .None;
		return this;
	}

	/// Alpha blended and depth READ ONLY, which is the pair that makes a transparent draw
	/// behave: writing depth would occlude whatever blends after it.
	public MaterialBuilder Transparent()
	{
		mMaterial.Pipeline.BlendMode = .AlphaBlend;
		mMaterial.Pipeline.DepthMode = .ReadOnly;
		return this;
	}

	public MaterialBuilder Additive()
	{
		mMaterial.Pipeline.BlendMode = .Additive;
		mMaterial.Pipeline.DepthMode = .ReadOnly;
		return this;
	}

	// ---- uniform properties ----

	public MaterialBuilder Float(StringView name, float value = 0.0f)
	{
		AddUniform(name, .Float, 4);
		mMaterial.AllocateDefaultUniformData();
		mMaterial.SetDefaultFloat(name, value);
		return this;
	}

	public MaterialBuilder Float2(StringView name, Float2 value = .Zero)
	{
		AddUniform(name, .Float2, 8);
		mMaterial.AllocateDefaultUniformData();
		mMaterial.SetDefaultFloat2(name, value);
		return this;
	}

	/// A three component vector occupies SIXTEEN bytes, not twelve: that is the std140 rule
	/// every backend agrees on, and packing it tightly puts every following member at an
	/// offset the shader does not read from.
	public MaterialBuilder Float3(StringView name, Float3 value = .Zero)
	{
		AddUniform(name, .Float3, 12);
		mMaterial.AllocateDefaultUniformData();
		mMaterial.SetDefaultFloat3(name, value);
		return this;
	}

	public MaterialBuilder Float4(StringView name, Float4 value = .Zero)
	{
		AddUniform(name, .Float4, 16);
		mMaterial.AllocateDefaultUniformData();
		mMaterial.SetDefaultFloat4(name, value);
		return this;
	}

	/// An authored colour (sRGB rgba); the GPU sees it linear. White by default rather than
	/// transparent black.
	public MaterialBuilder Color(StringView name, Float4 value = .(1, 1, 1, 1))
	{
		AddUniform(name, .Color, 16);
		mMaterial.AllocateDefaultUniformData();
		mMaterial.SetDefaultFloat4(name, value);
		return this;
	}

	/// An authored colour with an intensity: sRGB rgb, a linear intensity in w, for a glow
	/// above white.
	public MaterialBuilder ColorHdr(StringView name, Float4 colorAndIntensity)
	{
		AddUniform(name, .ColorHdr, 16);
		mMaterial.AllocateDefaultUniformData();
		mMaterial.SetDefaultFloat4(name, colorAndIntensity);
		return this;
	}

	// ---- resource properties ----

	public MaterialBuilder Texture(StringView name, TextureViewHandle defaultView = .Invalid)
	{
		AddResource(name, .Texture2D);
		if (defaultView.IsValid)
			mMaterial.SetDefaultTexture(name, defaultView);
		return this;
	}

	public MaterialBuilder TextureCube(StringView name, TextureViewHandle defaultView = .Invalid)
	{
		AddResource(name, .TextureCube);
		if (defaultView.IsValid)
			mMaterial.SetDefaultTexture(name, defaultView);
		return this;
	}

	public MaterialBuilder Sampler(StringView name, SamplerHandle defaultSampler = .Invalid)
	{
		AddResource(name, .Sampler);
		if (defaultSampler.IsValid)
			mMaterial.SetDefaultSampler(name, defaultSampler);
		return this;
	}

	/// Finishes and yields the material. THE CALLER OWNS what comes back, and the builder
	/// is empty afterwards.
	public Material Build()
	{
		mMaterial.AllocateDefaultUniformData();
		let finished = mMaterial;
		mMaterial = null;
		return finished;
	}

	/// Lays a uniform out by HLSL's cbuffer packing (ShaderProperties.PackCbufferMember, the rule
	/// a properties block's generated cbuffer follows too), so the offsets are where the shader
	/// reads: a float after a float3 shares its row, a float2 never straddles one.
	private void AddUniform(StringView name, MaterialPropertyType type, uint32 size)
	{
		var def = MaterialPropertyDef();
		def.Name = name;
		def.Type = type;
		def.Binding = mBinding;
		def.Offset = ShaderProperties.PackCbufferMember(ref mUniformOffset, size);
		def.Size = size;
		mMaterial.AddProperty(def);
		mBinding++;
	}

	private void AddResource(StringView name, MaterialPropertyType type)
	{
		var def = MaterialPropertyDef();
		def.Name = name;
		def.Type = type;
		def.Binding = mBinding++;
		mMaterial.AddProperty(def);
	}
}
