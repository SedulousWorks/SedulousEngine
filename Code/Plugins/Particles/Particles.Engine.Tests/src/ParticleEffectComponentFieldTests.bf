using System;
using Sedulous.Core;

namespace Particles.Tests;

/// The particle component's runtime state stays off the inspector, beside the fields an author
/// sets.
class ParticleEffectComponentFieldTests
{
	// Whether the inspector lists `name`: a public instance field without [Hidden].
	private static bool Listed(String name)
	{
		if (!(typeof(ParticleEffectComponent).GetField(name) case .Ok(let field)))
			return false;
		return field.IsPublic && !field.IsStatic && !field.HasCustomAttribute<HiddenAttribute>();
	}

	[Test]
	public static void TheSimulationAndWhatItWasMadeFromAreNotListed()
	{
		for (let name in String[5]("Effect", "Instance", "Texture", "OwnedEffect", "AttachedResource"))
		{
			Test.Assert(typeof(ParticleEffectComponent).GetField(name) case .Ok);
			Test.Assert(!Listed(name));
		}
		Test.Assert(Listed("EffectAsset"));
		Test.Assert(Listed("Mesh"));
		Test.Assert(Listed("Visible"));
	}
}
