using System;
using Sedulous.Core;
using Sedulous.Core.Serialization;
using Sedulous.Pipeline.Core;

namespace Sedulous.Script.Pipeline;

/// A script file under the project's Code/ and the language it is in (from the file's extension),
/// as the cook finds it (CodeRecords): never stored, code being files, not assets. It is made
/// fresh for each cook, and its serialized bytes are what the cook hashes to know it changed.
/// Nothing language specific lives here; the cook for the language does the rest.
[DisplayName("Script")]
[Serializable]
class ScriptClassCode : Asset
{
	/// The backend id, "angelscript".
	public String Language = new .() ~ delete _;
	/// For a language whose classes build together into their project's assembly, a file may
	/// hold several behaviors: the one this record cooks, by its full type name, and the assembly
	/// it is built into. Empty for a script that plays the one class deriving from a kind.
	public String AssemblyClass = new .() ~ delete _;
	public Guid Assembly = .Empty;
}
