using System;
using System.Collections;

namespace Sedulous.Editor.Core;

/// Makes the page for a file under the project's Code/ that is no asset (a script is a file): a
/// language's code page, say. A file no factory opens shows as plain text.
interface IEditorFilePageFactory
{
	/// Whether this factory's pages open `sourceName`, the file's path as the project's sources
	/// mount reads it ("Code/Enemies/Wolf.as").
	bool Opens(StringView sourceName);

	/// A page showing `sourceName`, OWNED by the caller. Null on failure.
	EditorPage CreatePage(EditorContext context, StringView sourceName);
}

/// The file page factories, asked in the order registered: the first that opens a file makes its
/// page.
class EditorFilePageRegistry
{
	private struct Entry
	{
		public uint64 Key;
		public IEditorFilePageFactory Factory;
	}

	private List<Entry> mFactories = new .() ~ { for (let entry in _) delete entry.Factory; delete _; };
	private uint64 mNextKey = 1;

	/// TAKES OWNERSHIP. Answers the factory's key for Unregister (0, nothing added, for a null one).
	public uint64 Register(IEditorFilePageFactory factory)
	{
		if (factory == null)
			return 0;
		let key = mNextKey++;
		mFactories.Add(.() { Key = key, Factory = factory });
		return key;
	}

	/// Removes and deletes the factory `key`; false when there is none.
	public bool Unregister(uint64 key)
	{
		for (int i < mFactories.Count)
		{
			if (mFactories[i].Key == key)
			{
				delete mFactories[i].Factory;
				mFactories.RemoveAt(i);
				return true;
			}
		}
		return false;
	}

	/// The factory that opens `sourceName`, or null when none does.
	public IEditorFilePageFactory FindFactory(StringView sourceName)
	{
		for (let entry in mFactories)
		{
			if (entry.Factory.Opens(sourceName))
				return entry.Factory;
		}
		return null;
	}

	public int Count => mFactories.Count;
}
