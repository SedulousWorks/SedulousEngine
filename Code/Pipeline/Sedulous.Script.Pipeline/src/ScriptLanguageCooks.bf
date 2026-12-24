using System;
using System.Collections;
using Sedulous.Script;

namespace Sedulous.Script.Pipeline;

/// The cooks registered, by language id, and the file extensions they claim.
static class ScriptLanguageCooks
{
	private class Entry
	{
		public String Language = new .() ~ delete _;
		public String Extension = new .() ~ delete _;
		public IScriptLanguageCook Cook ~ delete _;
	}

	private static List<Entry> sEntries = new .() ~ DeleteContainerAndItems!(_);

	/// The surface the host's cooks compile against, which a language plugin's cook takes as it
	/// registers. Set by the host before it loads its plugins (PipelineRegistration); null in a host
	/// that cooks nothing. BORROWED.
	public static ScriptSurface CookSurface;

	/// TAKES OWNERSHIP of the cook. `suffix` is the file extension, lowercase, without the dot.
	public static void Register(StringView language, StringView suffix, IScriptLanguageCook cook)
	{
		for (let entry in sEntries)
		{
			if (entry.Language == language)
			{
				delete cook;
				return;
			}
		}
		let entry = new Entry();
		entry.Language.Set(language);
		entry.Extension.Set(suffix);
		entry.Cook = cook;
		sEntries.Add(entry);
	}

	/// Removes the language's cook (the plugin that registered it unloading); false when none is
	/// registered.
	public static bool Unregister(StringView language)
	{
		for (int i < sEntries.Count)
		{
			if (sEntries[i].Language == language)
			{
				delete sEntries[i];
				sEntries.RemoveAt(i);
				return true;
			}
		}
		return false;
	}

	/// Has every cook build what its checks use (PrepareCheck), so the first check of each
	/// language does not wait for it. For a worker thread, while no cook is registered.
	public static void PrepareChecks()
	{
		for (let entry in sEntries)
			entry.Cook.PrepareCheck();
	}

	public static IScriptLanguageCook Find(StringView language)
	{
		for (let entry in sEntries)
		{
			if (entry.Language == language)
				return entry.Cook;
		}
		return null;
	}

	/// Whether `fileName` is the declarations file a registered language writes for an outside
	/// editor (IScriptLanguageCook.DeclarationsFile).
	public static bool IsDeclarationsFile(StringView fileName)
	{
		for (let entry in sEntries)
		{
			let declarations = entry.Cook.DeclarationsFile;
			if (!declarations.IsEmpty && (declarations == fileName))
				return true;
		}
		return false;
	}

	/// The folders the registered languages' tools write under Code/
	/// (IScriptLanguageCook.BuildOutputFolders), appended to `outFolders` (the caller's, each new).
	/// The registry is the main thread's: a walk on a worker is handed this copy.
	public static void BuildOutputFolders(List<String> outFolders)
	{
		for (let entry in sEntries)
			entry.Cook.BuildOutputFolders(outFolders);
	}

	/// The language a file extension belongs to, empty when none claims it.
	public static void LanguageOf(StringView suffix, String outLanguage)
	{
		outLanguage.Clear();
		for (let entry in sEntries)
		{
			if (entry.Extension == suffix)
			{
				outLanguage.Set(entry.Language);
				return;
			}
		}
	}

	/// The file extension a language's cook claims, empty when none registered it.
	public static void ExtensionOf(StringView language, String outExtension)
	{
		outExtension.Clear();
		for (let entry in sEntries)
		{
			if (entry.Language == language)
			{
				outExtension.Set(entry.Extension);
				return;
			}
		}
	}

	/// Every registered language id, in registration order, for a host describing what it
	/// can compile.
	public static void CollectLanguages(List<String> outLanguages)
	{
		for (let entry in sEntries)
			outLanguages.Add(new String(entry.Language));
	}

	/// Every cook's version summed, for the builder's own.
	public static int32 VersionSum
	{
		get
		{
			int32 sum = 0;
			for (let entry in sEntries)
				sum += entry.Cook.CookVersion;
			return sum;
		}
	}

	/// Every cook's surface hash summed, for what the builder compiles against.
	public static uint64 SurfaceHashSum
	{
		get
		{
			uint64 sum = 0;
			for (let entry in sEntries)
				sum += entry.Cook.SurfaceHash;
			return sum;
		}
	}

	/// Tests only: drops every registration.
	public static void Clear() => ClearAndDeleteItems!(sEntries);
}
