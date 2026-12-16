using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.RHI;
using Sedulous.Scene;

namespace Sedulous.Render;

/// One view: WHAT to draw, being a shared scene snapshot, from WHERE, and INTO WHAT.
///
/// It owns its draw list. Pooled, so binding it for a new use keeps that list's storage
/// rather than freeing and reallocating it every frame.
class RenderView
{
	private ExtractedScene mScene = null;
	private ViewCamera mCamera = .();
	private ViewSettings mSettings = .();

	private TextureViewHandle mTarget = .Invalid;
	private TextureFormat mTargetFormat = .BGRA8Unorm;
	/// The size the scene chain runs at, which the transients are sized to: the FULL target,
	/// or with a scene size of its own (IsScaled), that size.
	private uint32 mWidth = 0;
	private uint32 mHeight = 0;

	/// Where in that the view draws: the viewport, or all of a scaled view's scene size.
	private int32 mViewportX = 0;
	private int32 mViewportY = 0;
	private uint32 mViewportWidth = 0;
	private uint32 mViewportHeight = 0;

	/// The real target and the view's rectangle in it: the same as the above, unless scaled.
	private uint32 mOutputWidth = 0;
	private uint32 mOutputHeight = 0;
	private int32 mOutputViewportX = 0;
	private int32 mOutputViewportY = 0;
	private uint32 mOutputViewportWidth = 0;
	private uint32 mOutputViewportHeight = 0;
	private bool mScaled = false;

	/// Opaque debug draw lists, kept as raw pointers so this stays free of the debug module.
	private void* mDebugScene = null;
	private void* mDebugView = null;
	/// The view's scene by its key, handed to the overlay sources so their per scene state
	/// matches a view. A value, never reached through.
	private SceneKey mSceneKey = .();
	/// SetMeshScene's; BORROWED.
	private MeshScene mMeshScene = null;

	private List<DrawItem> mDrawList = new .() ~ delete _;
	private uint32 mSceneItemCount = 0;
	private uint32 mCulledCount = 0;

	/// Binds this view to a snapshot, a camera and a target for the current frame.
	public void Bind(ExtractedScene scene, ViewCamera camera, ViewSettings settings,
		TextureViewHandle target, TextureFormat targetFormat, uint32 width, uint32 height)
	{
		mScene = scene;
		mCamera = camera;
		mSettings = settings;
		mTarget = target;
		mTargetFormat = targetFormat;
		mWidth = width;
		mHeight = height;

		// A stated viewport wins; otherwise the view covers the whole target.
		let hasViewport = settings.ViewportWidth > 0;
		mViewportX = hasViewport ? settings.ViewportX : 0;
		mViewportY = hasViewport ? settings.ViewportY : 0;
		mViewportWidth = hasViewport ? settings.ViewportWidth : width;
		mViewportHeight = (settings.ViewportHeight > 0) ? settings.ViewportHeight : height;
		mOutputWidth = width;
		mOutputHeight = height;
		mOutputViewportX = mViewportX;
		mOutputViewportY = mViewportY;
		mOutputViewportWidth = mViewportWidth;
		mOutputViewportHeight = mViewportHeight;
		// A scene size of its own: the chain runs at it, the whole of it the view's.
		let sceneSize = settings.Scene;
		let cropped = (sceneSize.SourceX != 0.0f) || (sceneSize.SourceY != 0.0f) || (sceneSize.SourceWidth != 1.0f) || (sceneSize.SourceHeight != 1.0f);
		mScaled = sceneSize.IsSet && ((sceneSize.Width != mViewportWidth) || (sceneSize.Height != mViewportHeight) || cropped
			|| sceneSize.IsTurned);
		if (mScaled)
		{
			mWidth = sceneSize.Width;
			mHeight = sceneSize.Height;
			mViewportX = 0;
			mViewportY = 0;
			mViewportWidth = sceneSize.Width;
			mViewportHeight = sceneSize.Height;
		}

		mDrawList.Clear();
		mMeshScene = null; // each frame's binder says again whether it draws from one
	}

	/// Builds this view's draw list from the bound snapshot: each renderable gets a view
	/// dependent sort key, and the list is then sorted.
	///
	/// With `cull` set, a renderable whose world bounding sphere falls entirely outside the
	/// camera's frustum is rejected first, which is the cheapest work there is.
	///
	/// CATEGORY GENERIC: it reads the base's own sort fields and the category's sort mode,
	/// never casting to a concrete type, so a mesh, a sprite and a particle all sort through
	/// this one path.
	public void BuildDrawList(List<DrawItem> sortScratch, bool cull = false)
	{
		mDrawList.Clear();
		mSceneItemCount = 0;
		mCulledCount = 0;

		if (mScene == null)
			return;

		let viewMatrix = mCamera.View;
		let inverseFar = (mCamera.FarZ > 0.0f) ? (1.0f / mCamera.FarZ) : 1.0f;

		var frustum = BoundingFrustum();
		if (cull)
			frustum = .(mCamera.ViewProjection);

		let categories = CategoryRegistry.Instance;

		// Over the snapshot's flat arrays (ExtractedScene.EnsureIndexed): the bounds and sort
		// inputs are read in a run, and an item is reached only to be listed, not to be culled.
		let items = mScene.Items;
		let bounds = mScene.ItemBounds;
		let inputs = mScene.ItemSortInputs;
		// Each category's sort mode, looked up once rather than per item.
		SortMode[RenderCategories.MaxCategories] modes = default;
		bool[RenderCategories.MaxCategories] known = default;
		for (int i < items.Length)
		{
			if (items[i] == null)
				continue;

			mSceneItemCount++;

			let sphere = bounds[i];
			let center = Float3(sphere.X, sphere.Y, sphere.Z);
			if (cull && (Contains(frustum, BoundingSphere(center, sphere.W)) == .Disjoint))
			{
				mCulledCount++;
				continue;
			}

			// Forward is negative Z in a right handed view space, so the distance ahead of
			// the camera is the negated Z.
			let viewCenter = TransformPoint(center, viewMatrix);
			let depth01 = (-viewCenter.Z) * inverseFar;

			let input = inputs[i];
			let slot = (input.Category < RenderCategories.MaxCategories) ? (int)input.Category : 0;
			if (!known[slot])
			{
				modes[slot] = categories.Sort(input.Category);
				known[slot] = true;
			}
			let backToFront = modes[slot] == .BackToFront;
			// A front to back category clusters by the producer's batch key, so identical
			// draws stay contiguous and can be fused; a back to front one zeroes it, so
			// depth dominates and the blend order survives.
			let stateBits = backToFront ? (uint32)0 : input.BatchKey;
			let depthBits = SortKeys.QuantizeDepth(depth01, backToFront);

			mDrawList.Add(.(SortKeys.MakeSortKey(input.Category, stateBits, depthBits), items[i]));
		}

		DrawItemSorter.RadixSortDrawItems(mDrawList, sortScratch);
	}

	public ExtractedScene Scene => mScene;
	public ViewCamera Camera => mCamera;
	public ViewSettings Settings => mSettings;
	public TextureViewHandle Target => mTarget;
	public TextureFormat TargetFormat => mTargetFormat;
	public uint32 Width => mWidth;
	public uint32 Height => mHeight;
	public int32 ViewportX => mViewportX;
	public int32 ViewportY => mViewportY;
	public uint32 ViewportWidth => mViewportWidth;
	public uint32 ViewportHeight => mViewportHeight;
	/// The scene draws at its own size and is scaled into the output rectangle at the end.
	public bool IsScaled => mScaled;
	public uint32 OutputWidth => mOutputWidth;
	public uint32 OutputHeight => mOutputHeight;
	public int32 OutputViewportX => mOutputViewportX;
	public int32 OutputViewportY => mOutputViewportY;
	public uint32 OutputViewportWidth => mOutputViewportWidth;
	public uint32 OutputViewportHeight => mOutputViewportHeight;

	public Span<DrawItem> DrawList => .(mDrawList.Ptr, mDrawList.Count);

	/// What the last build considered, and how much of it the frustum rejected. Both nought
	/// when culling was off, since nothing was tested.
	public uint32 SceneItemCount => mSceneItemCount;
	public uint32 CulledCount => mCulledCount;

	/// A SUB PIXEL jitter on the projection, so every downstream read of the view projection,
	/// the prepass, the forward and the sky alike, uses the same jittered matrix.
	///
	/// A constant NDC shift in either projection: Projection.ApplyJitter puts it in the row that
	/// does that, and the passes read it back with Projection.JitterOf.
	public void ApplyProjectionJitter(float jitterX, float jitterY)
	{
		Projection.ApplyJitter(ref mCamera.Projection, jitterX, jitterY);
	}

	/// The per SCENE debug draw list, which appears in every view of that scene: physics and
	/// navigation drawing.
	public void SetDebugScene(void* debugDraw) => mDebugScene = debugDraw;
	public void* DebugScene => mDebugScene;

	/// The per VIEW debug draw list, which appears ONLY here: an editor's grid and selection
	/// gizmos, which must not show up in a camera preview of the same scene.
	public void SetDebugView(void* debugDraw) => mDebugView = debugDraw;
	public void* DebugViewList => mDebugView;

	public void SetSceneKey(SceneKey key) => mSceneKey = key;
	public SceneKey SceneKey => mSceneKey;

	/// The retained meshes this view draws in batches (null: every mesh from the items): the
	/// opaque pass, the depth prepass and the pick pass leave out the items it draws
	/// (MeshScene.DrawnFromMeshScene) and draw its batches, and so do its scene's shadows and a
	/// probe's capture faces. Set after Bind, for a camera view of a scene that keeps a mesh
	/// scene.
	public void SetMeshScene(MeshScene scene) => mMeshScene = scene;
	public MeshScene MeshSceneToDraw => mMeshScene;
}
