using System;

namespace Sedulous.Pipeline.Core;

/// A record of a project's code the cook builds with no envelope of its own (CookDriver.SetCode):
/// a script or a native class, made from walking Code/ and from the classes registered, under the
/// id what names it makes. Its asset is what its builder builds.
class CodeRecord
{
	public Guid Id = .Empty;
	/// Where its product goes in the cooked database ("Code/Scripts/Coin.as").
	public String Path = new .() ~ delete _;
	/// OWNED.
	public Asset Asset = null ~ delete _;
}
