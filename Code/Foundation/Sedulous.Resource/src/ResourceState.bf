namespace Sedulous.Resource;

/// Where a resource has got to.
enum ResourceState : uint8
{
	/// Never built.
	Unloaded,
	/// A build is in flight. The product is not there yet.
	Pending,
	Ready,
	/// No product yet, and the host says one is coming (an editor's cook has not made it);
	/// a reload once it is built makes it Ready.
	Unbuilt,
	/// No instance, no factory, or the build failed. Distinct from Unloaded: this one has
	/// been tried.
	Failed
}
