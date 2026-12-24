using System;
using Sedulous.Core;
using Sedulous.Core.Serialization;
using Sedulous.Pipeline.Core;

namespace Sedulous.Script.Pipeline;

/// A project file under the project's Code/ whose folder's sources of its language, every one
/// under it, build together into one assembly (ScriptAssemblyBuilder); each class there names
/// the assembly. The file name is the project file's. Never stored: the cook finds it
/// (CodeRecords).
[DisplayName("Script Project")]
[Serializable]
class ScriptAssemblyCode : Asset
{
	/// The backend id, from the project file's extension.
	public String Language = new .() ~ delete _;
}
