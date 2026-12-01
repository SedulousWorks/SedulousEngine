using System;
using Sedulous.Engine.Domain;
using Sedulous.Resource;
using Sedulous.Terrain.Resource;

namespace Sedulous.Engine.Terrain;

/// The terrain domain the plugin adds to the engine composition: the resource libraries it brings
/// (the terrain's and the splatmap's factories). Its scene manager comes through the plugin's scene
/// contribution. Built on first use, so no static initialisation order matters.
static class TerrainDomain
{
	public static DomainModule Module => sModule ?? (sModule = new .("terrain", null,
		new .(
			TerrainResources.Module)));
	private static DomainModule sModule ~ delete _;
}
