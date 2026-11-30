using System;
using Sedulous.PropertyAnimation;

namespace Sedulous.Editor.PropertyAnimation;

/// One animatable leaf property of a target (a component, a scene's settings): the track seed
/// (source, target, dotted property path, value kind) that "add track from selection" turns into a
/// track.
class AnimatablePropertyInfo
{
	public String Source = new .(PropertyTargetSources.cComponent) ~ delete _;
	public String Target = new .() ~ delete _;
	public String PropertyPath = new .() ~ delete _;
	public TrackValueKind Kind = .Float;

	public this() {}

	public this(StringView source, StringView target, StringView propertyPath, TrackValueKind kind)
	{
		Source.Set(source);
		Target.Set(target);
		PropertyPath.Set(propertyPath);
		Kind = kind;
	}

	public AnimatablePropertyInfo Clone() => new AnimatablePropertyInfo(Source, Target, PropertyPath, Kind);
}
