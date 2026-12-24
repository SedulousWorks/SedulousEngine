using System;
using Sedulous.Core;
using Sedulous.Core.Serialization;
using Sedulous.Pipeline.Core;

namespace Sedulous.Script.Pipeline;

/// A script file as authored: the source under the sources tree and the language it is in,
/// defaulted from the file's extension at import. Nothing language specific lives here;
/// the cook for the language does the rest.
[Category("Scripting")]
[DisplayName("Script Class")]
[Serializable]
class ScriptClassAsset : Asset
{
	/// The backend id, "angelscript".
	[DisplayName("Language")]
	public String Language = new .() ~ delete _;
	/// For a language whose classes build together into their project's assembly, a file may
	/// hold several behaviors: the one this record cooks, by its full type name, and the assembly
	/// it is built into. Empty for a script that plays the one class deriving from a kind.
	[Appended, Hidden]
	public String AssemblyClass = new .() ~ delete _;
	[Appended, Hidden]
	public Guid Assembly = .Empty;

	public override bool IsCode => true;
}
