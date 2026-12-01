using System;
using Sedulous.Engine.Domain;
using Sedulous.Particles.Resource;
using Sedulous.Resource;

namespace Sedulous.Engine.Particles;

/// The particles domain the plugin adds to the engine composition: the resource libraries it
/// brings (the effect's factory). Its scene manager comes through the plugin's scene contribution.
/// Built on first use, so no static initialisation order matters.
static class ParticlesDomain
{
	public static DomainModule Module => sModule ?? (sModule = new .("particles", null,
		new .(
			ParticleResources.Module)));
	private static DomainModule sModule ~ delete _;
}
