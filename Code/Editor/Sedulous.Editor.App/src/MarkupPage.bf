using System;
using Sedulous.Core;
using Sedulous.GUI;
using Sedulous.Runtime.Client;
using Sedulous.Editor.Core;

namespace Sedulous.Editor.App;

// A page built from its markup (a file under Data/), with the kit's bar: its `page-save`,
// `page-undo`, `page-redo`, `page-discard`, `page-cook` and `page-rebuild` are bound to the actions
// over the page and follow them each frame. It is the base of a page over an asset
// (AssetObjectPage) and of one over a file that is no asset (a script under Code/). Its Save has
// nothing of its own to write: the page is clean and a cook is asked for, so what a derived page
// wrote reaches the game.

class MarkupPage : UIEditorPage
{
	private EditorContext mContext;
	private AssetPageServices mServices ~ delete _;
	private String mTitle = new .() ~ delete _;
	/// One reference, the page's; null when the markup did not load.
	private Node mContent = null ~ { if (_ != null) _.ReleaseRef(); };
	private PageActionBar mBar = null ~ delete _;

	/// The page named `title`, from the markup at `markupPath`. It takes `services`.
	public this(EditorContext context, AssetPageServices services, StringView title, StringView markupPath)
	{
		mContext = context;
		mServices = services;
		mTitle.Set(title);
		mContent = (mServices.LoadMarkup != null) ? mServices.LoadMarkup(markupPath) : null;
		if (mContent == null)
			return;
		mBar = new PageActionBar(context.Actions, this);
		mBar.Bind(Find<ButtonBase>("page-save"), "file.save");
		mBar.Bind(Find<ButtonBase>("page-undo"), "edit.undo");
		mBar.Bind(Find<ButtonBase>("page-redo"), "edit.redo");
		mBar.Bind(Find<ButtonBase>("page-discard"), "page.discardChanges");
		mBar.Bind(Find<ButtonBase>("page-cook"), "build.cookPage");
		mBar.Bind(Find<ButtonBase>("page-rebuild"), "build.rebuildPage");
	}

	public override StringView Title => mTitle;
	public override Node Content => mContent;

	public override void OnUpdate(IApplicationHost host, float dt)
	{
		Refresh();
	}

	/// Nothing of its own to write: the page is clean, and a cook takes what it wrote.
	public override Result<void, ErrorCode> Save()
	{
		ClearDirty();
		mContext.RequestCook(false);
		return .Ok;
	}

	/// Nothing of its own to read: a derived page reads what it shows, then calls this.
	public override bool ReloadFromSource() => true;

	/// Once a frame: the bar as the actions are over the page.
	public virtual void Refresh()
	{
		if (mBar != null)
			mBar.Sync();
	}

	// === For tests ===

	/// The kit's bar: Save, Undo, Redo, Discard Changes, Cook and Rebuild, each an action over the page.
	public PageActionBar Bar => mBar;

	protected EditorContext Context => mContext;
	protected AssetPageServices Services => mServices;

	/// A button of the page's own bound to the action `id` over the page, as the kit's bar's are (a
	/// clip's transport to the playback actions): enabled, checked and its tooltip following the
	/// action each frame.
	protected void BindAction(ButtonBase button, StringView id)
	{
		if (mBar != null)
			mBar.Bind(button, id);
	}

	/// The content's part with this id, as a T; null when it has none.
	protected T Find<T>(StringView id) where T : Node
	{
		return (mContent != null) ? (mContent.FindElement(id) as T) : null;
	}
}
