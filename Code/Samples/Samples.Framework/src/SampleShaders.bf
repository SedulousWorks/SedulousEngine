using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.RHI;
using Sedulous.Shaders;
using Sedulous.VFS;

namespace Samples.Framework;

/// Where an RHI sample's shaders come from: their files under Data/Samples/RHI, each naming its
/// entry points in its own comments (`// entry: vertex VSMain`), compiled with DXC as the sample
/// starts; or, where there is no shader compiler (Android), the pack
/// `Sedulous.Tools.ShaderPack --entries` cooks from the same files (Data/Samples/RHI/shaders.dpak).
///
/// Opened by SampleApp before the sample's OnInit, closed after its OnShutdown.
class SampleShaders
{
	/// The pack's name in the folder.
	public const String cPackFileName = "shaders.dpak";

	/// The data mount the files are in; not owned.
	private IFileSystem mData = null;
	private String mFolder = new .() ~ delete _;
	private ShaderCompiler mCompiler = null;
	private CookedShaderPack mPack = null;

	public ~this()
	{
		Close();
	}

	public bool HasCompiler => mCompiler != null;
	public bool HasPack => mPack != null;

	/// `folder` (in `data`, the data mount) holds the samples' shader files (Samples/RHI). Its
	/// shaders.dpak, if there is one, is read too, for when no compiler is: a cooked pack never
	/// wins over the files. `data` outlives this.
	public void Open(IFileSystem data, StringView folder)
	{
		Close();
		mData = data;
		mFolder.Set(folder);

		mCompiler = new ShaderCompiler();
		if (mCompiler.Initialize() case .Err)
			DeleteAndNullify!(mCompiler);

		let packPath = scope $"{folder}/{cPackFileName}";
		let stream = data.Open(packPath, .Read);
		if (stream == null)
			return;
		defer delete stream;
		mPack = new CookedShaderPack();
		if (mPack.Read(stream) case .Err)
		{
			Console.Error.WriteLine(scope $"SampleShaders: '{packPath}' could not be read");
			DeleteAndNullify!(mPack);
		}
	}

	public void Close()
	{
		DeleteAndNullify!(mCompiler);
		DeleteAndNullify!(mPack);
	}

	/// The module for one entry of `file` (relative to the folder, "Sample001_Triangle/Shader.hlsl").
	public Result<ShaderModuleHandle> Load(IDevice device, StringView file,
		// QUALIFIED: Sedulous.RHI has its own ShaderStage, a set of stages.
		Sedulous.Shaders.ShaderStage stage, StringView entryPoint, StringView label, StringView shaderModel)
	{
		if (mCompiler != null)
		{
			let path = scope $"{mFolder}/{file}";
			let stream = (mData != null) ? mData.Open(path, .Read) : null;
			defer delete stream;
			let bytes = scope List<uint8>();
			if (stream != null)
				bytes.Count = (int)stream.Size();
			if ((stream == null) || (stream.Read(bytes) != bytes.Count))
			{
				Console.Error.WriteLine(scope $"SampleShaders: no shader file '{path}'");
				return .Err;
			}
			return ShaderHelpers.CompileToModule(mCompiler, device, .((char8*)bytes.Ptr, bytes.Count), stage, entryPoint,
				label, shaderModel);
		}

		let name = ShaderPackCooker.EntryShaderName(file, entryPoint, .. scope String());
		if (mPack == null)
		{
			Console.Error.WriteLine(scope $"SampleShaders: no shader compiler and no cooked pack for '{name}'");
			return .Err;
		}
		let format = (device.Type == .DX12) ? CookedShaderFormat.Dxil : CookedShaderFormat.SpirV;
		if (!(mPack.Find(name, stage, .None, format) case .Ok(let blob)))
		{
			Console.Error.WriteLine(
				scope $"SampleShaders: '{name}' is not in the cooked pack (Sedulous.Tools.ShaderPack --entries)");
			return .Err;
		}
		var desc = ShaderModuleDesc();
		desc.Code = blob;
		desc.Label = label;
		desc.EntryPoint = entryPoint;
		return device.CreateShaderModule(desc);
	}
}
