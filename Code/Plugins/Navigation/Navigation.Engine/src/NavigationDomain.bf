using System;
using Sedulous.Engine.Domain;
using Sedulous.Navigation.Resource;
using Sedulous.Resource;

namespace Sedulous.Engine.Navigation;

/// The navigation domain the plugin adds to the engine composition: the resource library it brings
/// (the zone's factory). Its scene managers come through the plugin's scene contributions. Built on
/// first use, so no static initialisation order matters.
static class NavigationDomain
{
	public static DomainModule Module => sModule ?? (sModule = new .("navigation", null,
		new .(
			NavigationResources.Module)));
	private static DomainModule sModule ~ delete _;
}
