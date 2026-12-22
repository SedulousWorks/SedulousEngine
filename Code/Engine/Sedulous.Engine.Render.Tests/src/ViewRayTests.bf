using System;
using Sedulous.Core;
using Sedulous.Render;
using Sedulous.Scene;

namespace Sedulous.Engine.Render.Tests;

/// A point on the view becomes the world ray under it (ViewCamera.ViewRay), perspective and
/// orthographic.
class ViewRayTests
{
	private static bool Near(float a, float b) => Math.Abs(a - b) < 1e-3f;

	/// A scene's primary camera at (0, 0, 5), looking down -z (the engine's forward).
	private static CameraComponent* AddCamera(Scene world)
	{
		let cameras = world.AddSystem<CameraComponentManager>();
		let eye = world.CreateEntity("camera");
		world.SetLocalPosition(eye, .(0, 0, 5));
		let camera = cameras.Add(eye);
		camera.Aspect = 1.0f;
		return camera;
	}

	[Test]
	public static void APerspectiveViewsCentreLooksAheadAndItsCornerAlongTheFrustumsEdge()
	{
		let world = scope Scene();
		let camera = AddCamera(world);
		camera.FovYRadians = Math.PI_f * 0.5f; // 90 degrees: the corner ray leans 45 degrees each way
		world.UpdateTransforms();
		var view = ViewCamera();
		Test.Assert(RenderExtract.ExtractPrimaryCamera(world, ref view));

		let centre = view.ViewRay(.(0.5f, 0.5f), let reach);
		Test.Assert(Near(centre.Origin.X, 0.0f));
		Test.Assert(Near(centre.Origin.Y, 0.0f));
		Test.Assert(Near(centre.Origin.Z, 5.0f - camera.NearZ)); // from the near plane
		Test.Assert(Near(centre.Direction.Z, -1.0f));
		Test.Assert(Math.Abs(reach - (camera.FarZ - camera.NearZ)) < (camera.FarZ - camera.NearZ) * 1e-3f);

		// The top right corner: right, up and ahead in equal parts.
		let corner = view.ViewRay(.(1.0f, 0.0f));
		let third = 1.0f / Math.Sqrt(3.0f);
		Test.Assert(Near(corner.Direction.X, third));
		Test.Assert(Near(corner.Direction.Y, third));
		Test.Assert(Near(corner.Direction.Z, -third));
		Test.Assert(Near(Length(corner.Direction), 1.0f));
	}

	[Test]
	public static void AnOrthographicViewsRaysAreParallelSpreadOverItsWidthAndHeight()
	{
		let world = scope Scene();
		let camera = AddCamera(world);
		camera.Projection = .Orthographic;
		camera.OrthoHeight = 4.0f;
		world.UpdateTransforms();
		var view = ViewCamera();
		Test.Assert(RenderExtract.ExtractPrimaryCamera(world, ref view, null, 2.0f)); // drawn twice as wide as high

		// The top right corner: half the width (4) across, half the height (2) up, straight ahead.
		let corner = view.ViewRay(.(1.0f, 0.0f));
		Test.Assert(Near(corner.Origin.X, 4.0f));
		Test.Assert(Near(corner.Origin.Y, 2.0f));
		Test.Assert(Near(corner.Direction.X, 0.0f));
		Test.Assert(Near(corner.Direction.Y, 0.0f));
		Test.Assert(Near(corner.Direction.Z, -1.0f));
		// The bottom left: the other way, the same direction.
		let opposite = view.ViewRay(.(0.0f, 1.0f));
		Test.Assert(Near(opposite.Origin.X, -4.0f));
		Test.Assert(Near(opposite.Origin.Y, -2.0f));
		Test.Assert(Near(opposite.Direction.Z, -1.0f));
		// A point past the view (over a letterbox bar) is a ray past its edge.
		Test.Assert(view.ViewRay(.(1.5f, 0.5f)).Origin.X > 4.0f);
	}
}
