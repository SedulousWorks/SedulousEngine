using System;
using Sedulous.RHI;

namespace Sedulous.Graphics;

/// How one window presents. The SAME descriptor the main window and every runtime
/// window are configured with, so there is one path rather than a special case.
struct RenderWindowDesc
{
	public TextureFormat Format = .BGRA8UnormSrgb;
	public PresentMode PresentMode = .Fifo;
	public uint32 BufferCount = 2;
	/// Draw the picture turned for a display that presents turned (a phone held away from its
	/// natural orientation), so it has no turning to do: the frame says how (FrameContext.PreRotation)
	/// and whoever draws into the backbuffer must turn its picture. Off, the display turns it. Only a
	/// host that draws everything through the turn asks for it.
	public bool PreRotate = false;

	public this() {}
}

/// A present mode by the name settings files, command lines and scripts give it.
struct NamedPresentMode
{
	public StringView Name;
	public PresentMode Mode;

	public this(StringView name, PresentMode mode)
	{
		Name = name;
		Mode = mode;
	}
}

static class PresentModes
{
	/// The present modes offered by name, in their order: vsync first, the default. Mailbox and
	/// immediate do not wait for the display; a surface without the one asked for takes the other,
	/// then vsync.
	public static readonly NamedPresentMode[3] Named = .(
		.("vsync", .Fifo),
		.("mailbox", .Mailbox),
		.("immediate", .Immediate));

	/// The name of `mode`; vsync's for a mode not offered by name.
	public static StringView Name(PresentMode mode)
	{
		for (let entry in Named)
		{
			if (entry.Mode == mode)
				return entry.Name;
		}
		return Named[0].Name;
	}

	/// The present mode named `name`; false when none has that name. Names are kept as written.
	public static bool Find(StringView name, out PresentMode outMode)
	{
		for (let entry in Named)
		{
			if (entry.Name == name)
			{
				outMode = entry.Mode;
				return true;
			}
		}
		outMode = .Fifo;
		return false;
	}
}
