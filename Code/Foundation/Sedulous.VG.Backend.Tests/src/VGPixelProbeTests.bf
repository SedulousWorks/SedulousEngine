using System;
using Sedulous.Core;
using Sedulous.RHI.TestSupport;
using Sedulous.VG;

namespace Sedulous.VG.Backend.Tests;

/// Deterministic vector scenes on a REAL device, read back and asserted STRUCTURALLY: the
/// fill rules, stencil path clipping, the colour pipelines agreeing, gradient spreads, the
/// blend modes, and what multisampling does to a hard edge.
///
/// Semantic probes rather than stored image comparisons, so there is no drift between drivers
/// or cards, and each assertion names the property it guards rather than "it changed".
class VGPixelProbeTests
{
	private const uint32 cSize = VGSceneRenderer.Size;

	private static Color ByteColor(uint8 r, uint8 g, uint8 b) => VGSceneRenderer.ByteColor(r, g, b);

	[Test]
	public static void FillRulesAndStencilClipsHold()
	{
		// Every backend: the fill rules and the stencil clip is configured per backend, so one passing says nothing
		// about the other.
		for (let kind in scope ProbeBackend[](.Vulkan, .WebGpu, .Dx12))
			FillRulesAndStencilClipsHoldOn(kind);
	}

	private static void FillRulesAndStencilClipsHoldOn(ProbeBackend kind)
	{
		let fixture = scope VGProbeFixture(kind);
		if (!fixture.Ready)
			return;

		let image = VGSceneRenderer.RenderScene(fixture, scope (context) =>
			{
				// An even odd donut: the ring fills, the core stays open.
				let donut = scope PathBuilder();
				ShapeBuilder.BuildCircle(.(32.0f, 64.0f), 28.0f, donut);
				ShapeBuilder.BuildCircle(.(32.0f, 64.0f), 12.0f, donut);
				let donutPath = donut.ToPath();
				defer delete donutPath;
				context.FillPath(donutPath, ByteColor(255, 160, 60), .EvenOdd, false);

				// Stripes under a star shaped clip: only what is inside the star survives.
				context.PushState();
				context.Translate(96.0f, 64.0f);

				let star = scope PathBuilder();
				ShapeBuilder.BuildStar(.(0.0f, 0.0f), 30.0f, 12.0f, 5, star);
				let starPath = star.ToPath();
				defer delete starPath;
				context.PushClipPath(starPath);

				for (int32 i = -4; i <= 4; i++)
				{
					let stripe = scope:: PathBuilder();
					let y = (float)i * 8.0f - 2.0f;
					stripe.MoveTo(-32.0f, y);
					stripe.LineTo(32.0f, y);
					stripe.LineTo(32.0f, y + 4.0f);
					stripe.LineTo(-32.0f, y + 4.0f);
					stripe.Close();

					let stripePath = stripe.ToPath();
					defer:: delete stripePath;
					context.FillPath(stripePath, ByteColor(240, 200, 60), .NonZero, false);
				}

				context.PopClipPath();
				context.PopState();
			});

		defer delete image;
		Test.Assert((image != null) && image.Valid, "the scene rendered");

		// Inside the ring band.
		Test.Assert(image.At(32 + 20, 64)[0] > 200, "the ring filled");
		// The even odd core is OPEN, so the background shows through.
		Test.Assert(image.At(32, 64)[0] < 40, "the core stayed open");
		// Inside the star, where a stripe crosses.
		Test.Assert(image.At(96, 64)[0] > 180, "the clip let the stripes through");
		// On a stripe's row but OUTSIDE the star.
		Test.Assert(image.At(96 + 31, 64 - 31)[0] < 40, "and clipped them everywhere else");
	}

	/// A box's fill well inside it: the shader returns the fill early once a pixel is past every
	/// border and corner, so a see-through fill has to come out one colour from the middle up to each
	/// border, with a different width and radius on every side and corner, and the borders keep theirs.
	[Test]
	public static void ABoxsFillIsOneColourUpToItsBorders()
	{
		for (let kind in scope ProbeBackend[](.Vulkan, .WebGpu, .Dx12))
			ABoxsFillIsOneColourUpToItsBordersOn(kind);
	}

	private static void ABoxsFillIsOneColourUpToItsBordersOn(ProbeBackend kind)
	{
		let fixture = scope VGProbeFixture(kind);
		if (!fixture.Ready)
			return;

		let image = VGSceneRenderer.RenderScene(fixture, scope (context) =>
			{
				context.DrawBox(.(16, 16, 96, 96), .(30.0f, 4.0f, 12.0f, 0.0f), .(0.8f, 0.2f, 0.4f, 0.5f),
					.(3.0f, 9.0f, 5.0f, 1.0f), ByteColor(40, 200, 40));
			});
		defer delete image;
		Test.Assert((image != null) && image.Valid, "the scene rendered");

		bool Green(uint32 x, uint32 y) => (image.At(x, y)[1] > 150) && (image.At(x, y)[0] < 100);
		bool Dark(uint32 x, uint32 y) => (image.At(x, y)[0] < 12) && (image.At(x, y)[1] < 12) && (image.At(x, y)[2] < 12);
		bool Same(uint32 x, uint32 y)
		{
			for (int c < 4)
			{
				if (Math.Abs((int)image.At(x, y)[c] - (int)image.At(64, 64)[c]) > 2)
					return false;
			}
			return true;
		}
		Test.Assert(!Dark(64, 64), "the fill shows");
		Test.Assert(!Green(64, 64));
		// Inside the borders (left 1, right 9, top 3, bottom 5): x 17..102, y 19..106.
		for (uint32 x = 17; x < 103; x++)
			Test.Assert(Same(x, 64), scope $"x {x}");
		for (uint32 y = 19; y < 107; y++)
			Test.Assert(Same(64, y), scope $"y {y}");
		Test.Assert(Green(16, 64), "the left border");
		Test.Assert(Green(103, 64), "the right border");
		Test.Assert(Green(64, 18), "the top border");
		Test.Assert(Green(64, 107), "the bottom border");
		Test.Assert(Dark(18, 18), "outside the top left corner's arc");
	}

	[Test]
	public static void TheColourPipelinesAgreeAndSpreadsRepeat()
	{
		// Every backend: the colour pipelines and the spreads is configured per backend, so one passing says nothing
		// about the other.
		for (let kind in scope ProbeBackend[](.Vulkan, .WebGpu, .Dx12))
			TheColourPipelinesAgreeAndSpreadsRepeatOn(kind);
	}

	private static void TheColourPipelinesAgreeAndSpreadsRepeatOn(ProbeBackend kind)
	{
		let fixture = scope VGProbeFixture(kind);
		if (!fixture.Ready)
			return;

		let image = VGSceneRenderer.RenderScene(fixture, scope (context) =>
			{
				// A solid and a same colour two stop gradient, butted together: the seam is
				// the test. One decodes through the vertex colour, the other through the
				// ramp, and the two have to land on the same value.
				let solid = scope PathBuilder();
				solid.MoveTo(0, 0);
				solid.LineTo(32, 0);
				solid.LineTo(32, 40);
				solid.LineTo(0, 40);
				solid.Close();
				let solidPath = solid.ToPath();
				defer delete solidPath;
				context.FillPath(solidPath, ByteColor(180, 60, 40), .NonZero, false);

				let flat = scope VGLinearGradientFill(.(32.0f, 0.0f), .(64.0f, 0.0f));
				flat.AddStop(0.0f, ByteColor(180, 60, 40));
				flat.AddStop(1.0f, ByteColor(180, 60, 40));

				let gradient = scope PathBuilder();
				gradient.MoveTo(32, 0);
				gradient.LineTo(64, 0);
				gradient.LineTo(64, 40);
				gradient.LineTo(32, 40);
				gradient.Close();
				let gradientPath = gradient.ToPath();
				defer delete gradientPath;
				context.FillPath(gradientPath, flat, .NonZero, false);

				// A red to blue ramp over a third of the band, REPEATED: it should read red
				// again where the second period starts.
				let @repeat = scope VGLinearGradientFill(.(0.0f, 0.0f), .(32.0f, 0.0f));
				@repeat.AddStop(0.0f, ByteColor(220, 40, 40));
				@repeat.AddStop(1.0f, ByteColor(40, 40, 220));
				@repeat.Spread = .Repeat;

				let band = scope PathBuilder();
				band.MoveTo(0, 80);
				band.LineTo(96, 80);
				band.LineTo(96, 120);
				band.LineTo(0, 120);
				band.Close();
				let bandPath = band.ToPath();
				defer delete bandPath;
				context.FillPath(bandPath, @repeat, .NonZero, false);
			});

		defer delete image;
		Test.Assert((image != null) && image.Valid, "the scene rendered");

		let solid = image.At(16, 20);
		let gradient = image.At(48, 20);
		Test.Assert(Math.Abs((int32)solid[0] - (int32)gradient[0]) <= 2, "red agrees");
		Test.Assert(Math.Abs((int32)solid[1] - (int32)gradient[1]) <= 2, "green agrees");
		Test.Assert(Math.Abs((int32)solid[2] - (int32)gradient[2]) <= 2, "blue agrees");
		// And both are the colour that was actually authored.
		Test.Assert(Math.Abs((int32)solid[0] - 180) <= 2, "and it is the authored colour");

		let periodStart = image.At(4, 100);
		let periodEnd = image.At(30, 100);
		let secondPeriod = image.At(36, 100);
		Test.Assert(periodStart[0] > periodStart[2], "the first period starts red");
		Test.Assert(periodEnd[2] > periodEnd[0], "and ends blue");
		Test.Assert(secondPeriod[0] > secondPeriod[2], "then repeats back to red");
	}

	[Test]
	public static void TheBlendModesActOverALightStrip()
	{
		// Every backend: the blend modes is configured per backend, so one passing says nothing
		// about the other.
		for (let kind in scope ProbeBackend[](.Vulkan, .WebGpu, .Dx12))
			TheBlendModesActOverALightStripOn(kind);
	}

	private static void TheBlendModesActOverALightStripOn(ProbeBackend kind)
	{
		let fixture = scope VGProbeFixture(kind);
		if (!fixture.Ready)
			return;

		let image = VGSceneRenderer.RenderScene(fixture, scope (context) =>
			{
				let strip = scope PathBuilder();
				strip.MoveTo(0, 48);
				strip.LineTo(128, 48);
				strip.LineTo(128, 80);
				strip.LineTo(0, 80);
				strip.Close();
				let stripPath = strip.ToPath();
				defer delete stripPath;
				context.FillPath(stripPath, ByteColor(220, 220, 225), .NonZero, false);

				for (let entry in scope (float x, VGBlendMode mode)[3](
					(20.0f, .Additive), (60.0f, .Multiply), (100.0f, .Normal)))
				{
					context.SetBlendMode(entry.mode);

					let circle = scope:: PathBuilder();
					ShapeBuilder.BuildCircle(.(entry.x, 64.0f), 14.0f, circle);
					let circlePath = circle.ToPath();
					defer:: delete circlePath;
					context.FillPath(circlePath, ByteColor(180, 60, 40), .NonZero, false);

					context.SetBlendMode(.Normal);
				}
			});

		defer delete image;
		Test.Assert((image != null) && image.Valid, "the scene rendered");

		let strip = image.At(40, 64);
		let additive = image.At(20, 64);
		let multiply = image.At(60, 64);
		let normal = image.At(100, 64);

		Test.Assert(additive[0] >= 250, "adding clips the red channel");
		Test.Assert((int32)multiply[1] < (int32)strip[1] - 40, "multiplying darkens the strip");
		Test.Assert(Math.Abs((int32)normal[0] - 180) <= 2, "and normal is the authored red");
		Test.Assert(Math.Abs((int32)normal[1] - 60) <= 2, "and its green");
	}

	/// The same scene in a Linear and an Encoded canvas. Linear blends linear light (half black
	/// over white is 73% grey, byte 188); Encoded blends the encoded values as browsers do (50%
	/// grey, byte 128). A gradient's ramp is baked from the authored stops, so it runs as
	/// authored in both (its middle is byte 128) once Encoded re-encodes what it samples, and a
	/// solid colour reads as authored in both.
	[Test]
	public static void AnEncodedCanvasBlendsEncodedValuesALinearOneLinearLight()
	{
		for (let kind in scope ProbeBackend[](.Vulkan, .WebGpu, .Dx12))
			BlendSpacesOn(kind);
	}

	private struct BlendSpaceReadings
	{
		public int HalfBlack;   // half transparent black over white
		public int GradientMid; // a black to white gradient's middle
		public int[3] Solid;
	}

	private static void BlendSpacesOn(ProbeBackend kind)
	{
		let fixture = scope VGProbeFixture(kind);
		if (!fixture.Ready)
			return;

		let linear = ReadBlendSpace(fixture, .Linear);
		let encoded = ReadBlendSpace(fixture, .Encoded);
		let name = kind.ToString(.. scope .());
		Test.Assert(Math.Abs(linear.HalfBlack - 188) <= 2, scope $"{name} linear: half black over white read {linear.HalfBlack}");
		Test.Assert(Math.Abs(encoded.HalfBlack - 128) <= 2, scope $"{name} encoded: half black over white read {encoded.HalfBlack}");
		Test.Assert(Math.Abs(linear.GradientMid - 128) <= 6, scope $"{name} linear: the gradient's middle read {linear.GradientMid}");
		Test.Assert(Math.Abs(encoded.GradientMid - 128) <= 6, scope $"{name} encoded: the gradient's middle read {encoded.GradientMid}");
		int[3] authored = .(180, 60, 40);
		for (int c < 3)
		{
			Test.Assert(Math.Abs(linear.Solid[c] - authored[c]) <= 2, scope $"{name} linear: a solid colour as authored");
			Test.Assert(Math.Abs(encoded.Solid[c] - authored[c]) <= 2, scope $"{name} encoded: a solid colour as authored");
		}
	}

	private static BlendSpaceReadings ReadBlendSpace(VGProbeFixture fixture, VGBlendSpace space)
	{
		let image = VGSceneRenderer.RenderScene(fixture, scope (context) =>
			{
				let white = Rect(0, 0, 128, 40);
				defer delete white;
				context.FillPath(white, ByteColor(255, 255, 255), .NonZero, false);
				context.FillPath(white, Color(0.0f, 0.0f, 0.0f, 0.5f), .NonZero, false);

				let ramp = scope VGLinearGradientFill(.(0.0f, 0.0f), .(128.0f, 0.0f));
				ramp.AddStop(0.0f, ByteColor(0, 0, 0));
				ramp.AddStop(1.0f, ByteColor(255, 255, 255));
				let band = Rect(0, 44, 128, 84);
				defer delete band;
				context.FillPath(band, ramp, .NonZero, false);

				let solid = Rect(0, 88, 128, 128);
				defer delete solid;
				context.FillPath(solid, ByteColor(180, 60, 40), .NonZero, false);
			}, 1, space);
		defer delete image;
		Test.Assert((image != null) && image.Valid, "the scene rendered");

		var readings = BlendSpaceReadings();
		readings.HalfBlack = image.At(64, 20)[0];
		readings.GradientMid = image.At(64, 64)[0];
		let solid = image.At(64, 108);
		for (int c < 3)
			readings.Solid[c] = solid[c];
		return readings;
	}

	/// Clip paths NEST as intersections: two rounded clips, the inner overlapping the outer's top
	/// left corner, then a clip rect inside the outer. Red fills the canvas under both clips and
	/// only their intersection shows, the outer's rounded corner included; with the inner popped,
	/// blue fills the outer alone; inside it, a clip rect confines green to its left part.
	/// A stencil then cover fill under a clip path stays inside the clip. A concave shape over the
	/// whole canvas, filled inside a rounded clip: its cover passed wherever the stencil was not
	/// the clip value, which includes everywhere outside the clip (stencil nought), so it painted
	/// the corners.
	[Test]
	public static void AStencilFillUnderAClipPathStaysInsideTheClip()
	{
		for (let kind in scope ProbeBackend[](.Vulkan, .WebGpu, .Dx12))
			ClippedStencilFillOn(kind);
	}

	private static void ClippedStencilFillOn(ProbeBackend kind)
	{
		let fixture = scope VGProbeFixture(kind);
		if (!fixture.Ready)
			return;

		let image = VGSceneRenderer.RenderScene(fixture, scope (context) =>
			{
				let clipBuilder = scope PathBuilder();
				ShapeBuilder.BuildRoundedRect(.(16, 16, 96, 96), .(24), clipBuilder);
				let clip = clipBuilder.ToPath();
				defer delete clip;
				context.PushClipPath(clip);
				// The canvas with a notch cut up from its bottom edge to the middle.
				let dentedBuilder = scope PathBuilder();
				dentedBuilder.MoveTo(0, 0);
				dentedBuilder.LineTo(128, 0);
				dentedBuilder.LineTo(128, 128);
				dentedBuilder.LineTo(64, 64);
				dentedBuilder.LineTo(0, 128);
				dentedBuilder.Close();
				let dented = dentedBuilder.ToPath();
				defer delete dented;
				context.FillPath(dented, ByteColor(255, 0, 0), .NonZero, false);
				context.PopClipPath();
				// The clip mask is intact after the fill: a fill after the pop covers everything.
				let band = Rect(0, 120, 128, 128);
				defer delete band;
				context.FillPath(band, ByteColor(0, 0, 255), .NonZero, false);
			});
		defer delete image;
		Test.Assert((image != null) && image.Valid, "the scene rendered");

		let name = kind.ToString(.. scope .());
		bool Red(uint32 x, uint32 y) => (image.At(x, y)[0] > 200) && (image.At(x, y)[2] < 60);
		bool Blue(uint32 x, uint32 y) => (image.At(x, y)[2] > 200) && (image.At(x, y)[0] < 60);
		bool Dark(uint32 x, uint32 y) => (image.At(x, y)[0] < 40) && (image.At(x, y)[1] < 40) && (image.At(x, y)[2] < 40);
		Test.Assert(Red(40, 40), scope $"{name}: inside the shape and the clip");
		Test.Assert(Red(100, 40), scope $"{name}: inside the shape and the clip, right");
		Test.Assert(Dark(4, 4), scope $"{name}: inside the shape, outside the clip");
		Test.Assert(Dark(124, 60), scope $"{name}: inside the shape, right of the clip");
		Test.Assert(Dark(20, 20), scope $"{name}: inside the shape, outside the clip's rounded corner");
		Test.Assert(Dark(64, 100), scope $"{name}: inside the clip, in the notch");
		Test.Assert(Blue(4, 124), scope $"{name}: after the pop, outside where the clip was");
		Test.Assert(Blue(64, 124), scope $"{name}: after the pop, in the notch");
	}

	[Test]
	public static void ClipPathsNestAsIntersectionsWithAClipRectInsideOne()
	{
		for (let kind in scope ProbeBackend[](.Vulkan, .WebGpu, .Dx12))
			NestedClipsOn(kind);
	}

	private static void NestedClipsOn(ProbeBackend kind)
	{
		let fixture = scope VGProbeFixture(kind);
		if (!fixture.Ready)
			return;

		let image = VGSceneRenderer.RenderScene(fixture, scope (context) =>
			{
				let full = Rect(0, 0, 128, 128);
				defer delete full;
				let outerBuilder = scope PathBuilder();
				ShapeBuilder.BuildRoundedRect(.(16, 16, 96, 96), .(24), outerBuilder);
				let outer = outerBuilder.ToPath();
				defer delete outer;
				let innerBuilder = scope PathBuilder();
				ShapeBuilder.BuildRoundedRect(.(4, 4, 64, 64), .(12), innerBuilder);
				let inner = innerBuilder.ToPath();
				defer delete inner;

				context.PushClipPath(outer);
				context.PushClipPath(inner);
				context.FillPath(full, ByteColor(255, 0, 0), .NonZero, false);
				context.PopClipPath();
				// The outer alone, below the inner's square: blue.
				let lower = Rect(0, 72, 128, 128);
				defer delete lower;
				context.FillPath(lower, ByteColor(0, 0, 255), .NonZero, false);
				// A clip rect inside the outer: green on its left part of the band x 72..128.
				context.PushClipRect(.(72, 0, 24, 72));
				context.FillPath(full, ByteColor(0, 255, 0), .NonZero, false);
				context.PopClip();
				context.PopClipPath();
			});
		defer delete image;
		Test.Assert((image != null) && image.Valid, "the scene rendered");

		let name = kind.ToString(.. scope .());
		bool Red(uint32 x, uint32 y) => (image.At(x, y)[0] > 200) && (image.At(x, y)[2] < 60);
		bool Blue(uint32 x, uint32 y) => (image.At(x, y)[2] > 200) && (image.At(x, y)[0] < 60);
		bool Green(uint32 x, uint32 y) => (image.At(x, y)[1] > 200) && (image.At(x, y)[0] < 60);
		bool Dark(uint32 x, uint32 y) => (image.At(x, y)[0] < 40) && (image.At(x, y)[1] < 40) && (image.At(x, y)[2] < 40);
		Test.Assert(Red(40, 40), scope $"{name}: inside both");
		Test.Assert(Dark(19, 19), scope $"{name}: inside the inner, outside the outer's rounded corner");
		Test.Assert(Dark(10, 40), scope $"{name}: inside the inner, left of the outer");
		Test.Assert(Dark(70, 40), scope $"{name}: inside the outer, right of the inner, before the clip rect");
		Test.Assert(Dark(64, 66), scope $"{name}: inside the inner's square, outside its rounded corner");
		Test.Assert(Blue(60, 100), scope $"{name}: the outer alone after the pop");
		Test.Assert(Dark(108, 108), scope $"{name}: outside the outer's rounded corner");
		Test.Assert(Green(84, 40), scope $"{name}: the clip rect inside the outer");
		Test.Assert(Dark(100, 40), scope $"{name}: inside the outer, right of the clip rect");
		Test.Assert(Dark(84, 8), scope $"{name}: inside the clip rect, above the outer");
	}

	/// Analytic boxes: a rounded fill with whole pixel straight edges, a one pixel border with no
	/// halo, and a border width per side, drawn by the box shader.
	[Test]
	public static void AnalyticBoxesFillBorderWithoutAHaloAndTakeAWidthPerSide()
	{
		for (let kind in scope ProbeBackend[](.Vulkan, .WebGpu, .Dx12))
			BoxesOn(kind);
	}

	private static void BoxesOn(ProbeBackend kind)
	{
		let fixture = scope VGProbeFixture(kind);
		if (!fixture.Ready)
			return;

		let image = VGSceneRenderer.RenderScene(fixture, scope (context) =>
			{
				// A rounded fill.
				context.DrawBox(.(16, 16, 48, 48), .(16.0f), ByteColor(220, 40, 40));
				// A one pixel border, no fill.
				context.DrawBox(.(80, 16, 32, 32), .(), .(0, 0, 0, 0), .(1.0f), ByteColor(60, 60, 240));
				// Six pixels of border on the left, none on the right, two above and below.
				context.DrawBox(.(16, 80, 48, 32), .(), .(0, 0, 0, 0), .(2.0f, 0.0f, 2.0f, 6.0f), ByteColor(40, 200, 40));
				// A canvas scaled to 0.48 (a game UI at a reference resolution): a 2 px border,
				// snapped to one whole device pixel.
				context.PushState();
				context.Scale(0.48f, 0.48f);
				context.DrawBox(.(180, 152, 40, 16), .(), .(0, 0, 0, 0), .(2.0f), ByteColor(40, 200, 40));
				context.PopState();
				// A colour per side, four pixels wide: red above, green right, blue below, white left.
				context.DrawBox(.(80, 64, 40, 40), .(), .(0, 0, 0, 0), .(4.0f),
					BorderColors(ByteColor(220, 40, 40), ByteColor(40, 200, 40), ByteColor(60, 60, 240), ByteColor(255, 255, 255)));
			});
		defer delete image;
		Test.Assert((image != null) && image.Valid, "the scene rendered");

		let name = kind.ToString(.. scope .());
		bool Red(uint32 x, uint32 y) => (image.At(x, y)[0] > 200) && (image.At(x, y)[1] < 80);
		bool Blue(uint32 x, uint32 y) => (image.At(x, y)[2] > 200) && (image.At(x, y)[0] < 100);
		bool Green(uint32 x, uint32 y) => (image.At(x, y)[1] > 180) && (image.At(x, y)[0] < 100);
		bool Dark(uint32 x, uint32 y) => (image.At(x, y)[0] < 12) && (image.At(x, y)[1] < 12) && (image.At(x, y)[2] < 12);

		// The fill: inside, its straight edges on whole pixels (no fringe), and clear outside
		// its rounded corner.
		Test.Assert(Red(40, 40), scope $"{name}: the fill");
		Test.Assert(Red(40, 16), scope $"{name}: the fill's top row");
		Test.Assert(Dark(40, 15), scope $"{name}: nothing above the fill");
		Test.Assert(Dark(18, 18), scope $"{name}: outside the corner's arc");
		// The one pixel border: its row lit, nothing outside it, the inside clear.
		Test.Assert(Blue(96, 16), scope $"{name}: the border's row");
		Test.Assert(Dark(96, 15), scope $"{name}: no halo outside the border");
		Test.Assert(Dark(96, 18), scope $"{name}: no fill inside the border");
		Test.Assert(Blue(80, 30), scope $"{name}: the border's column");
		Test.Assert(Dark(79, 30), scope $"{name}: no halo left of the border");
		// Per side: six on the left, none on the right.
		var left = 0;
		for (uint32 x = 14; x < 30; x++)
			left += Green(x, 96) ? 1 : 0;
		Test.Assert(left == 6, scope $"{name}: {left} pixels of left border");
		Test.Assert(Dark(62, 96), scope $"{name}: no right border");
		Test.Assert(Dark(64, 96), scope $"{name}: nothing right of the box");
		Test.Assert(Green(40, 80), scope $"{name}: the top border");
		Test.Assert(Dark(40, 83), scope $"{name}: inside, under the top border");
		// The scaled box: device 86.4..105.6 x 72.96..80.64, snapped to 86..106 x 73..81; its top
		// border one full pixel row, nothing above it, nothing under it.
		Test.Assert(Green(96, 73), scope $"{name}: the scaled box's top border");
		Test.Assert(Dark(96, 72), scope $"{name}: nothing above the scaled box");
		Test.Assert(Dark(96, 75), scope $"{name}: one pixel, nothing under it");
		// Per side colours: each side's middle is its own; the top left corner splits along its
		// diagonal (nearer the left edge white, nearer the top red); the inside stays clear.
		bool White(uint32 x, uint32 y) => (image.At(x, y)[0] > 230) && (image.At(x, y)[1] > 230) && (image.At(x, y)[2] > 230);
		Test.Assert(Red(100, 65), scope $"{name}: the top side");
		Test.Assert(Green(118, 84), scope $"{name}: the right side");
		Test.Assert(Blue(100, 102), scope $"{name}: the bottom side");
		Test.Assert(White(81, 84), scope $"{name}: the left side");
		Test.Assert(White(81, 67), scope $"{name}: the corner, nearer the left edge");
		Test.Assert(Red(83, 65), scope $"{name}: the corner, nearer the top");
		Test.Assert(Dark(100, 84), scope $"{name}: the inside clear");
	}

	/// A layer fades a group as one, nests, and clips inside. Half of opaque red over black is
	/// byte 188 linear and 128 encoded, where the overlap of two half red shapes would be 225 and
	/// 191; a quarter of white (a half layer in a half layer) is 137 and 64. A clip path and a
	/// clip rect inside a layer clip there, at the right place. Linear, encoded, and multisampled.
	[Test]
	public static void ALayerFadesAGroupAsOneNestsAndClipsInside()
	{
		for (let kind in scope ProbeBackend[](.Vulkan, .WebGpu, .Dx12))
		{
			LayersOn(kind, .Linear, 1);
			LayersOn(kind, .Encoded, 1);
			LayersOn(kind, .Linear, 4);
		}
	}

	private static void LayersOn(ProbeBackend kind, VGBlendSpace space, uint32 sampleCount)
	{
		let fixture = scope VGProbeFixture(kind);
		if (!fixture.Ready)
			return;

		let image = VGSceneRenderer.RenderScene(fixture, scope (context) =>
			{
				context.PushLayer(0.5f);
				context.FillRect(.(8, 4, 40, 20), ByteColor(255, 0, 0));
				context.FillRect(.(28, 4, 40, 20), ByteColor(255, 0, 0));
				context.PopLayer();

				context.PushLayer(0.5f);
				context.PushLayer(0.5f);
				context.FillRect(.(8, 32, 40, 20), ByteColor(255, 255, 255));
				context.PopLayer();
				context.PopLayer();

				context.PushLayer(1.0f);
				let clip = Rect(70, 60, 95, 100);
				defer delete clip;
				context.PushClipPath(clip);
				context.FillRect(.(70, 60, 50, 40), ByteColor(255, 255, 255));
				context.PopClipPath();
				context.PushClipRect(.(8, 60, 20, 40));
				context.FillRect(.(8, 60, 52, 40), ByteColor(255, 255, 255));
				context.PopClip();
				context.PopLayer();
			}, sampleCount, space);
		defer delete image;
		Test.Assert((image != null) && image.Valid, "the scene rendered");

		let name = scope $"{kind} {space} x{sampleCount}";
		let encoded = space == .Encoded;
		let half = encoded ? 128 : 188;
		let quarter = encoded ? 64 : 137;
		let alone = (int)image.At(18, 14)[0];
		let overlap = (int)image.At(38, 14)[0];
		let quartered = (int)image.At(28, 42)[0];
		Test.Assert(Math.Abs(alone - half) <= 2, scope $"{name}: a half layer's red read {alone}");
		Test.Assert(Math.Abs(overlap - half) <= 2, scope $"{name}: the overlap read {overlap}, drawn once, not twice");
		Test.Assert(image.At(38, 14)[1] <= 2, scope $"{name}: no green in the red");
		Test.Assert(Math.Abs(quartered - quarter) <= 2, scope $"{name}: a half layer in a half layer read {quartered}");
		Test.Assert(image.At(80, 80)[0] >= 253, scope $"{name}: inside the clip path");
		Test.Assert(image.At(110, 80)[0] <= 2, scope $"{name}: outside the clip path");
		Test.Assert(image.At(9, 80)[0] >= 253, scope $"{name}: inside the clip rect, at its edge");
		Test.Assert(image.At(45, 80)[0] <= 2, scope $"{name}: outside the clip rect");
		Test.Assert(image.At(6, 80)[0] <= 2, scope $"{name}: left of the content: the layer lands where it was drawn");
	}

	/// A white square 20 px wide in a layer blurred by a sigma of 4, read across its middle row in
	/// an Encoded canvas (the blur blends encoded values): the middle nearly white, the pixels
	/// either side of the edge half each, a sigma out about a fifth, three sigmas out nothing, the
	/// same down as across. Single and multisampled.
	[Test]
	public static void ALayerBlursBeforeItsComposite()
	{
		for (let kind in scope ProbeBackend[](.Vulkan, .WebGpu, .Dx12))
		{
			LayerBlurOn(kind, 1);
			LayerBlurOn(kind, 4);
		}
	}

	private static void LayerBlurOn(ProbeBackend kind, uint32 sampleCount)
	{
		let fixture = scope VGProbeFixture(kind);
		if (!fixture.Ready)
			return;

		let image = VGSceneRenderer.RenderScene(fixture, scope (context) =>
			{
				context.PushLayer(1.0f, .Normal, 4.0f);
				context.FillRect(.(40, 40, 20, 20), ByteColor(255, 255, 255));
				context.PopLayer();
			}, sampleCount, .Encoded);
		defer delete image;
		Test.Assert((image != null) && image.Valid, "the scene rendered");

		let name = scope $"{kind} x{sampleCount}";
		let middle = (int)image.At(50, 50)[0];
		let inside = (int)image.At(40, 50)[0];
		let outside = (int)image.At(39, 50)[0];
		let sigmaOut = (int)image.At(36, 50)[0];
		let far = (int)image.At(26, 50)[0];
		let detail = scope $"{name}: middle {middle}, edge {inside}/{outside}, a sigma out {sigmaOut}, far {far}";
		Test.Assert(middle >= 240, detail);
		Test.Assert(Math.Abs(inside + outside - 252) <= 10, detail); // the two halves of the edge
		Test.Assert(inside > outside, detail);
		Test.Assert(Math.Abs(sigmaOut - 48) <= 10, detail);
		Test.Assert(far <= 2, detail);
		Test.Assert(Math.Abs((int)image.At(50, 39)[0] - outside) <= 2, scope $"{detail}: down as across");
		Test.Assert(Math.Abs((int)image.At(60, 50)[0] - outside) <= 2, scope $"{detail}: and symmetric");
	}

	/// Colour filters on a layer, CSS's matrices on byte values as authored, so an Encoded and a
	/// Linear canvas read the same: a red square greyed reads its luma, 0.2126 of 255; a white one
	/// at brightness 0.5 reads half; saturate(2) leaves red red (it cannot be more vivid);
	/// hue-rotate(180deg) turns red to 0.426 cyan (CSS's matrix, its red row below 0 clamped);
	/// invert turns blue yellow; a plain layer is untouched.
	[Test]
	public static void ALayersColourFilterAppliesCSSsMatricesInEitherBlendSpace()
	{
		for (let kind in scope ProbeBackend[](.Vulkan, .WebGpu, .Dx12))
		{
			LayerFiltersOn(kind, 1, .Encoded);
			LayerFiltersOn(kind, 4, .Encoded);
			LayerFiltersOn(kind, 1, .Linear);
		}
	}

	/// A 20 pixel square of `fill` in a layer of its own, filtered by `color`.
	private static void FilteredSquare(VGContext context, float x, float y, VGColorMatrix color, Color fill)
	{
		context.PushLayer(1.0f, .Normal, 0.0f, color);
		context.FillRect(.(x, y, 20, 20), fill);
		context.PopLayer();
	}

	private static void LayerFiltersOn(ProbeBackend kind, uint32 sampleCount, VGBlendSpace blendSpace)
	{
		let fixture = scope VGProbeFixture(kind);
		if (!fixture.Ready)
			return;

		let image = VGSceneRenderer.RenderScene(fixture, scope (context) =>
			{
				FilteredSquare(context, 8, 8, VGColorMatrix.Grayscale(1.0f), ByteColor(255, 0, 0));
				FilteredSquare(context, 40, 8, VGColorMatrix.Brightness(0.5f), ByteColor(255, 255, 255));
				FilteredSquare(context, 72, 8, VGColorMatrix.Saturate(2.0f), ByteColor(255, 0, 0));
				FilteredSquare(context, 104, 8, .(), ByteColor(0, 128, 255));
				FilteredSquare(context, 8, 40, VGColorMatrix.HueRotate(180.0f), ByteColor(255, 0, 0));
				FilteredSquare(context, 40, 40, VGColorMatrix.Invert(1.0f), ByteColor(0, 0, 255));
				// A hard blue drop shadow 12 down and right of a green square, from the inverted
				// (filtered) picture: the shadow takes the shape after the filter, and its own colour.
				context.PushLayer(1.0f, .Normal, 0.0f, VGColorMatrix.Invert(1.0f), .(.(12.0f, 12.0f), 0.0f, ByteColor(0, 0, 255)));
				context.FillRect(.(72, 40, 20, 20), ByteColor(255, 0, 255));
				context.PopLayer();
				// A soft white one under a red square: solid in its middle, faded at its edge.
				context.PushLayer(1.0f, .Normal, 0.0f, .(), .(.(16.0f, 16.0f), 3.0f, ByteColor(255, 255, 255)));
				context.FillRect(.(8, 72, 24, 24), ByteColor(255, 0, 0));
				context.PopLayer();
			}, sampleCount, blendSpace);
		defer delete image;
		Test.Assert((image != null) && image.Valid, "the scene rendered");

		let name = scope $"{kind} x{sampleCount} {blendSpace}";
		void Near(uint32 x, uint32 y, int r, int g, int b)
		{
			let p = image.At(x, y);
			let text = scope $"{name} at {x},{y}: read {p[0]},{p[1]},{p[2]} wanted {r},{g},{b}";
			Test.Assert(Math.Abs((int)p[0] - r) <= 2, text);
			Test.Assert(Math.Abs((int)p[1] - g) <= 2, text);
			Test.Assert(Math.Abs((int)p[2] - b) <= 2, text);
		}
		Near(18, 18, 54, 54, 54);
		Near(50, 18, 128, 128, 128);
		Near(82, 18, 255, 0, 0);
		Near(114, 18, 0, 128, 255);
		Near(18, 50, 0, 109, 109);
		Near(50, 50, 255, 255, 0);
		Near(80, 48, 0, 255, 0); // the square, inverted
		Near(88, 56, 0, 255, 0); // over its shadow
		Near(98, 66, 0, 0, 255); // the shadow alone
		Near(78, 66, 0, 0, 0); // beside both
		Near(20, 84, 255, 0, 0); // the square over its soft shadow
		Near(40, 100, 255, 255, 255); // the shadow's middle, past the square
		let edge = (int)image.At(48, 100)[0]; // its edge, a blur's half
		Test.Assert((edge > 40) && (edge < 230), scope $"{name}: soft edge {edge}");
	}

	/// A red half and a blue half meet at x = 64; a backdrop blur over the middle of the seam mixes
	/// them there and leaves the seam sharp above it, and a half faded green layer drawn before it
	/// (moved under the backdrop's layer) still reads half. Encoded, so a half is byte 128.
	[Test]
	public static void ABackdropBlurBlursWhatTheCanvasDrewBehindAShape()
	{
		for (let kind in scope ProbeBackend[](.Vulkan, .WebGpu, .Dx12))
		{
			BackdropBlurOn(kind, 1);
			BackdropBlurOn(kind, 4);
		}
	}

	private static void BackdropBlurOn(ProbeBackend kind, uint32 sampleCount)
	{
		let fixture = scope VGProbeFixture(kind);
		if (!fixture.Ready)
			return;

		let image = VGSceneRenderer.RenderScene(fixture, scope (context) =>
			{
				context.FillRect(.(0, 0, 64, 128), ByteColor(255, 0, 0));
				context.FillRect(.(64, 0, 64, 128), ByteColor(0, 0, 255));
				context.PushLayer(0.5f);
				context.FillRect(.(8, 100, 20, 20), ByteColor(0, 255, 0));
				context.PopLayer();
				context.DrawBackdropBlur(.(40, 40, 48, 40), .(6.0f), 4.0f);
			}, sampleCount, .Encoded);
		defer delete image;
		Test.Assert((image != null) && image.Valid, "the scene rendered");

		let name = scope $"{kind} x{sampleCount}";
		let seamLeft = image.At(63, 60);
		let seamRight = image.At(64, 60);
		let detail = scope $"{name}: the seam in the backdrop {seamLeft[0]},{seamLeft[2]} | {seamRight[0]},{seamRight[2]}";
		Test.Assert(Math.Abs((int)seamLeft[0] + (int)seamRight[0] - 255) <= 12, detail); // mixed
		Test.Assert(Math.Abs((int)seamLeft[2] + (int)seamRight[2] - 255) <= 12, detail);
		Test.Assert(seamLeft[0] > 100, detail);
		Test.Assert(seamRight[2] > 100, detail);
		// And each side carries the other: a sharp seam also sums to the full value.
		Test.Assert(seamLeft[2] >= 60, detail);
		Test.Assert(seamRight[0] >= 60, detail);
		Test.Assert(image.At(63, 20)[0] >= 253, scope $"{name}: above the backdrop the seam is sharp");
		Test.Assert(image.At(63, 20)[2] <= 2, scope $"{name}: above the backdrop the seam is sharp");
		Test.Assert(image.At(64, 20)[2] >= 253, scope $"{name}: above the backdrop the seam is sharp");
		Test.Assert(image.At(44, 60)[0] >= 245, scope $"{name}: well inside the red, blurred red is red");
		Test.Assert(Math.Abs((int)image.At(18, 110)[1] - 128) <= 3, scope $"{name}: the earlier layer, half green");
	}

	/// An inset shadow on a rounded box: strong just inside the edge, gone at the middle, and
	/// nothing in the corners outside the arc (inside the shadow's quads, outside the box).
	[Test]
	public static void AnInsetBoxShadowStaysInsideItsRoundedBox()
	{
		for (let kind in scope ProbeBackend[](.Vulkan, .WebGpu, .Dx12))
		{
			let fixture = scope VGProbeFixture(kind);
			if (!fixture.Ready)
				continue;
			let image = VGSceneRenderer.RenderScene(fixture, scope (context) =>
				{
					context.FillBoxShadow(.(20, 20, 80, 80), .(24.0f), 8.0f, ByteColor(255, 0, 0), true);
				});
			defer delete image;
			Test.Assert((image != null) && image.Valid, "the scene rendered");
			let detail = scope $"{kind}: corner {image.At(21, 21)[0]}, edge {image.At(21, 60)[0]}, middle {image.At(60, 60)[0]}";
			Test.Assert(image.At(21, 21)[0] <= 2, detail); // outside the arc: no shadow
			Test.Assert(image.At(23, 23)[0] <= 2, detail);
			Test.Assert(image.At(21, 60)[0] >= 120, detail); // just inside the straight edge: strong
			Test.Assert(image.At(60, 60)[0] <= 4, detail); // the middle, 40 px in at sigma 4: gone
		}
	}

	/// An axis aligned rectangle path, the caller's to delete.
	private static Path Rect(float x0, float y0, float x1, float y1)
	{
		let builder = scope PathBuilder();
		builder.MoveTo(x0, y0);
		builder.LineTo(x1, y0);
		builder.LineTo(x1, y1);
		builder.LineTo(x0, y1);
		builder.Close();
		return builder.ToPath();
	}

	[Test]
	public static void MultisamplingSoftensAHardDiagonal()
	{
		// Every backend: the multisample resolve is configured per backend, so one passing says nothing
		// about the other.
		for (let kind in scope ProbeBackend[](.Vulkan, .WebGpu, .Dx12))
			MultisamplingSoftensAHardDiagonalOn(kind);
	}

	private static void MultisamplingSoftensAHardDiagonalOn(ProbeBackend kind)
	{
		// A stencil then cover fill has HARD edges: there are no analytic fringes, so what
		// smooths an edge is the multisample resolve and nothing else. A diagonal must alias
		// at one sample, every pixel wholly background or wholly fill, and antialias at four.
		let fixture = scope VGProbeFixture(kind);
		if (!fixture.Ready)
			return;

		delegate void(VGContext) diagonal = scope (context) =>
			{
				let triangle = scope PathBuilder();
				triangle.MoveTo(10, 10);
				triangle.LineTo(110, 10);
				triangle.LineTo(10, 110);
				triangle.Close();
				let path = triangle.ToPath();
				defer delete path;
				context.FillPath(path, ByteColor(180, 60, 40), .NonZero, false);
			};

		let aliased = VGSceneRenderer.RenderScene(fixture, diagonal, 1);
		defer delete aliased;
		let smooth = VGSceneRenderer.RenderScene(fixture, diagonal, 4);
		defer delete smooth;

		Test.Assert((aliased != null) && aliased.Valid, "the aliased scene rendered");
		Test.Assert((smooth != null) && smooth.Valid, "the multisampled one too");

		// The interior keeps the authored colour exactly through the resolve.
		Test.Assert(Math.Abs((int32)smooth.At(20, 20)[0] - 180) <= 2, "the interior is untouched");
		Test.Assert(Math.Abs((int32)smooth.At(20, 20)[1] - 60) <= 2, "in green too");

		Test.Assert(CountIntermediate(aliased) == 0, "one sample leaves a hard edge");
		Test.Assert(CountIntermediate(smooth) >= 30, "four samples soften it");
	}

	/// The in between reds across the hypotenuse: every column from 30 to 90 crosses it once.
	/// The fill is 180 and the background nought.
	private static int CountIntermediate(CapturedImage image)
	{
		var count = 0;
		for (uint32 x = 30; x <= 90; x++)
		{
			for (uint32 y = 10; y <= 110; y++)
			{
				let r = image.At(x, y)[0];
				if ((r > 15) && (r < 165))
					count++;
			}
		}
		return count;
	}
}
