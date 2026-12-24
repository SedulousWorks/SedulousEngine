using System;
using Sedulous.Script;
using Sedulous.Pipeline.Core;
using Sedulous.VFS;
using Sedulous.Editor.Core;
using Sedulous.Editor.App;

namespace Sedulous.Editor.Script;

/// Opens a file under Code/ whose extension a script language claims in the script page, against
/// the script surface the host bound; a page asks for its services when it is made.
class ScriptFilePageFactory : IEditorFilePageFactory
{
	/// Borrowed: the editor's (or a test's), which outlives it.
	private AssetPageServicesSource mServices;
	/// Borrowed; null leaves the pages without the bound API.
	private ScriptSurface mSurface;

	/// `services` and `surface` are borrowed and outlive it.
	public this(AssetPageServicesSource services, ScriptSurface surface)
	{
		mServices = services;
		mSurface = surface;
	}

	public bool Opens(StringView sourceName)
	{
		StringView rest;
		return SourcePath.AfterFolder(sourceName, SourceGroups.Code, out rest) && !rest.IsEmpty &&
			!ScriptEditorPage.LanguageOfFile(sourceName, .. scope .()).IsEmpty;
	}

	public EditorPage CreatePage(EditorContext context, StringView sourceName) =>
		new ScriptEditorPage(context, mServices.Make(), sourceName, mSurface);
}
