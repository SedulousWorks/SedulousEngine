using System;
using System.Collections;

namespace Sedulous.Pipeline.Cook;

/// What a cook is about to do.
class CookPlan
{
	/// In dependency order, so a read cooks before whatever consumes it.
	public List<CookItem> Dirty = new .() ~ DeleteContainerAndItems!(_);

	/// Records whose source is gone, and whose products are swept.
	public List<Guid> Orphans = new .() ~ delete _;
	public int OrphansSweptCount = 0;

	public int UpToDate = 0;

	/// A whole-project plan with a held-back set (CookDriver.SetHeldBack): records left unplanned,
	/// being neither reached nor cooked before.
	public int HeldBack = 0;

	/// Instances of a type no builder builds and none stages as it is: nothing can cook them, and
	/// an export ships without them.
	public int Unbuildable = 0;

	/// Instances of a type staged as it is rather than built (scenes and prefabs, whose streams ship
	/// as the sources hold them).
	public int Staged = 0;

	/// Instances with a builder whose source did not read (an unknown type, another data
	/// version, not an asset): they cannot cook, and an export would ship without them.
	public int Unreadable = 0;

	/// A SCOPED plan only: the roots and their whole dependency closure, every visited
	/// identity whether clean or dirty and whether buildable or not.
	///
	/// That set is what an export prunes against, so it has to include what was already clean.
	/// A whole project plan leaves it empty.
	public List<Guid> Reachable = new .() ~ delete _;
}
