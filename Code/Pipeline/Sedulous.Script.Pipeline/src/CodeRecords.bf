using System;
using System.Collections;
using Sedulous.Core.IO;
using Sedulous.Pipeline.Core;
using Sedulous.Pipeline.Importer;
using Sedulous.Script;
using Sedulous.Script.Resource;
using Sedulous.VFS;

namespace Sedulous.Script.Pipeline;

/// The records the cook builds a project's code from (CookDriver.SetCode), made from walking Code/
/// and from the native classes built in.
static class CodeRecords
{
	/// Appends to `outRecords` (the caller's) the project's code, from walking Code/ through
	/// `sources` and from the native classes built in: a script file of a registered language, named
	/// by its path within Code/; a language's project file, one assembly per folder; each class a
	/// file of a language that builds per project declares, by its name, naming its assembly; each
	/// native behavior class, by its full name. Each record's id is made from its language and that
	/// key (BehaviorKeys), so it is the same on every machine and nothing stores it. `passBy` says
	/// whether a path within Code/ (a folder's, or a file's) is no code of the project's (a build's
	/// output, an outside editor's files); null passes nothing by. Reads the registries: call it on
	/// the thread that owns them.
	public static void List(IFileSystem sources, delegate bool(StringView pathInCode, bool folder) passBy, List<CodeRecord> outRecords)
	{
		let files = scope List<String>();
		defer { ClearAndDeleteItems!(files); }
		if (let enumerable = sources as IEnumerableFileSystem)
			ListCode(enumerable, SourceGroups.Code, "", passBy, files);

		// The project files first: a class of a language that builds per project names the
		// assembly of the nearest one above it.
		let projects = scope List<Project>();
		defer { ClearAndDeleteItems!(projects); }
		let suffix = scope String();
		let language = scope String();
		for (let file in files)
		{
			ImportPaths.ExtensionLower(file, suffix..Clear());
			ScriptAssemblyCooks.LanguageOfProject(suffix, language);
			if (language.IsEmpty)
				continue;
			let project = projects.Add(.. new Project());
			project.Language.Set(language);
			PathParent(file, project.Folder);
			project.Id = BehaviorKeys.ScriptAssemblyId(language, project.Folder);
			let asset = new ScriptAssemblyAsset();
			asset.FileName.Set(scope $"{SourceGroups.Code}/{file}");
			asset.Language.Set(language);
			Add(outRecords, project.Id, file, PathFilename(file, .. scope .()), asset, language, "");
		}

		let reading = scope AssetBuildContext();
		reading.Sources = sources;
		let text = scope String();
		let classes = scope List<String>();
		defer { ClearAndDeleteItems!(classes); }
		for (let file in files)
		{
			ImportPaths.ExtensionLower(file, suffix..Clear());
			ScriptLanguageCooks.LanguageOf(suffix, language);
			if (language.IsEmpty)
				continue;
			let sourcePath = scope $"{SourceGroups.Code}/{file}";
			let cook = ScriptLanguageCooks.Find(language);
			if ((cook != null) && cook.BuildsInAssembly)
			{
				let holder = HolderOf(projects, language, file);
				if ((holder != null) && (AssetSource.ReadText(reading, sourcePath, text..Clear()) case .Ok))
				{
					ClearAndDeleteItems!(classes);
					cook.ListClasses(text, classes);
					for (let className in classes)
					{
						let id = BehaviorKeys.BehaviorClassId(language, className);
						if (Holds(outRecords, id))
							continue; // a class declared in several files (partial): one record
						let asset = new ScriptClassAsset();
						asset.FileName.Set(sourcePath);
						asset.Language.Set(language);
						asset.AssemblyClass.Set(className);
						asset.Assembly = holder.Id;
						Add(outRecords, id, file, className, asset, language, className);
					}
					continue;
				}
				// No project holds it, or it does not read: a record of the file, whose cook says
				// why.
			}
			let asset = new ScriptClassAsset();
			asset.FileName.Set(sourcePath);
			asset.Language.Set(language);
			Add(outRecords, BehaviorKeys.BehaviorClassId(language, file), file, PathFilename(file, .. scope .()), asset, language, file);
		}

		// The native classes built in; the engine's own bases are none.
		let name = scope String();
		for (let type in Type.Types)
		{
			if (!NativeBehaviorTypes.IsNativeBehavior(type) || (NativeBehaviorTypes.KindOf(type) == .None))
				continue;
			type.GetFullName(name..Clear());
			if (name.StartsWith(scope $"{NativeBehaviorTypes.cBasesNamespace}."))
				continue;
			let asset = new NativeBehaviorAsset();
			asset.ClassName.Set(name);
			let record = new CodeRecord();
			record.Id = BehaviorKeys.BehaviorClassId(NativeBehaviorTypes.cLanguage, name);
			record.Path.AppendF("Native/{}", name);
			record.Asset = asset;
			record.Language.Set(NativeBehaviorTypes.cLanguage);
			record.Key.Set(name);
			outRecords.Add(record);
		}
	}

	/// A language's project file found under Code/.
	private class Project
	{
		public String Language = new .() ~ delete _;
		/// Within Code/; empty at its root.
		public String Folder = new .() ~ delete _;
		public Guid Id;
	}

	// Every file under `folder` (a path in the sources), as paths within Code/, but for what
	// `passBy` passes.
	private static void ListCode(IEnumerableFileSystem files, StringView folder, StringView inCode,
		delegate bool(StringView, bool) passBy, List<String> outFiles)
	{
		let entries = scope List<DirEntry>();
		defer
		{
			for (var entry in ref entries)
				entry.Dispose();
		}
		if (files.Enumerate(folder, entries) case .Err)
			return;
		for (let entry in entries)
		{
			let path = scope $"{folder}/{entry.Name}";
			let within = inCode.IsEmpty ? scope String(entry.Name) : scope $"{inCode}/{entry.Name}";
			if ((passBy != null) && passBy(within, entry.IsDirectory))
				continue;
			if (entry.IsDirectory)
				ListCode(files, path, within, passBy, outFiles);
			else
				outFiles.Add(new String(within));
		}
	}

	// The nearest project of `language` whose folder holds `file` (a path within Code/); null with
	// none.
	private static Project HolderOf(List<Project> projects, StringView language, StringView file)
	{
		Project holder = null;
		for (let project in projects)
		{
			if (project.Language != language)
				continue;
			let folder = project.Folder;
			let holds = folder.IsEmpty || ((file.Length > folder.Length) && file.StartsWith(folder) && (file[folder.Length] == '/'));
			if (holds && ((holder == null) || (folder.Length > holder.Folder.Length)))
				holder = project;
		}
		return holder;
	}

	private static bool Holds(List<CodeRecord> records, Guid id)
	{
		for (let record in records)
		{
			if (record.Id == id)
				return true;
		}
		return false;
	}

	// A record of `asset` (TAKEN) under `id`, its product beside the file `pathInCode` named `name`,
	// named where it is used by `language` and `key`.
	private static void Add(List<CodeRecord> outRecords, Guid id, StringView pathInCode, StringView name, Asset asset,
		StringView language, StringView key)
	{
		let record = new CodeRecord();
		record.Id = id;
		let folder = PathParent(pathInCode, .. scope .());
		if (folder.IsEmpty)
			record.Path.AppendF("{}/{}", SourceGroups.Code, name);
		else
			record.Path.AppendF("{}/{}/{}", SourceGroups.Code, folder, name);
		record.Asset = asset;
		record.Language.Set(language);
		record.Key.Set(key);
		outRecords.Add(record);
	}
}
