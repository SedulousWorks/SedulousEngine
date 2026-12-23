using System;
using Sedulous.Core.Serialization;
using Sedulous.Settings;

namespace Sedulous.Editor.Core;

/// The editor's main window as the user last left it, a settings section: where it was, its size
/// when not maximized (what it returns to) and whether it was maximized. Absent until the editor
/// first closes, when the window takes a first run's place. Positioned is false where the system
/// places windows itself (Wayland), and then only the size and the maximize come back.
[Serializable(1)]
class EditorWindowSettings
{
	public int32 X = 0;
	public int32 Y = 0;
	public uint32 Width = 0;
	public uint32 Height = 0;
	public bool Positioned = false;
	public bool Maximized = false;
}
