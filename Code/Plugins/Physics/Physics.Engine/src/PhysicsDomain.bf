using System;
using Sedulous.Engine.Domain;
using Sedulous.Physics.Resource;
using Sedulous.Resource;

namespace Sedulous.Engine.Physics;

/// The physics domain the plugin adds to the engine composition: the resource library it brings
/// (the collision shape's and the physical material's factories). Its scene managers come through
/// the plugin's scene contributions; a heightfield collider's surface is the composition's own
/// heightfield domain. Built on first use, so no static initialisation order matters.
static class PhysicsDomain
{
	public static DomainModule Module => sModule ?? (sModule = new .("physics", null,
		new .(
			PhysicsResources.Module)));
	private static DomainModule sModule ~ delete _;
}
