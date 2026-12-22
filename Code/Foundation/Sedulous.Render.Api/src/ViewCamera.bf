using Sedulous.Core;

namespace Sedulous.Render;

/// The camera a view is rendered from.
///
/// The view matrix is the INVERSE of the camera entity's world matrix, and the position is
/// kept beside it because depth sorting and culling both want the eye in world space rather
/// than a matrix to invert again.
struct ViewCamera
{
	public Float4x4 View = .Identity();
	public Float4x4 Projection = .Identity();
	public Float3 Position = .(0, 0, 0);
	/// What a depth key is normalised against.
	public float FarZ = 1000.0f;
	/// How far behind Position the view draws from, along its view: an orthographic editor view
	/// pulled back to show what lies behind its eye's plane (the view matrix's origin is there;
	/// Position stays the eye). What reaches a distance from the eye, the shadows, reaches this
	/// much further from the draw eye.
	public float PullBack = 0.0f;

	public this() {}

	/// What the projection says about itself, so no builder has to repeat it beside the matrix
	/// (and none can disagree with it): its kind, its planes, and an orthographic view's height in
	/// world units. FarZ above is the depth key's normaliser, set by the camera's builder.
	public bool IsOrthographic => Projection.IsOrthographic;
	public float NearPlane => Projection.ProjectionNearPlane;
	public float FarPlane => Projection.ProjectionFarPlane;
	public float OrthoHeight => (IsOrthographic && (Projection.M[1][1] != 0.0f)) ? (2.0f / Projection.M[1][1]) : 0.0f;

	/// Row vector, so the view applies FIRST.
	public Float4x4 ViewProjection => View * Projection;

	/// The world ray under `point` on this camera's view, the point 0 to 1 across and down from
	/// the view's top left: from the near plane, its direction unit length, perspective or
	/// orthographic alike. `reach` is how far it runs to the far plane. A point outside 0 to 1
	/// (over a letterbox bar) is a ray outside the view. Ask it of the camera unjittered, as a
	/// script or a pointer sees it.
	public Ray ViewRay(Float2 point, out float reach)
	{
		let inverse = Inverse(ViewProjection);
		let ndcX = point.X * 2.0f - 1.0f;
		let ndcY = 1.0f - point.Y * 2.0f;
		let origin = Unproject(inverse, ndcX, ndcY, Sedulous.Core.Projection.NdcDepthNear);
		let along = Unproject(inverse, ndcX, ndcY, Sedulous.Core.Projection.NdcDepthFar) - origin;
		reach = Length(along);
		return .(origin, (reach > 0.0f) ? (along / reach) : Float3(0.0f, 0.0f, 1.0f));
	}

	public Ray ViewRay(Float2 point) => ViewRay(point, ?);

	private static Float3 Unproject(Float4x4 inverse, float ndcX, float ndcY, float depth)
	{
		// Row vectors, so the point goes on the left.
		let clip = Float4(ndcX, ndcY, depth, 1.0f) * inverse;
		let w = (clip.W != 0.0f) ? clip.W : 1.0f;
		return .(clip.X / w, clip.Y / w, clip.Z / w);
	}
}
