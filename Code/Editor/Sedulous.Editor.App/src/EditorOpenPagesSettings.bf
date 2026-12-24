using System;
using System.Collections;
using Sedulous.Core.Serialization;

namespace Sedulous.Editor.App;

/// The open page instance guids, the open files (a script's page) and the active one, a
/// per-project section. Version 2 added the files; version 1 held the pages alone.
[Serializable(2, false, 1)]
class EditorOpenPagesSettings
{
	public List<Guid> Pages = new .() ~ delete _;
	public Guid Active = .Empty;
	/// Each file by its path within the project's folder ("Code/Player.as").
	[Appended(2)]
	public List<String> Files = new .() ~ DeleteContainerAndItems!(_);
	/// The active page when it is a file's.
	[Appended(2)]
	public String ActiveFile = new .() ~ delete _;
}
