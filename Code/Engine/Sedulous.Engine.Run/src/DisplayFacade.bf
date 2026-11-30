using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Script;

namespace Sedulous.Engine.Run;

/// How a run's window presents to a script, reached as `Display`: what an options menu's frame rate
/// setting lists, the mode the window presents in, and a switch.
///
///     array<string> modes; Display.PresentModes(modes);
///     Display.SetPresentMode("mailbox");
///
/// The host fills it and decides what choosing does, as RenderQuality works over its levels: the
/// player offers the modes its window takes, presents in a choice and keeps it in the user's
/// settings; a Game tab offers the same and keeps a choice for the session without presenting in
/// it, since it draws in the editor's windows, which present as the editor's preferences say. A run
/// that offers none lists none, reads an empty name and refuses a set.
[Scriptable, ServiceFacade("Display")]
class DisplayFacade
{
	private List<String> mModes = new .() ~ DeleteContainerAndItems!(_);
	private String mCurrent = new .() ~ delete _;
	/// OWNED: presents in the mode named, one offered; false when the window refused it.
	private delegate bool(StringView name) mOnChoose ~ delete _;

	// === The host's ===

	/// Offers no modes.
	public void Clear()
	{
		ClearAndDeleteItems!(mModes);
		mCurrent.Clear();
	}

	/// Offers a mode by its name ("vsync", "mailbox", "immediate"), after those offered already.
	public void Add(StringView name)
	{
		mModes.Add(new String(name));
	}

	/// The mode the window presents in, by name.
	public StringView CurrentMode
	{
		get => mCurrent;
		set => mCurrent.Set(value);
	}

	/// Whether the mode named `name` is offered.
	public bool Offers(StringView name)
	{
		for (let offered in mModes)
		{
			if (offered == name)
				return true;
		}
		return false;
	}

	/// What choosing a mode does: presents in it, true when the window took it. TAKES OWNERSHIP of
	/// `onChoose`, which replaces any earlier one.
	public void SetOnChoose(delegate bool(StringView name) onChoose)
	{
		delete mOnChoose;
		mOnChoose = onChoose;
	}

	// === A script's ===

	/// Fills `outNames` with the present modes the window takes, by name, vsync first.
	[Scriptable]
	public void PresentModes(List<StringView> outNames)
	{
		if (outNames == null)
			return;
		outNames.Clear();
		for (let mode in mModes)
			outNames.Add(mode);
	}

	/// The mode the window presents in.
	[Scriptable]
	public StringView PresentMode() => mCurrent;

	/// Presents in the mode named `name` now, and keeps the choice; false, and nothing changes, for a
	/// mode the run does not offer or the window refused.
	[Scriptable]
	public bool SetPresentMode(StringView name)
	{
		if (!Offers(name))
			return false;
		if ((mOnChoose != null) && !mOnChoose(name))
			return false;
		mCurrent.Set(name);
		return true;
	}
}
