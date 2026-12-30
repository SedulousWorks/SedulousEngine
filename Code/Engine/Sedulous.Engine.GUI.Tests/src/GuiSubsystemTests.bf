using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Engine.GUI;
using Sedulous.Fonts;
using Sedulous.Fonts.Resource;
using Sedulous.GUI;
using internal Sedulous.GUI;
using Sedulous.GUI.Resources;
using Sedulous.Render;
using Sedulous.RHI;
using Sedulous.RHI.Null;

namespace Sedulous.Engine.GUI.Tests;

/// The subsystem's core: the screen tier (the screen stack under the overlay layer) and the scene
/// tier (a root per scene); the game's sheets in order over the theme, restyled when one is cooked
/// again; the fonts; both tiers drawn into the engine's overlay passes (the Null device, the
/// shaders from the data root), the screen's placed at the game's resolution and orientation (its
/// pointer taken to the tier's pixels), a tier per run; the overlay layer, modal while it shows;
/// an editor's preview.
class GuiSubsystemTests
{
	private static bool Near(float actual, float expected, float tolerance = 0.001f) =>
		Math.Abs(actual - expected) < tolerance;

	[Test]
	public static void TheScreenTierHoldsTheTouchGuideUnderTheScreenStackUnderTheOverlayLayerAndEachSceneARootOfItsOwn()
	{
		let engine = scope GuiTestEngine();
		let screen = engine.Gui.ScreenRoot;
		Test.Assert(screen != null);
		Test.Assert(screen.ChildCount == 3);
		Test.Assert(screen.GetChildAt(0) === engine.Gui.TouchGuide);
		Test.Assert(screen.GetChildAt(1) === engine.Gui.Screens);
		Test.Assert(screen.GetChildAt(2) === engine.Gui.OverlayLayer);
		Test.Assert(engine.Gui.GuiContext.ResourceProvider === engine.Gui.Resources);
		Test.Assert(engine.Gui.Fonts != null);

		let level = engine.Scenes.CreateScene("level");
		let root = engine.Gui.SceneRootFor(level);
		Test.Assert(root != null);
		Test.Assert(root !== screen);
		engine.Scenes.DestroyScene(level);
		Test.Assert(engine.Gui.SceneRootFor(level) == null); // compared, never followed
		Test.Assert(engine.Gui.ScreenRoot === screen, "the screen tier outlives a scene");
	}

	[Test]
	public static void TheGamesSheetsApplyInOrderOverTheThemeRestyleWhenOneIsCookedAgainAndADocumentPushesByItsGuid()
	{
		// DECLARED FIRST so it is freed LAST: the provider lets go of its bindings through it.
		let project = scope GuiTestProject("scratch_engine_gui_sheets");
		let shared = project.Sheet("base", "#box { width: 120px; height: 10px; }");
		let game = project.Sheet("game", "#box { width: 200px; }");
		let menu = project.Document("menu", "<Screen><Panel id=\"box\"/></Screen>");
		let engine = scope GuiTestEngine();
		engine.Gui.SetResourceManager(project.Resources);
		defer engine.Gui.SetResourceManager(null); // before the project goes
		engine.Gui.SetStyleSheets(scope Guid[](shared, game));
		Test.Assert(engine.Gui.StyleSheets.Length == 2);

		let pushed = engine.Gui.Screens.PushDocument(GuiTestProject.Braced(menu, .. scope .()));
		Test.Assert(pushed != null);
		engine.Gui.ScreenRoot.ViewportSize = .(800.0f, 600.0f);
		engine.Frame();
		let @box = engine.Gui.ScreenRoot.FindElement("box");
		Test.Assert(@box != null);
		Test.Assert(Near(@box.Size.X, 200.0f), "the game's over the shared one");
		Test.Assert(Near(@box.Size.Y, 10.0f), "what it leaves is the shared one's");

		let generation = engine.Gui.SheetGeneration;
		engine.Frame();
		Test.Assert(engine.Gui.SheetGeneration == generation, "nothing changed: nothing re-applied");
		project.RewriteSheet(game, "#box { width: 150px; }");
		engine.Frame();
		Test.Assert(engine.Gui.SheetGeneration == generation + 1);
		Test.Assert(Near(@box.Size.X, 150.0f));
	}

	/// Both tiers drawn, the screen half: the scene half is the case after.
	[Test]
	public static void TheScreenTierDrawsIntoTheEnginesOverlayPassItsLayersBeforeItsPass()
	{
		// DECLARED FIRST so it is freed LAST: the GUI's shutdown releases its renderers through it.
		let device = scope NullDevice();
		let engine = scope GuiTestEngine();
		engine.Gui.EnsureRenderReady(device, 2);
		Test.Assert(engine.Gui.IsRenderReady);
		Test.Assert(engine.Gui.GuiContext.PictureBaker != null);

		// A faded group on a screen: its layer is drawn before the screen's pass.
		let group = new Panel();
		group.Size = .(60.0f, 40.0f);
		let look = scope NodeBox();
		look.BackgroundColor = .(1.0f, 0.0f, 0.0f, 1.0f);
		group.SetBox(look);
		group.Alpha = 0.5f;
		let inner = new Panel();
		inner.Size = .(20.0f, 20.0f);
		let innerLook = scope NodeBox();
		innerLook.BackgroundColor = .(0.0f, 0.0f, 1.0f, 1.0f);
		inner.SetBox(innerLook);
		group.AddChild(inner);
		inner.ReleaseRef(); // the group holds it
		Test.Assert(engine.Gui.Screens.Push(group) != null);
		group.ReleaseRef(); // its screen holds it
		engine.Frame();

		var view = ScreenOverlayView();
		view.Width = 320;
		view.Height = 180;
		view.TargetFormat = .RGBA8UnormSrgb;
		Test.Assert(device.CreateCommandPool(.Graphics) case .Ok(var pool));
		defer device.DestroyCommandPool(ref pool);
		Test.Assert(pool.CreateEncoder() case .Ok(var encoder));
		defer pool.DestroyEncoder(ref encoder);

		let passesBefore = device.Counters().RenderPasses;
		engine.Gui.PrepareOverlay(encoder, view);
		let layerPasses = device.Counters().RenderPasses - passesBefore;
		Test.Assert(layerPasses == 1, "the faded group's layer, before the overlay pass opens");
		Test.Assert(Near(engine.Gui.ScreenRoot.ViewportSize.X, 320.0f));
		let pass = encoder.BeginRenderPass(.());
		Test.Assert(pass != null);
		let drawsBefore = device.Counters().Draws;
		engine.Gui.Render(pass, view);
		Test.Assert(device.Counters().Draws > drawsBefore);
		Test.Assert(device.Counters().RenderPasses - passesBefore == layerPasses + 1, "Render opened none");
		// Unprepared (another view): drawn in the pass all the same.
		let drawsUnprepared = device.Counters().Draws;
		engine.Gui.Render(pass, view);
		Test.Assert(device.Counters().Draws > drawsUnprepared);
		pass.End();
	}

	/// Both tiers drawn, the scene half: the view's scene root, laid out at its viewport, drawn while a
	/// canvas shows something; another scene's view draws nothing of it; its layers drawn in the
	/// prepare step before the view's pass.
	[Test]
	public static void TheSceneTierDrawsIntoTheEnginesOverlayPassForItsOwnScenesViewAlone()
	{
		let device = scope NullDevice();
		let engine = scope GuiTestEngine();
		engine.Gui.EnsureRenderReady(device, 2);
		Test.Assert(engine.Gui.IsRenderReady);

		let level = engine.Scenes.CreateScene("level");
		let root = engine.Gui.SceneRootFor(level);
		Test.Assert(root != null);
		let badge = new Panel();
		badge.Size = .(30.0f, 30.0f);
		let badgeLook = scope NodeBox();
		badgeLook.BackgroundColor = .(0.0f, 1.0f, 0.0f, 1.0f);
		badge.SetBox(badgeLook);
		// A canvas holds it: a scene's GUI draws while it shows something.
		let canvases = level.GetSystem<GuiCanvasComponentManager>();
		let hudEntity = level.CreateEntity("hud");
		let document = GuiTestEngine.MakeDocument("<Panel/>");
		defer delete document;
		canvases.Add(hudEntity).Document.SetDirect(document);
		engine.Frame();
		Test.Assert(canvases.Get(hudEntity).Root != null);
		canvases.Get(hudEntity).Root.AddChild(badge);
		badge.ReleaseRef(); // the canvas's tree holds it

		Test.Assert(device.CreateCommandPool(.Graphics) case .Ok(var pool));
		defer device.DestroyCommandPool(ref pool);
		Test.Assert(pool.CreateEncoder() case .Ok(var encoder));
		defer pool.DestroyEncoder(ref encoder);
		let pass = encoder.BeginRenderPass(.());
		Test.Assert(pass != null);
		var sceneView = SceneOverlayView();
		sceneView.SceneKey = level.Key;
		sceneView.ViewportX = 160;
		sceneView.ViewportWidth = 160;
		sceneView.ViewportHeight = 180;
		sceneView.TargetWidth = 320;
		sceneView.TargetHeight = 180;
		sceneView.TargetFormat = .RGBA8Unorm;
		let drawsScene = device.Counters().Draws;
		engine.Gui.Render(pass, sceneView);
		Test.Assert(device.Counters().Draws > drawsScene);
		Test.Assert(Near(root.ViewportSize.X, 160.0f));
		// A view of no scene of the GUI's draws nothing of this one.
		sceneView.SceneKey = .();
		let drawsOther = device.Counters().Draws;
		engine.Gui.Render(pass, sceneView);
		Test.Assert(device.Counters().Draws == drawsOther);
		// A scene showing nothing is not even laid out for the view.
		let empty = engine.Scenes.CreateScene("empty");
		let emptyRoot = engine.Gui.SceneRootFor(empty);
		Test.Assert(emptyRoot != null);
		let before = emptyRoot.ViewportSize;
		sceneView.SceneKey = empty.Key;
		engine.Gui.Render(pass, sceneView);
		Test.Assert(emptyRoot.ViewportSize == before, "no canvas, no billboard: nothing done");
		pass.End();

		// A faded group in the scene's GUI: the prepare step draws its layer before the view's
		// pass, as the screen's does, and the pass then only composites it.
		badge.Alpha = 0.5f;
		let mark = new Panel();
		mark.Size = .(10.0f, 10.0f);
		let markLook = scope NodeBox();
		markLook.BackgroundColor = .(1.0f, 1.0f, 1.0f, 1.0f);
		mark.SetBox(markLook);
		badge.AddChild(mark);
		mark.ReleaseRef(); // the badge holds it
		sceneView.SceneKey = level.Key;
		Test.Assert(pool.CreateEncoder() case .Ok(var sceneEncoder));
		defer pool.DestroyEncoder(ref sceneEncoder);
		let passesBefore = device.Counters().RenderPasses;
		engine.Gui.PrepareOverlay(sceneEncoder, sceneView);
		Test.Assert(device.Counters().RenderPasses - passesBefore == 1, "the group's layer");
		let scenePass = sceneEncoder.BeginRenderPass(.());
		Test.Assert(scenePass != null);
		// Changed after the prepare step: what is drawn is what was prepared, not laid out again.
		mark.Size = .(12.0f, 12.0f);
		Test.Assert(mark.IsLayoutDirty);
		let drawsPrepared = device.Counters().Draws;
		engine.Gui.Render(scenePass, sceneView);
		Test.Assert(device.Counters().Draws > drawsPrepared);
		Test.Assert(device.Counters().RenderPasses - passesBefore == 2, "Render opened none");
		Test.Assert(mark.IsLayoutDirty, "the prepared draw, not one laid out now");
		// Drawn once, what was prepared is gone: the view drawn again lays out and records in place.
		let drawsAgain = device.Counters().Draws;
		engine.Gui.Render(scenePass, sceneView);
		Test.Assert(device.Counters().Draws > drawsAgain);
		Test.Assert(!mark.IsLayoutDirty);
		scenePass.End();
		engine.Scenes.DestroyScene(empty);
		engine.Scenes.DestroyScene(level);
	}

	/// A font product of `family` baked at 24 pixels, with no tables: a family to resolve by name.
	private static void MakeFontProduct(Font font, StringView family)
	{
		font.SetFamily(family);
		let entry = new FontEntry();
		entry.PixelHeight = 24.0f;
		font.AddEntry(entry);
	}

	/// A game sheet's @font-face names a font asset by its guid, as every url() of a game's sheet
	/// does: the font joins the project's fonts under the face's name, which a label asking for
	/// that family and weight chooses. With no project font, the built-in draws and the face waits.
	[Test]
	public static void AGameSheetsFontFaceIsAFontAssetTheProjectsFontsTakeUnderTheFacesName()
	{
		// DECLARED FIRST so they are freed LAST: the GUI's services borrow them.
		let project = scope GuiTestProject("scratch_engine_gui_font_face");
		let body = scope Font();
		MakeFontProduct(body, "Body");
		let brand = project.Font("brand", "Fredoka");
		let css = scope String()..AppendF("@font-face {{ font-family: Brand; font-weight: 600; src: url(\"{}\"); }}", GuiTestProject.Braced(brand, .. scope .()));
		let game = project.Sheet("game", css);
		let menu = project.Document("menu", "<Screen><Label id=\"title\" text=\"A\"/></Screen>");
		let engine = scope GuiTestEngine();
		engine.Gui.SetResourceManager(project.Resources);
		defer engine.Gui.SetResourceManager(null); // before the project goes
		engine.Gui.SetStyleSheets(scope Guid[](game));
		Test.Assert(engine.Gui.Screens.PushDocument(GuiTestProject.Braced(menu, .. scope .())) != null);
		engine.Gui.ScreenRoot.ViewportSize = .(800.0f, 600.0f);
		engine.Frame();
		Test.Assert(!engine.Gui.Fonts.HasFamily("Brand SemiBold"), "no project font yet");

		engine.Gui.SetFonts(body, .());
		engine.Frame();
		let fonts = engine.Gui.Fonts;
		Test.Assert(fonts.HasFamily("Brand SemiBold"));
		let face = fonts.GetFont("Brand SemiBold", 24.0f);
		Test.Assert(face != null);
		Test.Assert(face.Font.PixelHeight == 24.0f);
		Test.Assert(face !== fonts.GetFont("Body", 24.0f));
		let choice = scope TextLayoutDetail.FaceChoice();
		TextLayoutDetail.ChooseFace(fonts, "Brand", 600, false, choice);
		Test.Assert(choice.Face == "Brand SemiBold");
		Test.Assert(!choice.SyntheticBold);
	}

	[Test]
	public static void TheProjectsFontsADefaultAndOthersEachAFamilyElseTheBuiltInFont()
	{
		// BORROWED by the GUI's service, so declared first: freed after the engine.
		let body = scope Font();
		MakeFontProduct(body, "Body");
		let title = scope Font();
		MakeFontProduct(title, "Title");
		let engine = scope GuiTestEngine();
		let builtIn = engine.Gui.Fonts;
		Test.Assert(builtIn != null);
		let others = scope Font[](title);

		engine.Gui.SetFonts(null, others);
		Test.Assert(engine.Gui.Fonts === builtIn, "others wait for a default");

		engine.Gui.SetFonts(body, others);
		let project = engine.Gui.Fonts;
		Test.Assert(project !== builtIn);
		Test.Assert(engine.Gui.GuiContext.FontService === project, "what text measures and draws with");
		Test.Assert(project.GetDefaultFontFamily(.. scope String()) == "Body");
		let bodyFont = project.GetFont("Body", 24.0f);
		let titleFont = project.GetFont("Title", 24.0f);
		Test.Assert(bodyFont != null);
		Test.Assert(titleFont != null);
		Test.Assert(titleFont !== bodyFont, "a label naming the title family gets the title face");

		engine.Gui.SetFonts(null, .());
		Test.Assert(engine.Gui.Fonts === builtIn);
		Test.Assert(engine.Gui.GuiContext.FontService === builtIn);
	}

	/// The fonts set again: the same ones keep the service; new ones restyle every label from the
	/// new service, the old one kept to the end (a label measured with it held its fonts, and a cook
	/// finishing mid-play sets the fonts again: freeing it at once left labels on freed fonts).
	[Test]
	public static void FontsSetAgainKeepTheirServiceOrRestyleEveryLabelFromTheNewOne()
	{
		// BORROWED by the GUI's services, so declared first: freed after the engine.
		let body = scope Font();
		MakeFontProduct(body, "Body");
		let heading = scope Font();
		MakeFontProduct(heading, "Heading");
		let engine = scope GuiTestEngine();
		engine.Gui.SetFonts(body, .());
		let first = engine.Gui.Fonts;
		let label = new Sedulous.GUI.Label();
		label.Text = "Lamp";
		engine.Gui.ScreenRoot.AddChild(label);
		label.ReleaseRef(); // the tree's keeps it
		engine.Gui.ScreenRoot.ViewportSize = .(800.0f, 600.0f);
		engine.Frame();
		Test.Assert(label.GetTextLayout().Font != null, "measured with the project's font");

		engine.Gui.SetFonts(body, .());
		Test.Assert(engine.Gui.Fonts === first, "the same fonts: the same service");

		engine.Gui.SetFonts(heading, .());
		Test.Assert(engine.Gui.Fonts !== first);
		engine.Frame(); // styled and measured again (ASan: no read of the first service's fonts)
		Test.Assert(label.GetTextLayout().Font != null);
		Test.Assert(engine.Gui.Fonts.GetDefaultFontFamily(.. scope String()) == "Heading", "the new service's");
	}

	/// A stand-in for a font's ResourceHold: counts the references the GUI keeps.
	private class CountedOwner : SharedObject
	{
	}

	/// The owners given with the fonts are held by the service made from them, still held once it
	/// is retired (labels may hold its fonts), and let go when the GUI goes.
	[Test]
	public static void TheFontServiceHoldsTheFontsOwnersWhileItLives()
	{
		let body = scope Font();
		MakeFontProduct(body, "Body");
		let heading = scope Font();
		MakeFontProduct(heading, "Heading");
		let first = new CountedOwner();
		let second = new CountedOwner();
		defer { first.Release(); second.Release(); }
		{
			let engine = scope GuiTestEngine();
			SharedObject[1] firstOwners = .(first);
			engine.Gui.SetFonts(body, .(), firstOwners);
			Test.Assert(first.RefCount == 2, "the service holds it");
			SharedObject[1] secondOwners = .(second);
			engine.Gui.SetFonts(heading, .(), secondOwners);
			Test.Assert(second.RefCount == 2);
			Test.Assert(first.RefCount == 2, "the retired service still holds it");
		}
		Test.Assert((first.RefCount == 1) && (second.RefCount == 1), "let go with the GUI");
	}

	/// A window drawn pre-rotated (a phone held landscape, its display presenting a quarter turn):
	/// the screen is placed in the window's space, where the pointer is, and drawn onto the target
	/// turned with the window, so it lands where the display shows it upright.
	[Test]
	public static void AScreenPlacedInTheWindowIsDrawnOntoAPreRotatedTargetTurnedWithIt()
	{
		let window = Float2(2400.0f, 1080.0f);
		// A plain draw becomes the whole window, turned: the target is the window's sides swapped.
		let plain = GuiSubsystem.PlaceScreen(.Zero, .Letterbox, .Any, window);
		Test.Assert(!plain.Fitted);
		let onTarget = GuiSubsystem.PlaceOnTarget(plain, window, .Quarter);
		Test.Assert(onTarget.Fitted);
		Test.Assert(onTarget.Turn == .Quarter);
		Test.Assert(Near(onTarget.Rect.Width, 1080.0f) && Near(onTarget.Rect.Height, 2400.0f));
		Test.Assert(Near(onTarget.DrawSize.X, 2400.0f) && Near(onTarget.DrawSize.Y, 1080.0f), "laid out as the window stands");
		// The root's top-left lands at the target's top-right, its x running down the target.
		Test.Assert(Near(onTarget.Transform.M[3][0], 1080.0f) && Near(onTarget.Transform.M[3][1], 0.0f));
		Test.Assert(Near(onTarget.Transform.M[0][0], 0.0f) && Near(onTarget.Transform.M[0][1], 1.0f));

		// A fitted screen inside a safe area keeps its place, turned with the window.
		let safe = Rectangle(100.0f, 0.0f, 2300.0f, 1080.0f);
		let fitted = GuiSubsystem.PlaceScreen(.(1920.0f, 1080.0f), .Letterbox, .Any, window, safe);
		let turned = GuiSubsystem.PlaceOnTarget(fitted, window, .ThreeQuarter);
		let expected = ContentFit.TurnRectangle(fitted.Rect, .ThreeQuarter, window);
		Test.Assert(Near(turned.Rect.X, expected.X) && Near(turned.Rect.Y, expected.Y));
		Test.Assert(Near(turned.Rect.Width, expected.Width) && Near(turned.Rect.Height, expected.Height));
		Test.Assert(Near(turned.DpiScale, fitted.DpiScale));

		// A landscape game turned for a window held upright, on a display turned the other way: the
		// turns cancel, and nothing is turned on the target.
		let upright = Float2(1080.0f, 2400.0f);
		let own = GuiSubsystem.PlaceScreen(.Zero, .Letterbox, .Landscape, upright);
		Test.Assert(own.Turn == .ThreeQuarter);
		Test.Assert(GuiSubsystem.PlaceOnTarget(own, upright, .Quarter).Turn == .None);

		// Nothing turned: the placement as it was.
		let same = GuiSubsystem.PlaceOnTarget(fitted, window, .None);
		Test.Assert(Near(same.Rect.X, fitted.Rect.X) && (same.Turn == fitted.Turn));
	}

	[Test]
	public static void TheScreenIsPlacedAsTheGamesImageIsFittedAtItsResolutionTurnedForItsOrientation()
	{
		// No resolution, any orientation: the plain draw.
		Test.Assert(!GuiSubsystem.PlaceScreen(.Zero, .Letterbox, .Any, .(1280.0f, 720.0f)).Fitted);

		// 320 by 180 fitted into 1280 by 800: letterboxed, laid out at 320 by 180 four times over.
		var place = GuiSubsystem.PlaceScreen(.(320.0f, 180.0f), .Letterbox, .Any, .(1280.0f, 800.0f));
		Test.Assert(place.Fitted);
		Test.Assert(Near(place.Rect.X, 0.0f));
		Test.Assert(Near(place.Rect.Y, 40.0f));
		Test.Assert(Near(place.Rect.Width, 1280.0f));
		Test.Assert(Near(place.Rect.Height, 720.0f));
		Test.Assert(Near(place.DrawSize.X, 1280.0f));
		Test.Assert(Near(place.DpiScale, 4.0f), "1280 / 4 = 320 laid out");

		// A landscape game on a portrait target: turned a quarter, laid out at its own shape.
		place = GuiSubsystem.PlaceScreen(.Zero, .Letterbox, .Landscape, .(720.0f, 1280.0f));
		Test.Assert(place.Fitted);
		Test.Assert(place.Turn != .None);
		Test.Assert(Near(place.DrawSize.X, 1280.0f), "the target's sides swapped");
		Test.Assert(Near(place.DrawSize.Y, 720.0f));
		Test.Assert(Near(place.Transform.M[0][0], 0.0f), "x runs down the target");

		// Inside a safe area (a phone's status bar over the top 62 pixels of 2400 by 1080), a 16:9
		// game is letterboxed into what is left, and a game with no resolution lays out at its size.
		let safe = Rectangle(0.0f, 62.0f, 2400.0f, 1018.0f);
		place = GuiSubsystem.PlaceScreen(.(1920.0f, 1080.0f), .Letterbox, .Any, .(2400.0f, 1080.0f), safe);
		Test.Assert(place.Fitted);
		Test.Assert(Near(place.Rect.Y, 62.0f));
		Test.Assert(Near(place.Rect.Height, 1018.0f));
		Test.Assert(Near(place.Rect.Width, 1018.0f * 16.0f / 9.0f));
		Test.Assert(Near(place.Rect.X, (2400.0f - 1018.0f * 16.0f / 9.0f) * 0.5f));
		place = GuiSubsystem.PlaceScreen(.Zero, .Letterbox, .Any, .(2400.0f, 1080.0f), safe);
		Test.Assert(place.Fitted);
		Test.Assert(Near(place.Rect.Y, 62.0f));
		Test.Assert(Near(place.DrawSize.X, 2400.0f));
		Test.Assert(Near(place.DrawSize.Y, 1018.0f));
		Test.Assert(Near(place.DpiScale, 1.0f));
		// A safe area that is the whole target changes nothing.
		Test.Assert(!GuiSubsystem.PlaceScreen(.Zero, .Letterbox, .Any, .(2400.0f, 1080.0f), .(0.0f, 0.0f, 2400.0f, 1080.0f)).Fitted);
	}

	[Test]
	public static void AtARenderResolutionTheScreenTierLaysOutAtItDrawsFittedAndTakesThePointerInRenderSpace()
	{
		let device = scope NullDevice();
		let engine = scope GuiTestEngine();
		engine.Gui.EnsureRenderReady(device, 2);
		Test.Assert(engine.Gui.IsRenderReady);
		engine.Gui.SetScreenResolution(400, 300, .Letterbox);
		Test.Assert(engine.Gui.HasScreenResolution);
		let menu = GuiTestEngine.MakeMenu("play");
		Test.Assert(engine.Gui.Screens.Push(menu) != null);
		menu.ReleaseRef(); // its screen holds it

		var view = ScreenOverlayView();
		view.Width = 800;
		view.Height = 600;
		view.TargetFormat = .RGBA8UnormSrgb;
		Test.Assert(device.CreateCommandPool(.Graphics) case .Ok(var pool));
		defer device.DestroyCommandPool(ref pool);
		Test.Assert(pool.CreateEncoder() case .Ok(var encoder));
		defer pool.DestroyEncoder(ref encoder);
		engine.Gui.PrepareOverlay(encoder, view);
		let root = engine.Gui.ScreenRoot;
		Test.Assert(Near(root.Size.X, 400.0f), "laid out at the game's resolution");
		Test.Assert(Near(root.Size.Y, 300.0f));
		Test.Assert(Near(root.DisplayScale, 2.0f), "drawn crisp at the target's");
		let pass = encoder.BeginRenderPass(.());
		Test.Assert(pass != null);
		let draws = device.Counters().Draws;
		engine.Gui.Render(pass, view);
		Test.Assert(device.Counters().Draws > draws);
		pass.End();

		// The pointer arrives in render space (the game's fitted source): the tier takes it to its
		// pixels, against the target it last drew into.
		engine.Devices.FakeMouse.X = 50.0f;
		engine.Devices.FakeMouse.Y = 30.0f;
		engine.Frame();
		Test.Assert(engine.Gui.ActiveInputRoot === root);
		Test.Assert(Near(root.EventDispatcher.MousePosition.X, 100.0f));
		Test.Assert(Near(root.EventDispatcher.MousePosition.Y, 60.0f));

		engine.Gui.SetScreenResolution(0, 0, .Letterbox); // back to the target's own size
		Test.Assert(!engine.Gui.HasScreenResolution);
		engine.Gui.PrepareOverlay(encoder, view);
		Test.Assert(Near(root.Size.X, 800.0f));
		Test.Assert(Near(root.DisplayScale, 1.0f));
	}

	/// A slow frame on a screen drawn at its own resolution: the press and release were over Play,
	/// and the pointer had moved off it by the frame's end. Each is mapped into the tier's pixels
	/// from where it happened, so the click lands on Play.
	[Test]
	public static void AtARenderResolutionAClickLandsOnTheButtonItWasMadeOverWhereverThePointerEndedTheFrame()
	{
		let device = scope NullDevice();
		let engine = scope GuiTestEngine();
		engine.Gui.EnsureRenderReady(device, 2);
		engine.Gui.SetScreenResolution(400, 300, .Letterbox);
		let menu = new UIWidget();
		let play = GuiTestEngine.MakeButton("play", .(20.0f, 20.0f));
		menu.AddChild(play);
		play.ReleaseRef(); // the menu holds it
		Test.Assert(engine.Gui.Screens.Push(menu) != null);
		menu.ReleaseRef(); // its screen holds it
		int clicks = 0;
		play.SetOnClick(new [&clicks] () => { clicks++; });

		var view = ScreenOverlayView();
		view.Width = 800;
		view.Height = 600;
		view.TargetFormat = .RGBA8UnormSrgb;
		Test.Assert(device.CreateCommandPool(.Graphics) case .Ok(var pool));
		defer device.DestroyCommandPool(ref pool);
		Test.Assert(pool.CreateEncoder() case .Ok(var encoder));
		defer pool.DestroyEncoder(ref encoder);
		engine.Gui.PrepareOverlay(encoder, view); // the tier is placed: twice its pixels on the target
		engine.Frame();

		let mouse = engine.Devices.FakeMouse;
		mouse.X = 350.0f; // where the frame ended: off Play
		mouse.Y = 250.0f;
		mouse.Written.Add(.(.Down, .Left, .(40.0f, 25.0f)));
		mouse.Written.Add(.(.Up, .Left, .(44.0f, 25.0f)));
		mouse.Written.Add(.(.Move, .Left, .(350.0f, 250.0f)));
		engine.Frame();
		Test.Assert(engine.Gui.ActiveInputRoot === engine.Gui.ScreenRoot);
		Test.Assert(clicks == 1);
		engine.Gui.SetScreenResolution(0, 0, .Letterbox);
	}

	/// With a screen reference the tier lays out as if at it, scaled by how many times it fits the
	/// target on its tighter axis, the rest of the longer axis widening the layout; a click in the
	/// window's pixels lands on what was written at the reference. Under a render resolution the
	/// reference scales against the render resolution instead.
	[Test]
	public static void AScreenReferenceScalesTheScreenTierWithTheWindowAndTheClickFollows()
	{
		let device = scope NullDevice();
		let engine = scope GuiTestEngine();
		engine.Gui.EnsureRenderReady(device, 2);
		engine.Gui.SetScreenReference(400, 300);
		let menu = new UIWidget();
		let play = GuiTestEngine.MakeButton("play", .(20.0f, 20.0f));
		menu.AddChild(play);
		play.ReleaseRef(); // the menu holds it
		Test.Assert(engine.Gui.Screens.Push(menu) != null);
		menu.ReleaseRef(); // its screen holds it
		int clicks = 0;
		play.SetOnClick(new [&clicks] () => { clicks++; });

		var view = ScreenOverlayView();
		view.Width = 800;
		view.Height = 600;
		view.TargetFormat = .RGBA8UnormSrgb;
		Test.Assert(device.CreateCommandPool(.Graphics) case .Ok(var pool));
		defer device.DestroyCommandPool(ref pool);
		Test.Assert(pool.CreateEncoder() case .Ok(var encoder));
		defer pool.DestroyEncoder(ref encoder);
		engine.Gui.PrepareOverlay(encoder, view);
		let root = engine.Gui.ScreenRoot;
		Test.Assert(Near(root.DisplayScale, 2.0f)); // twice the reference fits
		Test.Assert(Near(root.Size.X, 400.0f));
		Test.Assert(Near(root.Size.Y, 300.0f));

		// Play at (40, 25) as written is at (80, 50) in the window.
		engine.Frame();
		let mouse = engine.Devices.FakeMouse;
		mouse.X = 80.0f;
		mouse.Y = 50.0f;
		mouse.Written.Add(.(.Down, .Left, .(80.0f, 50.0f)));
		mouse.Written.Add(.(.Up, .Left, .(80.0f, 50.0f)));
		engine.Frame();
		Test.Assert(clicks == 1);

		// A wider window: the height decides, and the width left over widens the layout.
		view.Width = 1000;
		engine.Gui.PrepareOverlay(encoder, view);
		Test.Assert(Near(root.DisplayScale, 2.0f));
		Test.Assert(Near(root.Size.X, 500.0f));
		Test.Assert(Near(root.Size.Y, 300.0f));

		// Under a render resolution of 400 x 300 drawn twice over, a 200 x 150 reference fits it
		// twice: four target pixels to a unit.
		view.Width = 800;
		engine.Gui.SetScreenResolution(400, 300, .Letterbox);
		engine.Gui.SetScreenReference(200, 150);
		engine.Gui.PrepareOverlay(encoder, view);
		Test.Assert(Near(root.DisplayScale, 4.0f));
		Test.Assert(Near(root.Size.X, 200.0f));
		Test.Assert(Near(root.Size.Y, 150.0f));

		// None: the target's own pixels again.
		engine.Gui.SetScreenResolution(0, 0, .Letterbox);
		engine.Gui.SetScreenReference(0, 0);
		Test.Assert(engine.Gui.ScreenReference.X == 0.0f);
		engine.Gui.PrepareOverlay(encoder, view);
		Test.Assert(Near(root.DisplayScale, 1.0f));
		Test.Assert(Near(root.Size.X, 800.0f));
	}

	[Test]
	public static void WithRunScreensOnEachRunHasItsOwnScreenTierDrawnForItsTabAndGoneWithItsRun()
	{
		let device = scope NullDevice();
		let engine = scope GuiTestEngine();
		engine.Gui.EnsureRenderReady(device, 2);
		Test.Assert(engine.Gui.IsRenderReady);
		let runA = scope GuiTestRun();
		let runB = scope GuiTestRun();
		engine.Runs.Add(runA);
		engine.Runs.Add(runB);
		runA.Start();
		runB.Start();
		Test.Assert(engine.Gui.ScreensFor(runA) === engine.Gui.Screens, "off: one tier for every run");
		engine.Gui.RunScreens = true;
		let a = engine.Gui.ScreensFor(runA);
		let b = engine.Gui.ScreensFor(runB);
		Test.Assert(a != null);
		Test.Assert(a !== b);
		Test.Assert(a !== engine.Gui.Screens);
		Test.Assert(engine.Gui.ScreensFor(runA) === a, "made once");
		Test.Assert(engine.Gui.ScreensFor(null) === engine.Gui.Screens);
		Test.Assert(engine.Gui.RunScreenCount == 2);
		Test.Assert(a.Id == "screens", "what its scripts find under their root");

		// A's tab draws A's screens under the shared tier; a run's resolution is its own.
		let menu = GuiTestEngine.MakeMenu("play");
		Test.Assert(a.Push(menu) != null);
		menu.ReleaseRef(); // its screen holds it
		engine.Gui.SetScreenResolution(runA, 320, 180, .Letterbox);
		Test.Assert(!engine.Gui.HasScreenResolution, "the shared tier's untouched");
		var view = ScreenOverlayView();
		view.Width = 640;
		view.Height = 360;
		view.TargetFormat = .RGBA8UnormSrgb;
		Test.Assert(device.CreateCommandPool(.Graphics) case .Ok(var pool));
		defer device.DestroyCommandPool(ref pool);
		Test.Assert(pool.CreateEncoder() case .Ok(var encoder));
		defer pool.DestroyEncoder(ref encoder);
		engine.Gui.SetRenderRun(runA);
		engine.Gui.PrepareOverlay(encoder, view);
		Test.Assert(Near(engine.Gui.ScreenRootFor(runA).Size.X, 320.0f));
		let pass = encoder.BeginRenderPass(.());
		Test.Assert(pass != null);
		let draws = device.Counters().Draws;
		engine.Gui.Render(pass, view);
		Test.Assert(device.Counters().Draws > draws);
		pass.End();
		engine.Gui.SetRenderRun(null);

		// Its run's session ends (the tab's Stop): its tier goes, with no call to the GUI. A run gone
		// without a stop takes its tier too.
		runA.Stop();
		Test.Assert(engine.Gui.RunScreenCount == 1);
		runB.Dispose();
		Test.Assert(engine.Gui.RunScreenCount == 0);
		// A's next session starts with a new tier, which its stop ends in turn.
		runA.Start();
		Test.Assert(engine.Gui.ScreensFor(runA) != null);
		Test.Assert(engine.Gui.RunScreenCount == 1);
		runA.Stop();
		Test.Assert(engine.Gui.RunScreenCount == 0);
	}

	[Test]
	public static void AButtonOnAScreenAGamePushedTakesTheClickTheEmptyOverlayLayerOverItTakesNothing()
	{
		let engine = scope GuiTestEngine();
		engine.Gui.ScreenRoot.ViewportSize = .(800.0f, 600.0f);
		let menu = GuiTestEngine.MakeMenu("play");
		Test.Assert(engine.Gui.Screens.Push(menu) != null);
		menu.ReleaseRef(); // its screen holds it
		let play = menu.FindElement("play") as Button;
		Test.Assert(play != null);
		int clicks = 0;
		play.SetOnClick(new [&clicks] () => { clicks++; });
		Test.Assert(engine.Gui.OverlayLayer != null);
		Test.Assert(engine.Gui.OverlayCount == 0);
		engine.Frame();

		engine.Devices.FakeMouse.X = 50.0f;
		engine.Devices.FakeMouse.Y = 30.0f;
		engine.Frame();
		Test.Assert(engine.Gui.ActiveInputRoot === engine.Gui.ScreenRoot);
		Test.Assert(engine.Gui.ScreenRoot.EventDispatcher.NodeAt(.(50.0f, 30.0f)) === play);
		engine.Devices.FakeMouse.Down = true;
		engine.Frame();
		engine.Devices.FakeMouse.Down = false;
		engine.Frame();
		Test.Assert(clicks == 1);
	}

	/// The input pump holds the tier's root while it dispatches. A handler that ends a run (a "quit to
	/// menu" button) removed the run's tier, root and screens with it, under the pump: they wait now
	/// until the pump returns.
	[Test]
	public static void ARunEndedByAClickLosesItsScreensAfterTheInputPump()
	{
		let engine = scope GuiTestEngine();
		engine.Gui.ScreenRoot.ViewportSize = .(800.0f, 600.0f);
		let run = scope GuiTestRun();
		engine.Runs.Add(run);
		run.Start();
		engine.Gui.RunScreens = true;
		Test.Assert(engine.Gui.ScreensFor(run) != null);
		Test.Assert(engine.Gui.RunScreenCount == 1);

		let menu = GuiTestEngine.MakeMenu("quit");
		Test.Assert(engine.Gui.Screens.Push(menu) != null);
		menu.ReleaseRef(); // its screen holds it
		let quit = menu.FindElement("quit") as Button;
		Test.Assert(quit != null);
		int duringClick = -1;
		quit.SetOnClick(new [&duringClick, &engine, &run] () =>
			{
				run.Stop();
				duringClick = engine.Gui.RunScreenCount;
			});
		engine.Frame();
		engine.Devices.FakeMouse.X = 50.0f;
		engine.Devices.FakeMouse.Y = 30.0f;
		engine.Frame();
		engine.Devices.FakeMouse.Down = true;
		engine.Frame();
		engine.Devices.FakeMouse.Down = false;
		engine.Frame();
		Test.Assert(duringClick == 1, scope $"under the pump the run's tier stays ({duringClick})");
		Test.Assert(engine.Gui.RunScreenCount == 0, "and goes when the pump returns");
	}

	[Test]
	public static void ADocumentOnTheOverlayLayerShowsAboveEveryScreenModalUntilItIsTakenOff()
	{
		let engine = scope GuiTestEngine();
		engine.Gui.ScreenRoot.ViewportSize = .(800.0f, 600.0f);
		let level = engine.Scenes.CreateScene("level");
		let hud = engine.Gui.SceneRootFor(level);
		Test.Assert(hud != null);
		hud.ViewportSize = .(800.0f, 600.0f);
		let fire = GuiTestEngine.MakeButton("fire", .(20.0f, 20.0f));
		hud.AddChild(fire);
		fire.ReleaseRef(); // the scene's GUI holds it
		engine.Devices.FakeMouse.X = 50.0f;
		engine.Devices.FakeMouse.Y = 30.0f;
		engine.Frame();
		Test.Assert(engine.Gui.ActiveInputRoot === hud);

		let loading = GuiTestEngine.MakeDocument("<Panel id=\"loading\"/>");
		defer delete loading;
		let splash = engine.Gui.PushOverlay(loading);
		Test.Assert(splash != null);
		defer { if (splash != null) splash.ReleaseRef(); }
		Test.Assert(engine.Gui.OverlayCount == 1);
		Test.Assert(engine.Gui.OverlayLayer.FindElement("loading") != null);
		engine.Frame();
		Test.Assert(engine.Gui.ActiveInputRoot === engine.Gui.ScreenRoot, "modal while it shows");

		engine.Gui.RemoveOverlay(splash);
		Test.Assert(engine.Gui.OverlayCount == 0);
		engine.Frame();
		Test.Assert(engine.Gui.ActiveInputRoot === hud);

		// A passive overlay (a watermark: pointer-events none on its root) takes nothing.
		let badgeDocument = GuiTestEngine.MakeDocument("<Panel pointer-events=\"none\"><Label text=\"badge\"/></Panel>");
		defer delete badgeDocument;
		let badge = engine.Gui.PushOverlay(badgeDocument);
		Test.Assert(badge != null);
		defer { if (badge != null) badge.ReleaseRef(); }
		Test.Assert(!badge.HitTestVisible);
		engine.Frame();
		Test.Assert(engine.Gui.ActiveInputRoot === hud);
		engine.Gui.RemoveOverlay(badge);

		let empty = GuiTestEngine.MakeDocument("");
		defer delete empty;
		Test.Assert(engine.Gui.PushOverlay(empty) == null, "nothing to build");
		engine.Scenes.DestroyScene(level);
	}

	[Test]
	public static void AnEditorsPreviewBuildsInTheGuisContextASheetOverItAloneAndDrawsIntoTheEditorsTarget()
	{
		let device = scope NullDevice();
		let engine = scope GuiTestEngine();
		engine.Gui.EnsureRenderReady(device, 2);
		Test.Assert(engine.Gui.IsRenderReady);
		let found = scope List<GuiDiagnostic>();
		defer { ClearAndDeleteItems!(found); }
		Test.Assert(engine.Gui.CreatePreview("<NoSuchElement/>", "", found) == null, "nothing builds");
		Test.Assert(!found.IsEmpty);

		let preview = engine.Gui.CreatePreview("<Panel><Panel class=\"title\" id=\"t\"/></Panel>",
			".title { width: 66px; height: 4px; }");
		Test.Assert(preview != null);
		defer { if (preview != null) preview.ReleaseRef(); }
		Test.Assert(engine.Gui.ScreenRoot.ChildCount == 3, "not in a tier: the screen's guide, stack and overlays alone");

		var texture = device.CreateTexture(TextureDesc.RenderTarget(.RGBA8UnormSrgb, 320, 200)).Value;
		defer device.DestroyTexture(ref texture);
		var target = device.CreateTextureView(texture, .()).Value;
		defer device.DestroyTextureView(ref target);
		Test.Assert(device.CreateCommandPool(.Graphics) case .Ok(var pool));
		defer device.DestroyCommandPool(ref pool);
		Test.Assert(pool.CreateEncoder() case .Ok(var encoder));
		defer pool.DestroyEncoder(ref encoder);
		let passes = device.Counters().RenderPasses;
		engine.Gui.RenderPreview(preview, encoder, target, .RGBA8UnormSrgb, 320, 200, 0);
		Test.Assert(device.Counters().RenderPasses == passes + 1, "its own pass");
		Test.Assert(Near(preview.ViewportSize.X, 320.0f));
		let title = preview.FindElement("t");
		Test.Assert(title != null);
		Test.Assert(Near(title.Size.X, 66.0f), "the sheet styled it");
	}

	[Test]
	public static void APreviewDrawsWithAStencilAttachmentAsTheGamesOverlayDoesOnePerSizeItDrawsAt()
	{
		let device = scope NullDevice();
		let engine = scope GuiTestEngine();
		engine.Gui.EnsureRenderReady(device, 2);
		let preview = engine.Gui.CreatePreview(
			"<Panel width=\"200px\" height=\"100px\" overflow=\"hidden\" border-radius=\"20px\"><Panel width=\"300px\" height=\"150px\" background-color=\"#ff0000\"/></Panel>");
		Test.Assert(preview != null);
		defer { if (preview != null) preview.ReleaseRef(); }
		var texture = device.CreateTexture(TextureDesc.RenderTarget(.RGBA8UnormSrgb, 320, 200)).Value;
		defer device.DestroyTexture(ref texture);
		var target = device.CreateTextureView(texture, .()).Value;
		defer device.DestroyTextureView(ref target);
		Test.Assert(device.CreateCommandPool(.Graphics) case .Ok(var pool));
		defer device.DestroyCommandPool(ref pool);
		Test.Assert(pool.CreateEncoder() case .Ok(var encoder));
		defer pool.DestroyEncoder(ref encoder);
		let recorded = encoder as NullCommandEncoder;
		Test.Assert(recorded != null);

		engine.Gui.RenderPreview(preview, encoder, target, .RGBA8UnormSrgb, 320, 200, 0);
		let first = recorded.LastDepthStencilView;
		Test.Assert(first.IsValid, "a rounded clip is then a stencil clip, not a square scissor");

		engine.Gui.RenderPreview(preview, encoder, target, .RGBA8UnormSrgb, 320, 200, 1);
		Test.Assert(recorded.LastDepthStencilView == first, "the same size keeps its attachment");
		engine.Gui.RenderPreview(preview, encoder, target, .RGBA8UnormSrgb, 160, 100, 2);
		Test.Assert(recorded.LastDepthStencilView.IsValid);
		Test.Assert(recorded.LastDepthStencilView != first, "another size has its own");
	}

	/// The built-in font is the GUI's own, not a data file: with nothing in the data mount it still
	/// serves, so a project naming no default font draws text in an exported game.
	[Test]
	public static void TheBuiltInFontServesWithNothingInTheDataMount()
	{
		let engine = scope GuiTestEngine(true);
		Test.Assert(engine.Gui.Fonts != null);
		Test.Assert(engine.Gui.Fonts.GetDefaultFontFamily(.. scope String()) == "Roboto");
		Test.Assert(engine.Gui.Fonts.GetFont("Roboto", 24.0f) != null);
	}

	[Test]
	public static void AGamesTextDrawsInTheDefaultFamilyWithNoSheetNamingOneAndASheetStillChoosesItsOwn()
	{
		// The style applier gives text a font only where a family is declared: the GUI's own sheet
		// declares the default family on every tree's top elements (the editor showed text missing
		// from a document's preview before it did).
		let engine = scope GuiTestEngine();
		Test.Assert(engine.Gui.Fonts != null);
		let family = engine.Gui.Fonts.GetDefaultFontFamily(.. scope String());
		Test.Assert(!family.IsEmpty, "the built-in font loaded");
		let preview = engine.Gui.CreatePreview(
			"<Panel flex-direction=\"column\" align-items=\"center\" padding=\"24\"><Label id=\"title\" text=\"New document\"/><Button id=\"ok\" text=\"OK\"/></Panel>");
		Test.Assert(preview != null);
		defer { if (preview != null) preview.ReleaseRef(); }
		preview.ViewportSize = .(800.0f, 500.0f);
		engine.Gui.Styles.MediaContext = preview.MediaContext;
		engine.Gui.Styles.ApplyTree(preview);
		preview.UpdateLayout();
		let title = preview.FindElement("title");
		let ok = preview.FindElement("ok");
		Test.Assert(title != null);
		Test.Assert(ok != null);
		Test.Assert(title.Size.X > 0.0f, "its text measured");
		Test.Assert(title.Size.Y > 0.0f);
		Test.Assert(ok.Size.Y > 0.0f);
		Test.Assert((title as UINode).GetTextStyle().FontFamily == family);
	}

	/// A map with one action, Deliver, on `key`. The caller owns it.
	private static Sedulous.Input.InputMap MapWith(Sedulous.Shell.KeyCode key)
	{
		let map = new Sedulous.Input.InputMap();
		let set = new Sedulous.Input.ActionSet();
		set.Name.Set("Gameplay");
		let deliver = new Sedulous.Input.InputAction();
		deliver.Name.Set("Deliver");
		Sedulous.Input.Binding binding = .();
		binding.Source = .Key;
		binding.Code = (uint32)key;
		deliver.Bindings.Add(binding);
		set.Actions.Add(deliver);
		map.Sets.Add(set);
		return map;
	}

	[Test]
	public static void APromptNamesTheGamesBindingWithNoHostWiringAndFollowsARebindingAndTheRuntimeNamed()
	{
		let engine = scope GuiTestEngine();
		// The input subsystem's runtime by default.
		let e = MapWith(.E);
		defer delete e;
		engine.Input.SetMap(e);
		let prompt = new Sedulous.GUI.Prompt();
		defer prompt.ReleaseRef();
		prompt.ActionName = "Deliver";
		engine.Gui.ScreenRoot.AddChild(prompt);
		engine.Frame();
		engine.Gui.ScreenRoot.UpdateLayout();
		Test.Assert(engine.Gui.PromptRuntime === engine.Input.Runtime);
		Test.Assert(prompt.Text == "E", scope $"{prompt.Text}");

		// A rebinding (a map installed again) shows at the next frame.
		let f = MapWith(.F);
		defer delete f;
		engine.Input.SetMap(f);
		engine.Frame();
		engine.Gui.ScreenRoot.UpdateLayout();
		Test.Assert(prompt.Text == "F", scope $"{prompt.Text}");

		// The runtime the host names (an application run's) instead.
		let game = scope Sedulous.Input.ActionRuntime();
		let g = MapWith(.G);
		defer delete g;
		game.SetMap(g);
		engine.Gui.SetPromptRuntime(game);
		engine.Frame();
		engine.Gui.ScreenRoot.UpdateLayout();
		Test.Assert(prompt.Text == "G", scope $"{prompt.Text}");
		engine.Gui.SetPromptRuntime(null);
		engine.Frame();
	}

	/// The prompts follow the input subsystem's input kind, the one a script's `Input.Describe`
	/// reads: the GUI keeps no tracker of its own, and its shared tier's bridge, made before the
	/// input subsystem was found, reads it too.
	[Test]
	public static void APromptFollowsTheInputSubsystemsKindOfInputTheOneAScriptsDescribeReads()
	{
		let engine = scope GuiTestEngine();
		let map = MapWith(.E);
		defer delete map;
		Sedulous.Input.Binding pad = .();
		pad.Source = .GamepadButton;
		pad.Code = (uint32)Sedulous.Shell.GamepadButton.South;
		map.Sets[0].Actions[0].Bindings.Add(pad);
		engine.Input.SetMap(map);
		let prompt = new Sedulous.GUI.Prompt();
		defer prompt.ReleaseRef();
		prompt.ActionName = "Deliver";
		engine.Gui.ScreenRoot.AddChild(prompt);
		engine.Frame();
		engine.Gui.ScreenRoot.UpdateLayout();
		Test.Assert(prompt.Text == "E", scope $"{prompt.Text}"); // the pointer: the keyboard's control

		// A pad picked up, as the input subsystem tracks it.
		engine.Input.InputKinds.SetKind(.Pad);
		engine.Frame();
		engine.Gui.ScreenRoot.UpdateLayout();
		Test.Assert(prompt.Text == "Pad South", scope $"{prompt.Text}");
		engine.Input.InputKinds.SetKind(.Keyboard);
		engine.Frame();
		engine.Gui.ScreenRoot.UpdateLayout();
		Test.Assert(prompt.Text == "E", scope $"{prompt.Text}");
	}

	[Test]
	public static void TheDefaultLoadingScreenIsTheLogoOverABarAndLoadingOnTheOverlayLayerItsBarThePlayersToDrive()
	{
		const String cSvg = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 885 200\"><rect width=\"885\" height=\"200\"/></svg>";
		let screen = GuiLoadingScreen.Build(cSvg);
		Test.Assert(screen.Root != null);
		defer screen.Root.ReleaseRef();
		Test.Assert(screen.Progress != null);
		Test.Assert(screen.Root.ChildCount == 3, "the logo, the bar, the status");
		Test.Assert(screen.Root.GetChildAt(0) is Image);
		Test.Assert(screen.Root.GetChildAt(1) === screen.Progress);
		let status = screen.Root.GetChildAt(2) as Label;
		Test.Assert((status != null) && (status.Text == "Loading"));
		screen.Progress.Value = 0.5;
		Test.Assert(Math.Abs(screen.Progress.Value - 0.5) < 1e-6);

		// No logo it can read: the bar and the line alone.
		let bare = GuiLoadingScreen.Build("");
		defer bare.Root.ReleaseRef();
		Test.Assert(bare.Root.ChildCount == 2);
		let unreadable = GuiLoadingScreen.Build("not svg");
		defer unreadable.Root.ReleaseRef();
		Test.Assert(unreadable.Root.ChildCount == 2);

		let engine = scope GuiTestEngine();
		let before = engine.Gui.OverlayCount;
		engine.Gui.PushOverlay(screen.Root);
		Test.Assert(engine.Gui.OverlayCount == before + 1);
		engine.Gui.RemoveOverlay(screen.Root);
		Test.Assert(engine.Gui.OverlayCount == before);
	}

	[Test]
	public static void TheTouchGuideShowsTheGamesTouchControlsOnceAFingerHasTouchedTheScreen()
	{
		let engine = scope GuiTestEngine();
		engine.Devices.TouchPresent = true;
		engine.Gui.ScreenRoot.ViewportSize = .(800.0f, 600.0f);
		let map = scope Sedulous.Input.InputMap();
		let set = new Sedulous.Input.ActionSet();
		set.Name.Set("Gameplay");
		let move = new Sedulous.Input.InputAction();
		move.Name.Set("Move");
		move.Kind = .Axis2D;
		var stick = Sedulous.Input.Binding();
		stick.Source = .TouchStick;
		stick.RegionW = 0.5f;
		move.Bindings.Add(stick);
		set.Actions.Add(move);
		let jump = new Sedulous.Input.InputAction();
		jump.Name.Set("Jump");
		var zone = Sedulous.Input.Binding();
		zone.Source = .TouchButton;
		zone.RegionX = 0.5f;
		zone.RegionW = 0.5f;
		jump.Bindings.Add(zone);
		set.Actions.Add(jump);
		map.Sets.Add(set);
		engine.Input.SetMap(map);

		let guide = engine.Gui.TouchGuide;
		Test.Assert(guide != null);
		Test.Assert(guide.Parent === engine.Gui.ScreenRoot);
		Test.Assert(guide.Parent.GetChildAt(0) === guide, "beneath the screens and the overlays");
		Test.Assert(!guide.HitTestVisible);
		// No finger yet (a desktop player): nothing shown.
		engine.Frame();
		Test.Assert(guide.ControlCount == 0);
		Test.Assert(!guide.Visible);
		// A finger: both controls, and they stay after it lifts.
		engine.Devices.FakeTouch.Put(1, 600.0f, 300.0f);
		engine.Frame();
		Test.Assert(guide.ControlCount == 2);
		Test.Assert(guide.Visible);
		engine.Devices.FakeTouch.Points.Clear();
		engine.Frame();
		Test.Assert(guide.ControlCount == 2);
		// It covers the screen, and the Jump button's name is shown.
		Test.Assert(Math.Abs(guide.Size.X - 800.0f) < 0.5f);
		Test.Assert(Math.Abs(guide.Size.Y - 600.0f) < 0.5f);
		bool shown = false;
		for (int i < guide.ChildCount)
		{
			if (let label = guide.GetChildAt(i) as Label)
			{
				if (label.Text == "Jump")
					shown = label.Visible;
			}
		}
		Test.Assert(shown);
	}

	[Test]
	public static void TheTouchGuideShowsAfterATapThatLandsAndLiftsWithinOneFrame()
	{
		let engine = scope GuiTestEngine();
		engine.Devices.TouchPresent = true;
		engine.Gui.ScreenRoot.ViewportSize = .(800.0f, 600.0f);
		let map = scope Sedulous.Input.InputMap();
		let set = new Sedulous.Input.ActionSet();
		set.Name.Set("Gameplay");
		let jump = new Sedulous.Input.InputAction();
		jump.Name.Set("Jump");
		var zone = Sedulous.Input.Binding();
		zone.Source = .TouchButton;
		zone.RegionW = 1.0f;
		jump.Bindings.Add(zone);
		set.Actions.Add(jump);
		map.Sets.Add(set);
		engine.Input.SetMap(map);

		let guide = engine.Gui.TouchGuide;
		Test.Assert(guide != null);
		engine.Frame();
		Test.Assert(guide.ControlCount == 0);
		// A slow frame: the finger's down and up both arrive in it, so no finger is down when the
		// GUI looks, and the touch shows only in the frame's events.
		Sedulous.Shell.InputEvent down = .();
		down.Kind = .TouchDown;
		down.TouchId = 1;
		down.X = 0.5f;
		down.Y = 0.5f;
		engine.Devices.Queue.Add(down);
		var up = down;
		up.Kind = .TouchUp;
		engine.Devices.Queue.Add(up);
		engine.Frame();
		Test.Assert(guide.ControlCount == 1);
		Test.Assert(guide.Visible);
	}

	[Test]
	public static void TheGuiSaysItWantsTextInputWhileATextFieldInputReachesHasTheFocus()
	{
		let engine = scope GuiTestEngine();
		engine.Gui.ScreenRoot.ViewportSize = .(800.0f, 600.0f);
		let form = new UIWidget();
		let name = new TextField();
		name.Size = .(200.0f, 30.0f);
		form.AddChild(name);
		name.ReleaseRef(); // the form holds it
		Test.Assert(engine.Gui.Screens.Push(form) != null, "a pushed screen focuses its first field");
		form.ReleaseRef(); // its screen holds it
		engine.Frame();
		Test.Assert(engine.Gui.WantsTextInput, "the editor's Game tab starts the window's text input on it");
		engine.Gui.ScreenRoot.EventDispatcher.FocusNode = null;
		engine.Frame();
		Test.Assert(!engine.Gui.WantsTextInput);
		engine.Gui.ScreenRoot.EventDispatcher.FocusNode = name;
		engine.Frame();
		Test.Assert(engine.Gui.WantsTextInput);
	}
}
