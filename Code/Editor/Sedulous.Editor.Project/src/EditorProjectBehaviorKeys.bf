using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.Logging;
using Sedulous.Content;
using Sedulous.VFS;
using Sedulous.Xml;
using Sedulous.Pipeline.Core;
using Sedulous.Script;
using Sedulous.Script.Resource;
using Sedulous.Script.Pipeline;

namespace Sedulous.Editor.Project;

/// What EditorProject.NameBehaviorsByKey did.
class BehaviorNaming
{
	/// Scenes and prefabs.
	public int SourcesRewritten;
	/// Code assets whose behaviors are named by key now.
	public int AssetsRemoved;
	public bool RunBehaviorNamed;
	/// A code asset whose behavior no key names, or an id no asset has.
	public List<String> Unnamed = new .() ~ DeleteContainerAndItems!(_);
}

/// A project made when its code was assets names its behaviors by their language and key.
extension EditorProject
{
	/// The stored type names of an older project's code assets, whose types are gone.
	public const String cOldScriptType = "Sedulous.Script.Pipeline.ScriptClassAsset";
	public const String cOldNativeType = "Sedulous.Script.Pipeline.NativeBehaviorAsset";
	public const String cOldAssemblyType = "Sedulous.Script.Pipeline.ScriptAssemblyAsset";

	/// A project made when its code was assets names each behavior by its language and key
	/// instead of its asset's id: every scene's and prefab's behaviors and scene behavior, and the
	/// run behavior. A code asset records what it named (its file, its native class), which gives
	/// the key, read from its envelope's text since the types that wrote them are gone; a code file
	/// not yet under Code/ goes there first, in its group's folder. The code assets whose behaviors
	/// it named are removed; their files stay, being the code. A payload naming an id no asset gives
	/// a key for is left as it is, and said. Nothing to do once no code asset is left.
	///
	/// A host runs it once after opening, after PlaceAllFiles. What it did goes to `outNaming` when
	/// one is given.
	public void NameBehaviorsByKey(BehaviorNaming outNaming = null)
	{
		let naming = (outNaming != null) ? outNaming : scope:: BehaviorNaming();
		let all = scope List<Instance>();
		CollectInstances(mSourceDb.RootGroup, all);

		// What each code asset names, from what its envelope records: read as text, since the types
		// that wrote them are gone.
		let keys = scope Dictionary<Guid, BehaviorClassKey>();
		defer { for (let key in keys.Values) delete key; }
		let named = scope List<Instance>();
		let assemblies = scope List<Instance>();
		let assemblyLanguages = scope List<String>(); // each assembly's, beside it
		defer { ClearAndDeleteItems!(assemblyLanguages); }
		let languagesUnnamed = scope HashSet<String>(); // a language some class asset of which no key names
		defer { ClearAndDeleteItems!(languagesUnnamed); }
		let reading = scope AssetBuildContext();
		reading.Sources = mSourcesMount;
		let codePrefix = scope $"{SourceGroups.Code}/";
		for (let instance in all)
		{
			let type = instance.TypeName;
			if ((type != cOldScriptType) && (type != cOldNativeType) && (type != cOldAssemblyType))
				continue;
			let envelope = scope OldCodeEnvelope();
			if (!envelope.Read(instance))
			{
				naming.Unnamed.Add(new $"{instance.GetPath(.. scope .())} (its record does not read)");
				continue;
			}
			if (type != cOldNativeType)
				PlaceOldCode(instance, scope String(envelope.FileName), envelope.FileName);
			if (type == cOldAssemblyType)
			{
				assemblies.Add(instance);
				assemblyLanguages.Add(new .(envelope.Language));
				continue;
			}
			if (type == cOldNativeType)
			{
				keys[instance.Id] = new BehaviorClassKey(NativeBehaviorTypes.cLanguage, envelope.ClassName);
				named.Add(instance);
				continue;
			}
			StringView language = envelope.Language.IsEmpty ? "angelscript" : envelope.Language; // as an asset without one played
			StringView file = envelope.FileName;
			let key = scope String();
			let cook = ScriptLanguageCooks.Find(language);
			if ((cook != null) && cook.BuildsInAssembly)
			{
				// A class built into an assembly is named by the name its host knows it by: the
				// one its record gives, else the one class its file declares.
				key.Set(envelope.ClassName);
				let text = scope String();
				if (key.IsEmpty && (AssetSource.ReadText(reading, file, text) case .Ok))
				{
					let classes = scope List<String>();
					defer { ClearAndDeleteItems!(classes); }
					cook.ListClasses(text, classes);
					if (classes.IsEmpty)
					{
						// A file of helpers declares no behavior, so nothing names its asset: it goes.
						named.Add(instance);
						continue;
					}
					if (classes.Count == 1)
						key.Set(classes[0]);
				}
			}
			else if (file.StartsWith(codePrefix))
			{
				key.Set(file.Substring(codePrefix.Length));
			}
			if (key.IsEmpty)
			{
				naming.Unnamed.Add(new $"{instance.GetPath(.. scope .())} ({file})");
				if (!languagesUnnamed.ContainsAlt(language))
					languagesUnnamed.Add(new .(language));
				continue;
			}
			keys[instance.Id] = new BehaviorClassKey(language, key);
			named.Add(instance);
		}
		if (named.IsEmpty && assemblies.IsEmpty && mSettings.RunBehaviorIdBeforeKeys.IsNil)
			return;

		// The scenes' and prefabs' text, rewritten where it names a behavior by its asset.
		let unknown = scope List<String>();
		defer { ClearAndDeleteItems!(unknown); }
		for (let instance in all)
		{
			if (!ExportStaging.IsSceneLike(instance))
				continue;
			let stream = instance.ReadData(ExportStaging.cSceneStream);
			if (stream == null)
				continue;
			let bytes = scope List<uint8>();
			bytes.Resize((int)stream.Size());
			let read = (bytes.Count == 0) || (stream.Read(bytes) == bytes.Count);
			delete stream;
			if (!read)
				continue;
			let document = scope XmlDocument();
			if ((document.Parse(StringView((char8*)bytes.Ptr, bytes.Count)) != .Ok) || (document.RootElement == null))
				continue; // a binary stream, or one that does not read: the scene's load says why
			if (!BehaviorRenamer.Visit(document.RootElement, document, keys, unknown))
				continue;
			var write = XmlWriteSettings.Default;
			write.OmitDeclaration = true; // as the scene serializer writes it
			let text = scope String();
			document.WriteTo(text, write);
			if (instance.WriteData(ExportStaging.cSceneStream, .((uint8*)text.Ptr, text.Length), .Text) case .Err)
			{
				GlobalLog(.Error, "Project: '{}' names its behaviors by their assets still: it did not write", instance.GetPath(.. scope .()));
				continue;
			}
			naming.SourcesRewritten++;
		}
		for (let id in unknown)
			naming.Unnamed.Add(new $"{id} (named by a scene or prefab; no asset has it)");

		// The run behavior.
		if (!mSettings.RunBehaviorIdBeforeKeys.IsNil)
		{
			if (keys.TryGetValue(mSettings.RunBehaviorIdBeforeKeys, let key))
			{
				mSettings.RunBehaviorLanguage.Set(key.Language);
				mSettings.RunBehaviorClass.Set(key.Key);
				naming.RunBehaviorNamed = true;
			}
			else
			{
				naming.Unnamed.Add(new .("the run behavior (its asset is gone): pick it again in the project settings"));
			}
			mSettings.RunBehaviorIdBeforeKeys = .Empty;
			if (SaveSettings() case .Err)
				GlobalLog(.Error, "Project: the run behavior is named by its key now, but the manifest did not save");
		}

		// The assets whose behaviors are named by key go, their files staying: they are the code.
		// A project's assembly asset goes with its language's classes, unless one of them stays.
		for (int i < assemblies.Count)
		{
			if (!languagesUnnamed.ContainsAlt(assemblyLanguages[i]))
				named.Add(assemblies[i]);
		}
		for (let instance in named)
		{
			let path = instance.GetPath(.. scope .());
			if (mSourceDb.DeleteInstance(instance.Id) case .Ok)
				naming.AssetsRemoved++;
			else
				GlobalLog(.Error, "Project: the code asset '{}' did not go", path);
		}
		GlobalLog(.Information, "Project: behaviors are named by their keys now: {} scene(s) and prefab(s) rewritten, {} code asset(s) removed",
			naming.SourcesRewritten, naming.AssetsRemoved);
		for (let left in naming.Unnamed)
			GlobalLog(.Warning, "Project: not named by a key: {}", left);
	}
}

/// What an older project's code asset recorded, read from its envelope's text: its file, its
/// language, and its class (a native class's name, or the class of a project's assembly a script
/// file cooked).
class OldCodeEnvelope
{
	public String FileName = new .() ~ delete _;
	public String Language = new .() ~ delete _;
	public String ClassName = new .() ~ delete _;

	/// False when the envelope does not open or does not parse.
	public bool Read(Instance instance)
	{
		let stream = instance.OpenEnvelope();
		if (stream == null)
			return false;
		let bytes = scope List<uint8>();
		bytes.Resize((int)stream.Size());
		let read = (bytes.Count == 0) || (stream.Read(bytes) == bytes.Count);
		delete stream;
		if (!read)
			return false;
		let document = scope XmlDocument();
		if ((document.Parse(StringView((char8*)bytes.Ptr, bytes.Count)) != .Ok) || (document.RootElement == null))
			return false;
		let payload = BehaviorRenamer.Child(document.RootElement, "object", "payload");
		if (payload == null)
			return false;
		// The payload's fields sit in its one object.
		let fields = (payload.FirstChildElement != null) ? payload.FirstChildElement : payload;
		Field(fields, "fileName", FileName);
		Field(fields, "language", Language);
		// A script file's record named the class of its project's assembly as assemblyClass (a
		// className there is the short name an early record held, which names nothing now); a
		// native record's has always been its className.
		if (instance.TypeName == EditorProject.cOldNativeType)
			Field(fields, "className", ClassName);
		else
			Field(fields, "assemblyClass", ClassName);
		return true;
	}

	private static void Field(XmlElement fields, StringView name, String outText)
	{
		if (let element = BehaviorRenamer.Child(fields, "string", name))
			element.GetTextContent(outText);
	}
}

/// Names each behavior a scene's or a prefab's text holds by its key, in the shape it is
/// serialized in: a component record (an entity's, or a prefab instance's override) of type
/// `behavior`, whose behaviors' `class` was an asset's id at version 1, and the `sceneBehavior`
/// settings, whose `class` was one at version 1 too. Each id becomes its key with its language
/// before it. A record naming an id no key is known for stays as it is.
static class BehaviorRenamer
{
	/// The child element <tag name="name"> of `parent`, null when it has none.
	public static XmlElement Child(XmlElement parent, StringView tag, StringView name)
	{
		for (var child = parent.FirstChildElement; child != null; child = child.NextSiblingElement)
		{
			if ((child.TagName == tag) && (child.GetAttribute("name") == name))
				return child;
		}
		return null;
	}

	static bool TextIs(XmlElement element, StringView text) => element.GetTextContent(.. scope .()) == text;

	/// The version a payload's data versions record (one entry), null when it records none.
	static XmlElement VersionOf(XmlElement holder)
	{
		let versions = Child(holder, "array", "dataVersions");
		return (versions != null) ? Child(versions, "u32", "version") : null;
	}

	/// Whether every `class` under `holder` names a key (or none); one that does not is added to
	/// `unknown`.
	static bool Known(XmlElement holder, Dictionary<Guid, BehaviorClassKey> keys, List<String> unknown)
	{
		for (var child = holder.FirstChildElement; child != null; child = child.NextSiblingElement)
		{
			if ((child.TagName != "string") || (child.GetAttribute("name") != "class"))
				continue;
			let text = child.GetTextContent(.. scope .());
			let parsed = Guid.Parse(text);
			if ((parsed case .Err) || (!parsed.Value.IsNil && !keys.ContainsKey(parsed.Value)))
			{
				unknown.Add(new .(text));
				return false;
			}
		}
		return true;
	}

	static void Rename(XmlElement holder, XmlDocument document, Dictionary<Guid, BehaviorClassKey> keys)
	{
		for (var child = holder.FirstChildElement; child != null; child = child.NextSiblingElement)
		{
			if ((child.TagName != "string") || (child.GetAttribute("name") != "class"))
				continue;
			BehaviorClassKey key = null;
			if (Guid.Parse(child.GetTextContent(.. scope .())) case .Ok(let id))
			{
				if (!id.IsNil)
					keys.TryGetValue(id, out key);
			}
			let language = document.CreateElement("string");
			language.SetAttribute("name", "language");
			language.SetTextContent((key != null) ? StringView(key.Language) : StringView());
			holder.InsertBefore(language, child);
			child.SetTextContent((key != null) ? StringView(key.Key) : StringView());
		}
	}

	/// Whether it changed anything at `element` or under it.
	public static bool Visit(XmlElement element, XmlDocument document, Dictionary<Guid, BehaviorClassKey> keys, List<String> unknown)
	{
		bool changed = false;
		let type = Child(element, "string", "type");
		let data = Child(element, "object", "data");
		if ((type != null) && (data != null) && TextIs(type, "behavior"))
		{
			let version = VersionOf(data);
			let list = Child(data, "array", "behaviors");
			if ((version != null) && TextIs(version, "1") && ((list == null) || Known(list, keys, unknown)))
			{
				if (list != null)
					Rename(list, document, keys);
				version.SetTextContent("2");
				changed = true;
			}
		}
		let system = Child(element, "string", "system");
		let settings = Child(element, "object", "settings");
		if ((system != null) && (settings != null) && TextIs(system, "sceneBehavior"))
		{
			let version = VersionOf(element);
			if ((version != null) && TextIs(version, "1") && Known(settings, keys, unknown))
			{
				Rename(settings, document, keys);
				version.SetTextContent("2");
				changed = true;
			}
		}
		for (var child = element.FirstChildElement; child != null; child = child.NextSiblingElement)
			changed = Visit(child, document, keys, unknown) || changed;
		return changed;
	}
}
