using System;
using Sedulous.GUI;
using Sedulous.Engine.Project;

namespace Sedulous.Editor.App;

/// Help > About: the engine's name and this build's identity (the version with its label, its
/// build number or "local build", the executable's stamp), what it runs on (its configuration,
/// the graphics API and the adapter), and a Copy Version button beside OK that hands the same
/// text to the caller to put on the clipboard, so a report names the exact build and where it
/// ran.
static class AboutBox
{
	/// What the editor runs on, appended, "Debug, Vulkan, NVIDIA GeForce RTX 2060": the
	/// configuration, the graphics API and the adapter, each left out when empty. The status bar
	/// shows it too.
	public static void BuildLine(StringView configuration, StringView api, StringView adapter, String outLine)
	{
		StringView[3] parts = .(configuration, api, adapter);
		for (let part in parts)
		{
			if (part.IsEmpty)
				continue;
			if (!outLine.IsEmpty)
				outLine.Append(", ");
			outLine.Append(part);
		}
	}

	/// The About box's text and what Copy Version copies, appended: the engine's name and
	/// `identity`, and `build` (BuildLine) on a line of its own when there is one.
	public static void Line(StringView identity, StringView build, String outLine)
	{
		outLine.AppendF("{} {}", EngineVersion.ProductName, identity);
		if (!build.IsEmpty)
			outLine.AppendF("\n{}", build);
	}

	/// The About box over `identity` (EngineVersion.BuildIdentity) and `build` (BuildLine): OK,
	/// and Copy Version, which calls `copy` with the text before the box closes. TAKES OWNERSHIP
	/// of `copy` (null copies nothing); the box's one reference is the caller's.
	public static Sedulous.GUI.MessageBox Make(StringView identity, StringView build, delegate void(StringView line) copy)
	{
		let about = new Sedulous.GUI.MessageBox();
		about.Configure(scope $"About {EngineVersion.ProductName}", Line(identity, build, .. scope .()), .Ok);
		about.AddButton("Copy Version", "copy");
		// The box's own listener: the line is its message.
		about.AddEventListener(.Changed, new [=about, =copy] (e) =>
			{
				if ((copy != null) && (about.ResultName == "copy"))
					copy(about.Message);
			} ~ delete copy);
		return about;
	}
}
