using System;
using Sedulous.Engine.Domain;
using Sedulous.Resource;
using Sedulous.Vegetation.Resource;

namespace Sedulous.Engine.Vegetation;

/// The vegetation domain the terrain plugin adds to the engine composition: the resource libraries
/// it brings (the vegetation mask's factory). Its scene manager comes through the plugin's scene
/// contribution. Built on first use, so no static initialisation order matters.
static class VegetationDomain
{
	public static DomainModule Module => sModule ?? (sModule = new .("vegetation", null,
		new .(
			VegetationResources.Module)));
	private static DomainModule sModule ~ delete _;
}
