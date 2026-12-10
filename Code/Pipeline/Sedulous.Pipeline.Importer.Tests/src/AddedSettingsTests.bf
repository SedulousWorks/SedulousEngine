using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Core.Serialization;
using Sedulous.Pipeline.Importer;
using Sedulous.Xml;
using Sedulous.Xml.Serialization;

namespace Sedulous.Pipeline.Importer.Tests;

/// Settings added beside an importer's own (a plugin's part of an import), and the kinds of part
/// registered beside the built-in ones.
class AddedSettingsTests
{
	[Reflect(.NonStaticFields | .DefaultConstructor)]
	class TestImportOptions : ImportOptions
	{
		[DisplayName("Alpha")]
		public bool Alpha = false;
		[DisplayName("Beta")]
		public float Beta = 1.0f;
	}

	[Reflect(.NonStaticFields | .DefaultConstructor)]
	class TestAddedSettings : RefCounted
	{
		[DisplayName("Gamma ray")]
		public bool Gamma = false;
	}

	[Test]
	public static void SettingsAddedBesideTheImportersAreFoundWrittenAndCopiedWithThem()
	{
		let options = scope TestImportOptions();
		Test.Assert(options.GetSettings(.. scope .()).Count == 2);
		let added = new TestAddedSettings();
		defer added.ReleaseRef();
		options.AddSettings("test.added", added);
		Test.Assert(options.Added("test.added") === added);
		Test.Assert(options.Added("test.other") == null);

		// One list, the importer's first, each found by its label or its name, owner and all.
		let settings = options.GetSettings(.. scope .());
		Test.Assert(settings.Count == 3);
		Test.Assert(settings[2].Owner === added);
		Test.Assert(options.FindSetting("gamma RAY", let gamma));
		Test.Assert(gamma.Owner === added);
		Test.Assert(options.FindSettingNamed("Gamma", let named) && (named.Owner === added) && (named.Name == "Gamma"));
		let flag = options.FindBoolSetting("Gamma");
		Test.Assert(flag == &added.Gamma);
		*flag = true;
		options.Alpha = true;

		// As text with the importer's, and read back into fresh options that have the same added.
		let text = options.SettingsText(.. scope .());
		Test.Assert(text.Contains("Alpha=true\n"), text);
		Test.Assert(text.Contains("Gamma=true\n"), text);
		let read = scope TestImportOptions();
		let readAdded = new TestAddedSettings();
		defer readAdded.ReleaseRef();
		read.AddSettings("test.added", readAdded);
		read.ReadSettingsText(text);
		Test.Assert(read.Alpha);
		Test.Assert(readAdded.Gamma);

		// Options without the added settings keep their line and write it back as it was.
		let without = scope TestImportOptions();
		without.ReadSettingsText(text);
		Test.Assert(without.Alpha);
		Test.Assert(!without.FindSetting("Gamma ray", ?));
		Test.Assert(without.SettingsText(.. scope .()).Contains("Gamma=true\n"));

		// Copied along with the importer's.
		let copy = scope TestImportOptions();
		let copyAdded = new TestAddedSettings();
		defer copyAdded.ReleaseRef();
		copy.AddSettings("test.added", copyAdded);
		Test.Assert(copy.CopySettingsFrom(options));
		Test.Assert(copy.Alpha);
		Test.Assert(copyAdded.Gamma);

		// Added again under the same id: replaced, not listed twice.
		let again = new TestAddedSettings();
		defer again.ReleaseRef();
		copy.AddSettings("test.added", again);
		Test.Assert(copy.Added("test.added") === again);
		Test.Assert(copy.GetSettings(.. scope .()).Count == 3);
	}

	private static void WritePlan(ImportPlan plan, String outText)
	{
		let writer = scope XmlSerializer();
		((ISerializable)plan).Serialize(writer);
		writer.GetOutput(outText);
	}

	private static void ReadPlan(String text, ImportPlan outPlan)
	{
		let document = scope XmlDocument();
		Test.Assert(document.Parse(text) == .Ok, text);
		let reader = scope XmlSerializer(document);
		((ISerializable)outPlan).Serialize(reader);
		Test.Assert(reader.IsOk);
	}

	[Test]
	public static void ARegisteredKindHasItsLabelKeepsItsValueAndAStoredPlanNamesItById()
	{
		let kind = ImportResourceKinds.Register("test.kind", "Widgets", "Widget");
		Test.Assert((uint8)kind >= (uint8)ImportResourceKind.FirstRegistered);
		Test.Assert(kind.Label == "Widgets");
		Test.Assert(kind.ItemName == "Widget");
		Test.Assert(ImportResourceKinds.Register("test.kind", "Widgets", "Widget") == kind, "once");
		Test.Assert(ImportResourceKinds.InOrder(.. scope .()).Contains(kind));

		let plan = scope ImportPlan();
		plan.Add(new ImportPlanEntry(.Mesh, "Crate", "Crate"));
		let lid = new ImportPlanEntry(kind, "Crate.widget", "Lid");
		lid.Enabled = false;
		plan.Add(lid);
		let text = WritePlan(plan, .. scope .());

		let back = ReadPlan(text, .. scope .());
		Test.Assert(back.Entries.Count == 2);
		Test.Assert(back.Entries[1].Kind == kind);
		Test.Assert(back.Entries[1].TargetName == "Lid");
		Test.Assert(!back.Entries[1].Enabled);

		// Unregistered (its plugin gone): no label, not listed, and a stored plan leaves its entries out.
		Test.Assert(ImportResourceKinds.Unregister("test.kind"));
		Test.Assert(ImportResourceKinds.Info(kind) == null);
		Test.Assert(!ImportResourceKinds.InOrder(.. scope .()).Contains(kind));
		let without = ReadPlan(text, .. scope .());
		Test.Assert(without.Entries.Count == 1);
		Test.Assert(without.Entries[0].Kind == .Mesh);
		// Registered again: the same value.
		Test.Assert(ImportResourceKinds.Register("test.kind", "Widgets", "Widget") == kind);
		ImportResourceKinds.Unregister("test.kind");
	}

	/// Kind 5 was a model's collision shapes before they were a registered kind: a stored plan's 5
	/// reads as the kind registered under their id, and is left out while none is.
	[Test]
	public static void AStoredPlansFormerCollisionKindReadsAsTheKindRegisteredForIt()
	{
		let plan = scope ImportPlan();
		let old = new ImportPlanEntry((ImportResourceKind)5, "Crate.collision", "Crate.collision");
		old.Enabled = false;
		plan.Add(old);
		let text = WritePlan(plan, .. scope .());

		let without = ReadPlan(text, .. scope .());
		Test.Assert(without.Entries.IsEmpty, "nothing registered for it");

		let kind = ImportResourceKinds.Register(ImportResourceKinds.cFormerCollisionKindId, "Collision", "Collision shape");
		defer ImportResourceKinds.Unregister(ImportResourceKinds.cFormerCollisionKindId);
		let back = ReadPlan(text, .. scope .());
		Test.Assert(back.Entries.Count == 1);
		Test.Assert(back.Entries[0].Kind == kind);
		Test.Assert(!back.Entries[0].Enabled);
	}
}
