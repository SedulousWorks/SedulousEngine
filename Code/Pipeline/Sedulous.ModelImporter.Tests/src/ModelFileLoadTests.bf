using System;
using System.Collections;
using System.Threading;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Model;
using Sedulous.Model.IO;
using Sedulous.VFS;

namespace Sedulous.ModelImporter.Tests;

/// A model load uses loaders of its own: a loader keeps the file it reads until it goes, so one
/// another load could reach would have its data freed or reset under it.
class ModelFileLoadTests
{
	/// A loader stand-in that claims glTF and counts the loads that reach it.
	class ClaimingLoader : IModelLoader
	{
		public int Loads;
		public bool SupportsExtension(StringView @extension) => @extension == ".gltf";
		public ModelLoadResult Load(StringView path, Sedulous.Model.Model model)
		{
			Loads++;
			return .ParseError;
		}
	}

	private static void Character(String outPath)
	{
		let dataRoot = FindDataRoot(.. scope String());
		if (!dataRoot.IsEmpty)
			PathJoin(dataRoot, "Samples/Models/QuaterniusCharacter/glTF/Character.gltf", outPath);
	}

	[Test]
	public static void ALoadUsesLoadersOfItsOwnNeverOneStandingInTheRegistry()
	{
		let path = Character(.. scope .());
		if (path.IsEmpty)
			return;
		let standing = scope ClaimingLoader();
		ModelLoaderRegistry.Register(standing);
		let model = scope Model();
		let result = ModelFileLoad.Load(path, model);
		ModelLoaderRegistry.Unregister(standing);
		Test.Assert(result == .Ok);
		Test.Assert(standing.Loads == 0);
		Test.Assert(model.Meshes.Length > 0);
	}

	[Test]
	public static void LoadsOnSeveralThreadsAtOnceEachReadTheirFileWhole()
	{
		let path = Character(.. scope .());
		if (path.IsEmpty)
			return;
		let reference = scope Model();
		Test.Assert(ModelFileLoad.Load(path, reference) == .Ok);

		const int cLoads = 8;
		ModelLoadResult[cLoads] results = default;
		int[cLoads] meshes = default;
		let threads = scope List<Thread>();
		defer { for (let thread in threads) delete thread; }
		for (int i < cLoads)
		{
			let index = i;
			let thread = new Thread(new [&results, &meshes, =path, =index] () =>
				{
					let model = scope Model();
					results[index] = ModelFileLoad.Load(path, model);
					meshes[index] = model.Meshes.Length;
				});
			threads.Add(thread);
			thread.Start(false);
		}
		for (let thread in threads)
			thread.Join();
		for (int i < cLoads)
		{
			Test.Assert(results[i] == .Ok);
			Test.Assert(meshes[i] == reference.Meshes.Length);
		}
	}
}
