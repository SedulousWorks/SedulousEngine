using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Content;
using Sedulous.Runtime;
using Sedulous.Engine.Project;
using Sedulous.Pipeline.Core;
using Sedulous.Script.Resource;

namespace Sedulous.Editor.Project;

/// A behavior the project names: where (a scene's or prefab's path and the entity, or a setting)
/// and its language and key. A setting with no language beside it names a key alone.
class NamedBehavior
{
	public String Where = new .() ~ delete _;
	public BehaviorClassKey Key = new .() ~ delete _;

	public this(StringView place, StringView language, StringView key)
	{
		Where.Set(place);
		Key.Set(language, key);
	}
}

/// A named behavior no file or class of the project's code provides, with the keys of its
/// language closest to it, closest first.
class MissingBehavior
{
	public String Where = new .() ~ delete _;
	public BehaviorClassKey Key = new .() ~ delete _;
	public List<String> Nearest = new .() ~ DeleteContainerAndItems!(_);
}

/// The behaviors a project names, in its scenes, its prefabs and its settings, checked against
/// what its code provides: a behavior is named by its key, so a name can name nothing (a file
/// renamed or removed), which leaves its entities doing nothing in the game.
static class NamedBehaviors
{
	/// The keys offered as what was meant, at most.
	public const int cNearestCount = 3;

	/// Where a scene or prefab at `assetPath` names `use`: "Levels/Level1, entity Coin", or
	/// "Levels/Level1, its scene behavior".
	public static void Place(StringView assetPath, BehaviorUse use, String outPlace)
	{
		if (use.Entity.IsEmpty)
			outPlace.AppendF("{}, its scene behavior", assetPath);
		else
			outPlace.AppendF("{}, entity {}", assetPath, use.Entity);
	}

	/// The behaviors the project's settings name (the run behavior), and those of the plugins
	/// `plugins` loaded (null: none), each placed by its setting; appended, owned by the caller.
	public static void CollectSettingBehaviors(EditorProject project, PluginHost plugins, List<NamedBehavior> outNamed)
	{
		SettingFields.ForEachBehavior(project.Settings, scope [&] (key, language, behaviorKey) =>
			{
				outNamed.Add(new NamedBehavior(scope $"the project's setting '{key}'", language, behaviorKey));
			});
		if (plugins == null)
			return;
		for (let id in plugins.Loaded)
		{
			let settings = plugins.Settings(id);
			if (settings == null)
				continue;
			SettingFields.ForEachBehavior(settings, scope [&] (key, language, behaviorKey) =>
				{
					outNamed.Add(new NamedBehavior(scope $"plugin '{id}' setting '{key}'", language, behaviorKey));
				});
		}
	}

	/// Every behavior the project names: its settings' (CollectSettingBehaviors) and every scene's
	/// and prefab's, through `scanner` (null: the settings' alone); appended, owned by the caller.
	public static void CollectNamed(EditorProject project, PluginHost plugins, SceneReferenceScanner scanner, List<NamedBehavior> outNamed)
	{
		CollectSettingBehaviors(project, plugins, outNamed);
		if ((scanner != null) && (project.SourceDb.RootGroup != null))
			CollectSceneBehaviors(project, project.SourceDb.RootGroup, scanner, outNamed);
	}

	private static void CollectSceneBehaviors(EditorProject project, Group group, SceneReferenceScanner scanner, List<NamedBehavior> outNamed)
	{
		for (let instance in group.Instances)
		{
			if (!ExportStaging.IsSceneLike(instance))
				continue;
			let references = scope SceneReferences();
			scanner(instance, project.SourceDb, references);
			let path = instance.GetPath(.. scope .());
			for (let use in references.Behaviors)
				outNamed.Add(new NamedBehavior(Place(path, use, .. scope .()), use.Key.Language, use.Key.Key));
		}
		for (let child in group.Groups)
			CollectSceneBehaviors(project, child, scanner, outNamed);
	}

	/// Of `named`, those the project's code provides none of (EditorProject.ListCode), into
	/// `outMissing` (owned by the caller).
	public static void FindMissing(EditorProject project, Span<NamedBehavior> named, List<MissingBehavior> outMissing)
	{
		if (named.IsEmpty)
			return;
		let code = project.ListCode(.. scope .());
		defer { ClearAndDeleteItems!(code); }
		for (let behavior in named)
		{
			let language = behavior.Key.Language;
			bool provided = false;
			for (let record in code)
				provided = provided || ((record.Key == behavior.Key.Key) && (language.IsEmpty || (record.Language == language)));
			if (provided)
				continue;
			let entry = outMissing.Add(.. new MissingBehavior());
			entry.Where.Set(behavior.Where);
			entry.Key.CopyFrom(behavior.Key);
			// How far a key may be from one that exists to be offered as what was meant.
			let reach = Math.Max(2, behavior.Key.Key.Length / 3);
			let ranks = scope List<int>();
			let fileName = PathFilename(behavior.Key.Key, .. scope .());
			for (let record in code)
			{
				if (record.Key.IsEmpty || (!language.IsEmpty && (record.Language != language)))
					continue;
				let distance = EditDistance(behavior.Key.Key, record.Key);
				// A file moved into a folder keeps its name: offered too.
				let sameFile = PathFilename(record.Key, .. scope .()) == fileName;
				if ((distance > reach) && !sameFile)
					continue;
				let rank = sameFile ? 0 : distance;
				int at = 0;
				while ((at < ranks.Count) && (ranks[at] <= rank))
					at++;
				entry.Nearest.Insert(at, new String(record.Key));
				ranks.Insert(at, rank);
			}
			while (entry.Nearest.Count > cNearestCount)
				delete entry.Nearest.PopBack();
		}
	}

	/// One line for `missing`: "Levels/Level1, entity Coin: no angelscript behavior 'Coin.as'
	/// (nearest: Pickups/Coin.as)".
	public static void Describe(MissingBehavior missing, String outLine)
	{
		if (missing.Key.Language.IsEmpty)
			outLine.AppendF("{}: no behavior '{}'", missing.Where, missing.Key.Key);
		else
			outLine.AppendF("{}: no {} behavior '{}'", missing.Where, missing.Key.Language, missing.Key.Key);
		if (missing.Nearest.IsEmpty)
			return;
		outLine.Append(" (nearest: ");
		for (let key in missing.Nearest)
		{
			if (@key.Index > 0)
				outLine.Append(", ");
			outLine.Append(key);
		}
		outLine.Append(")");
	}

	/// The whole check: every behavior the project names, those its code does not provide into
	/// `outMissing` (owned by the caller).
	public static void Check(EditorProject project, PluginHost plugins, SceneReferenceScanner scanner, List<MissingBehavior> outMissing)
	{
		let named = scope List<NamedBehavior>();
		defer { ClearAndDeleteItems!(named); }
		CollectNamed(project, plugins, scanner, named);
		FindMissing(project, named, outMissing);
	}

	private static char8 FoldAscii(char8 c) => ((c >= 'A') && (c <= 'Z')) ? (char8)(c - 'A' + 'a') : c;

	/// How many single-character edits turn `a` into `b`, ASCII case aside.
	public static int EditDistance(StringView a, StringView b)
	{
		let row = scope List<int>(b.Length + 1);
		for (int j = 0; j <= b.Length; j++)
			row.Add(j);
		for (int i = 1; i <= a.Length; i++)
		{
			var diagonal = row[0];
			row[0] = i;
			for (int j = 1; j <= b.Length; j++)
			{
				let above = row[j];
				let change = diagonal + ((FoldAscii(a[i - 1]) == FoldAscii(b[j - 1])) ? 0 : 1);
				row[j] = Math.Min(Math.Min(above + 1, row[j - 1] + 1), change);
				diagonal = above;
			}
		}
		return row[b.Length];
	}
}

/// The check a host runs after its code changes: every behavior the project names against what
/// its code provides, run again only when the keys the code provides have changed since the last
/// run (a file added, removed or renamed), since it reads every scene.
class NamedBehaviorCheck
{
	private String mCodeKeys = new .() ~ delete _;
	private bool mRan;

	/// Checks when the code's keys changed since the last call (always the first time), with what
	/// it found in `outMissing` (owned by the caller); false, with `outMissing` untouched, when they
	/// had not.
	public bool RunIfCodeChanged(EditorProject project, PluginHost plugins, SceneReferenceScanner scanner, List<MissingBehavior> outMissing)
	{
		let keys = scope String();
		{
			let code = project.ListCode(.. scope .());
			defer { ClearAndDeleteItems!(code); }
			for (let record in code)
				keys.AppendF("{}\0{}\0", record.Language, record.Key);
		}
		if (mRan && (keys == mCodeKeys))
			return false;
		mRan = true;
		mCodeKeys.Set(keys);
		NamedBehaviors.Check(project, plugins, scanner, outMissing);
		return true;
	}

	/// Forgets the last run: the next project is checked afresh.
	public void Reset()
	{
		mRan = false;
		mCodeKeys.Clear();
	}
}
