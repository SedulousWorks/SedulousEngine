using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Script.Resource;
using Sedulous.Script.Pipeline;
using Sedulous.VFS;

namespace Sedulous.Editor.Script;

/// The headless half of the script page: the linked source file under the project's
/// sources, loaded and saved whole, and a compile check through the language's cook that
/// keeps the errors and the class the cook found.
class ScriptSourceDocument
{
	/// The project's sources mount, its code folder laid in as Code/. Borrowed.
	private NativeFileSystem mSources;
	private String mFileName = new .() ~ delete _;
	private String mLanguage = new .() ~ delete _;
	private String mSource = new .() ~ delete _;
	private String mSaved = new .() ~ delete _;
	private String mClassName = new .() ~ delete _;
	private List<ScriptCompileError> mErrors = new .() ~ DeleteContainerAndItems!(_);
	private bool mLastCompileOk = true;

	/// Binds to an asset's source file: the project's sources mount (its code folder laid in as
	/// Code/), which outlives the document, the asset's file name and its language. An empty
	/// language means AngelScript, the default backend.
	public void Bind(NativeFileSystem sources, StringView fileName, StringView language)
	{
		mSources = sources;
		mFileName.Set(fileName);
		mLanguage.Set(language.IsEmpty ? "angelscript" : language);
	}

	public StringView FileName => mFileName;
	public StringView Language => mLanguage;
	public StringView Source => mSource;
	public bool IsModified => mSource != mSaved;
	public List<ScriptCompileError> Errors => mErrors;
	public StringView ClassName => mClassName;
	public bool LastCompileOk => mLastCompileOk;

	public void SetSource(StringView source) => mSource.Set(source);

	/// Refused with no mount.
	public Result<void, ErrorCode> Load()
	{
		if (mSources == null)
			return .Err(.InvalidArgument);
		let path = mSources.FullPath(mFileName, .. scope .());
		let bytes = scope List<uint8>();
		if (ReadFile(path, bytes) case .Err(let error))
			return .Err(error);
		mSource.Set(StringView((char8*)bytes.Ptr, bytes.Count));
		mSaved.Set(mSource);
		return .Ok;
	}

	/// Refused with no mount.
	public Result<void, ErrorCode> Save()
	{
		if (mSources == null)
			return .Err(.InvalidArgument);
		let path = mSources.FullPath(mFileName, .. scope .());
		let written = WriteFile(path, .((uint8*)mSource.Ptr, mSource.Length));
		if (written case .Ok)
			mSaved.Set(mSource);
		return written;
	}

	/// Compile checks the source through the language's cook, which compiles as the cook
	/// does but runs none of it: a half written initializer is not run on every edit. False
	/// with the errors filled when it does not compile, or no cook is registered for the
	/// language.
	public bool Validate()
	{
		ClearAndDeleteItems!(mErrors);
		mClassName.Clear();
		let cook = ScriptLanguageCooks.Find(mLanguage);
		if (cook == null)
		{
			let error = new ScriptCompileError();
			error.Message.AppendF("written in {}, whose plugin is not loaded here - enable plugin '{}' to check it", mLanguage, mLanguage);
			mErrors.Add(error);
			mLastCompileOk = false;
			return false;
		}
		let problems = scope List<String>();
		defer { ClearAndDeleteItems!(problems); }
		let className = scope String();
		// The files it includes, from the project's sources, as the cook reads them.
		let ok = cook.Check(mSource, mFileName, className, problems, default, scope SourcesIncludeReader(mSources));
		for (let problem in problems)
			mErrors.Add(ScriptCompileError.Parse(problem));
		if (ok)
			mClassName.Set(className);
		mLastCompileOk = ok;
		return ok;
	}
}
