using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.PropertyAnimation;

namespace Sedulous.PropertyAnimation.Tests;

/// Which fields of a type a track can drive, asked without an editor.
class AnimatablePropertiesTests
{
	[Test]
	public static void TheFourAnimatableKindsAndNothingElse()
	{
		Test.Assert(AnimatableProperties.InferTrackKind(typeof(float)) == .Float);
		Test.Assert(AnimatableProperties.InferTrackKind(typeof(Float3)) == .Float3);
		Test.Assert(AnimatableProperties.InferTrackKind(typeof(Color)) == .Color);
		Test.Assert(AnimatableProperties.InferTrackKind(typeof(Quaternion)) == .Quat);
		Test.Assert(AnimatableProperties.InferTrackKind(typeof(int32)) == null);
	}

	[Test]
	public static void AComponentsLeavesNestedOnesByTheirPathsAsItsComponents()
	{
		let collected = scope List<AnimatablePropertyInfo>();
		defer { ClearAndDeleteItems!(collected); }
		AnimatableProperties.Collect(typeof(TestComp), collected);
		Test.Assert(collected.Count == 4, "Position, Rotation, Intensity, Light.Tint: not Flags");
		Test.Assert(collected[0].PropertyPath == "Position");
		Test.Assert(collected[0].Kind == .Float3);
		Test.Assert(collected[1].Kind == .Quat);
		Test.Assert(collected[2].PropertyPath == "Intensity");
		Test.Assert(collected[3].PropertyPath == "Light.Tint");
		Test.Assert(collected[3].Kind == .Color);
		for (let seed in collected)
		{
			Test.Assert(seed.Source == PropertyTargetSources.cComponent);
			Test.Assert(seed.Target == "TestComp");
		}
	}

	[Test]
	public static void ASourceAndTargetOfTheCallersOwn()
	{
		let collected = scope List<AnimatablePropertyInfo>();
		defer { ClearAndDeleteItems!(collected); }
		AnimatableProperties.Collect("settings", "Fog", typeof(TestLight), collected);
		Test.Assert(collected.Count == 1);
		Test.Assert(collected[0].Source == "settings");
		Test.Assert(collected[0].Target == "Fog");
		Test.Assert(collected[0].PropertyPath == "Tint");
	}
}
