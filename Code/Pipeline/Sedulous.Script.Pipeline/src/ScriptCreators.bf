using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Content;
using Sedulous.Script;
using Sedulous.Pipeline.Core;
using Sedulous.VFS;

namespace Sedulous.Script.Pipeline;

/// The script domain's New Asset creators: for every language with a registered cook, an Entity,
/// a Scene and a Run Behavior from the cook's starter for that kind, and for one whose
/// classes build together its project file too. The source file lands in the sources folder and
/// the asset points at it. A language's plugin adds its own as it loads (CreatorsFor); Register
/// makes them for every language registered already.
static class ScriptCreators
{
	/// File > New's creators for script language `language`, appended and owned by the caller:
	/// one per behavior kind and, for a language whose classes build together, its project file.
	/// None when the language has no cook registered.
	public static void CreatorsFor(StringView language, List<AssetCreator> outCreators)
	{
		if (ScriptLanguageCooks.Find(language) == null)
			return; // no cook to seed a starter from
		let suffix = scope String();
		ScriptLanguageCooks.ExtensionOf(language, suffix);
		if (suffix.IsEmpty)
			suffix.Set(language);
		outCreators.Add(BehaviorCreator(language, suffix, .Entity));
		outCreators.Add(BehaviorCreator(language, suffix, .Scene));
		outCreators.Add(BehaviorCreator(language, suffix, .Run));
		// A language whose classes build together needs its project file: one creator for it,
		// seeded from the project build's template.
		let project = ScriptAssemblyCooks.Find(language);
		if (project != null)
			outCreators.Add(ProjectCreator(language, project.ProjectExtension));
	}

	/// CreatorsFor every language registered, into `registry`: for a host that registers its
	/// languages itself. Registered AFTER the cooks are.
	public static void Register(AssetCreatorRegistry registry)
	{
		let languages = scope List<String>();
		defer { ClearAndDeleteItems!(languages); }
		ScriptLanguageCooks.CollectLanguages(languages);
		let made = scope List<AssetCreator>();
		for (let language in languages)
			CreatorsFor(language, made);
		for (let creator in made)
			registry.Register(creator);
	}

	/// The Native Behavior creator's label, as File > New and asset_create name it.
	public const String cNativeBehaviorCreator = "Native Behavior";

	/// File > New's Native Behavior: an asset naming the built-in native class of the asset's own
	/// name, when there is one; the class is the asset's field to set otherwise. Not counted by
	/// CountFor: it is there whatever languages are.
	public static void RegisterNative(AssetCreatorRegistry registry)
	{
		registry.Register(new AssetCreator(cNativeBehaviorCreator, "Scripts", typeof(NativeBehaviorAsset), new (context) =>
			{
				return CreateNative(context);
			}));
	}

	/// The built-in native class whose own name is `name` ("Spinner" names NativeSample.Spinner);
	/// null when none is, or several are (in two namespaces: the asset's field says which).
	public static Type NativeClassNamed(StringView name)
	{
		Type found = null;
		let own = scope String();
		for (let type in Type.Types)
		{
			if (!NativeBehaviorTypes.IsNativeBehavior(type))
				continue;
			own.Clear();
			type.GetName(own);
			if (own != name)
				continue;
			if (found != null)
				return null;
			found = type;
		}
		return found;
	}

	/// A new Native Behavior asset named from the context, its class the native class of that name
	/// when exactly one is built in.
	public static Instance CreateNative(AssetCreationContext context)
	{
		let target = context.Target;
		if (target == null)
			return null;
		let name = target.UniqueInstanceName(context.NameOr("NativeBehavior"), .. scope .());
		let instance = target.CreateInstance(name, typeof(NativeBehaviorAsset).GetFullName(.. scope .()));
		if (instance == null)
			return null;
		let asset = scope NativeBehaviorAsset();
		if (let type = NativeClassNamed(name))
			type.GetFullName(asset.ClassName);
		if (!(instance.WriteObject(asset) case .Ok))
			return null;
		return instance;
	}

	/// How many creators Register makes: three per language with a cook, and one more for each of
	/// those whose classes build in a project.
	public static int CountFor(int languages, int projectLanguages) => languages * 3 + projectLanguages;

	private static AssetCreator ProjectCreator(StringView language, StringView projectSuffix)
	{
		let languageId = new String(language);
		let suffixCopy = new String(projectSuffix);
		return new AssetCreator(scope $"{language} Project", "Scripts", typeof(ScriptAssemblyAsset), new [=languageId, =suffixCopy](context) =>
			{
				return CreateProject(context, languageId, suffixCopy);
			} ~ { delete languageId; delete suffixCopy; });
	}

	/// A new script's name, and its class's when the asset gives none: NewEntityBehavior,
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

	/// A creator for `language`'s behaviors of `kind`, named for the kind ("angelscript Entity
	/// Behavior").
	private static AssetCreator BehaviorCreator(StringView language, StringView fileSuffix, BehaviorKind kind)
	{
		let languageId = new String(language);
		let suffixCopy = new String(fileSuffix);
		let label = scope $"{language} {BehaviorKinds.TypeName(kind)}";
		// "EntityBehavior" as the editor's menus write it: "Entity Behavior".
		label.Replace("Behavior", " Behavior");
		return new AssetCreator(label, "Scripts", typeof(ScriptClassAsset), new [=languageId, =suffixCopy, =kind](context) =>
			{
				return CreateScript(context, languageId, suffixCopy, kind, BaseNameOf(kind));
			} ~ { delete languageId; delete suffixCopy; });
	}

	/// A behaviour's class name from its asset's name: the letters, digits and underscores, a
	/// leading digit prefixed with an underscore; `fallback` when nothing is left. So a script
	/// asset and the class it holds share a name ("Player Controller" holds PlayerController).
	public static void ClassNameFor(StringView assetName, StringView fallback, String outClass)
	{
		for (let c in assetName)
		{
			if (c.IsLetterOrDigit || (c == '_'))
				outClass.Append(c);
		}
		if (outClass.IsEmpty)
			outClass.Set(fallback);
		else if (outClass[0].IsDigit)
			outClass.Insert(0, '_');
	}

	/// A new class from the language cook's starter for `kind`: the source file in the project's
	/// Code/ folder, in its group's folder there (the next free name when another file has that
	/// one), and the asset pointing at it. Refused without a sources folder or for a name that is
	/// not one file name.
	public static Instance CreateScript(AssetCreationContext context, StringView languageId, StringView fileSuffix, BehaviorKind kind, StringView baseName)
	{
		let target = context.Target;
		if ((target == null) || context.SourcesRoot.IsEmpty)
			return null;
		let cook = ScriptLanguageCooks.Find(languageId);
		if (cook == null)
			return null;
		let name = target.UniqueInstanceName(context.NameOr(baseName), .. scope .());
		let fileName = scope String();
		if (!AssetCreator.FreeSourceFileName(context, target, name, scope $".{fileSuffix}", fileName, SourcePath.CodeFolder))
			return null;
		let starter = scope String();
		let className = ClassNameFor(name, baseName, .. scope .());
		cook.NewAssetTemplate(kind, className, starter);
		let path = context.FileOf(fileName, .. scope .());
		CreateDirectory(PathParent(path, .. scope .()));
		if (!(WriteFile(path, .((uint8*)starter.Ptr, starter.Length)) case .Ok))
			return null;
		let instance = target.CreateInstance(name, typeof(ScriptClassAsset).GetFullName(.. scope .()));
		if (instance == null)
			return null;
		let asset = scope ScriptClassAsset();
		asset.FileName.Set(fileName);
		asset.Language.Set(languageId);
		if (!(instance.WriteObject(asset) case .Ok))
			return null;
		return instance;
	}

	/// A new project file for a language whose classes build together: the project build's
	/// template in the project's Code/ folder, in its group's folder there (the next free name
	/// when another file has that one), its ScriptAssemblyAsset, and the build's local files
	/// beside it, so the project opens
	/// in an IDE at once rather than after its first cook. Null when the language has no project
	/// build, without a sources folder, or when a write is refused.
	public static Instance CreateProject(AssetCreationContext context, StringView languageId, StringView projectSuffix)
	{
		let target = context.Target;
		if ((target == null) || context.SourcesRoot.IsEmpty)
			return null;
		let cook = ScriptAssemblyCooks.Find(languageId);
		if (cook == null)
			return null;
		let name = target.UniqueInstanceName(context.NameOr("Game"), .. scope .());
		let fileName = scope String();
		if (!AssetCreator.FreeSourceFileName(context, target, name, scope $".{projectSuffix}", fileName, SourcePath.CodeFolder))
			return null;
		let text = scope String();
		cook.NewProjectTemplate(ClassNameFor(name, "Game", .. scope .()), text);
		let path = context.FileOf(fileName, .. scope .());
		CreateDirectory(PathParent(path, .. scope .()));
		if (!(WriteFile(path, .((uint8*)text.Ptr, text.Length)) case .Ok))
			return null;
		let instance = target.CreateInstance(name, typeof(ScriptAssemblyAsset).GetFullName(.. scope .()));
		if (instance == null)
			return null;
		let asset = scope ScriptAssemblyAsset();
		asset.FileName.Set(fileName);
		asset.Language.Set(languageId);
		if (!(instance.WriteObject(asset) case .Ok))
			return null;

		// Beside the project file, in its folder.
		let folder = PathParent(fileName, .. scope .());
		let local = scope List<ScriptAssemblyFile>();
		defer { ClearAndDeleteItems!(local); }
		cook.LocalFiles(local);
		for (let file in local)
		{
			let localPath = context.FileOf(PathJoin(folder, file.Path, .. scope .()), .. scope .());
			CreateDirectory(PathParent(localPath, .. scope .()));
			WriteFile(localPath, .((uint8*)file.Text.Ptr, file.Text.Length)).IgnoreError();
		}
		return instance;
	}
}
