using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Script;
using Sedulous.Pipeline.Core;
using Sedulous.VFS;

namespace Sedulous.Script.Pipeline;

/// New code, written under the project's Code/: a script seeded from its language cook's starter
/// for a behavior kind, and a project file for a language whose classes build together. Code is
/// files, not assets: nothing is created in a database.
static class ScriptCreators
{
	/// A new script's name, and its class's when none is given: NewEntityBehavior,
	/// NewSceneBehavior, NewRunBehavior.
	public static StringView BaseNameOf(BehaviorKind kind)
	{
		switch (kind)
		{
		case .Scene: return "NewSceneBehavior";
		case .Run: return "NewRunBehavior";
		default: return "NewEntityBehavior";
		}
	}

	/// A behaviour's class name from its file's name: the letters, digits and underscores, a
	/// leading digit prefixed with an underscore; `fallback` when nothing is left. So a script
	/// and the class it holds share a name ("Player Controller" holds PlayerController).
	public static void ClassNameFor(StringView name, StringView fallback, String outClass)
	{
		for (let c in name)
		{
			if (c.IsLetterOrDigit || (c == '_'))
				outClass.Append(c);
		}
		if (outClass.IsEmpty)
			outClass.Set(fallback);
		else if (outClass[0].IsDigit)
			outClass.Insert(0, '_');
	}

	/// A new script: the language cook's starter for a behavior of `kind`, its class named for
	/// `name`, written through `sources` to "<name>.<extension>" in `folder` (a path within the
	/// project's code folder; empty: its top), or to the first free "<name>.2.<extension>" on. Its
	/// source path ("Code/Enemies/Wolf.as") into `outFileName`; false when the language has no
	/// cook or extension, the name is not one plain file name, or the write is refused.
	public static bool CreateScriptFile(NativeFileSystem sources, StringView languageId, StringView folder, StringView name,
		BehaviorKind kind, String outFileName)
	{
		let cook = ScriptLanguageCooks.Find(languageId);
		let suffix = ScriptLanguageCooks.ExtensionOf(languageId, .. scope .());
		if ((cook == null) || suffix.IsEmpty || !PathIsPlainComponent(name))
			return false;
		let inCode = folder.IsEmpty ? scope String(SourceGroups.Code) : PathJoin(SourceGroups.Code, folder, .. scope .());
		let fileName = PathJoin(inCode, scope $"{name}.{suffix}", .. scope .());
		let path = sources.FullPath(fileName, .. scope .());
		for (int n = 2; FileExists(path); n++)
		{
			PathJoin(inCode, scope $"{name}.{n}.{suffix}", fileName..Clear());
			sources.FullPath(fileName, path..Clear());
		}
		let starter = scope String();
		cook.NewAssetTemplate(kind, ClassNameFor(name, BaseNameOf(kind), .. scope .()), starter);
		System.IO.Directory.CreateDirectory(PathParent(path, .. scope .())).IgnoreError();
		if (!(WriteFile(path, .((uint8*)starter.Ptr, starter.Length)) case .Ok))
			return false;
		outFileName.Append(fileName);
		return true;
	}

	/// A new project file for a language whose classes build together: the project build's
	/// template written through `sources` to "<name>.<extension>" in `folder` (a path within the
	/// project's code folder; empty: its top), and the build's local files beside it, so the
	/// project opens in an IDE at once rather than after its first cook. Its source path
	/// ("Code/Game.siproj") into `outFileName`; false when the language has no project build, the
	/// name is not one plain file name, the file is there already or the write is refused.
	public static bool CreateScriptProjectFile(NativeFileSystem sources, StringView languageId, StringView folder, StringView name,
		String outFileName)
	{
		let cook = ScriptAssemblyCooks.Find(languageId);
		if ((cook == null) || !PathIsPlainComponent(name))
			return false;
		let inCode = folder.IsEmpty ? scope String(SourceGroups.Code) : PathJoin(SourceGroups.Code, folder, .. scope .());
		let fileName = PathJoin(inCode, scope $"{name}.{cook.ProjectExtension}", .. scope .());
		let path = sources.FullPath(fileName, .. scope .());
		if (FileExists(path))
			return false;
		let text = scope String();
		cook.NewProjectTemplate(ClassNameFor(name, "Game", .. scope .()), text);
		let beside = PathParent(path, .. scope .());
		System.IO.Directory.CreateDirectory(beside).IgnoreError();
		if (!(WriteFile(path, .((uint8*)text.Ptr, text.Length)) case .Ok))
			return false;
		let local = scope List<ScriptAssemblyFile>();
		defer { ClearAndDeleteItems!(local); }
		cook.LocalFiles(local);
		for (let file in local)
		{
			let localPath = PathJoin(beside, file.Path, .. scope .());
			System.IO.Directory.CreateDirectory(PathParent(localPath, .. scope .())).IgnoreError();
			WriteFile(localPath, .((uint8*)file.Text.Ptr, file.Text.Length)).IgnoreError();
		}
		outFileName.Append(fileName);
		return true;
	}
}
