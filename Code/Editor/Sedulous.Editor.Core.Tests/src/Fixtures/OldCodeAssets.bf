using System;
using Sedulous.Core.IO;
using Sedulous.Editor.Project;

namespace Sedulous.Editor.Core.Tests;

/// A project made when code was assets kept an envelope per script, script project and native
/// class. The types that wrote them are gone, so a test writes one as they wrote it, as text, into
/// the project's Content/ before the project opens (its content database finds it then; its type
/// is unknown to this build, which only the migration reads past).
static class OldCodeAssets
{
	/// Writes an old code asset's envelope under `projectDir`/Content, with the id `id`, in the
	/// group `group` ("Scripts"; empty: the root), named `name`, of the stored type `typeName`
	/// (EditorProject.cOldScriptType, cOldAssemblyType or cOldNativeType), naming its file
	/// `fileName` as a path in the sources ("Code/Scripts/Coin.as"), its `language`, and
	/// `className`: the class a script file cooked from its project's assembly, or a native class's
	/// name.
	public static void Write(StringView projectDir, Guid id, StringView group, StringView name, StringView typeName,
		StringView fileName, StringView language, StringView className = "")
	{
		let fields = scope String();
		fields.AppendF("\t\t\t<string name=\"fileName\">{}</string>\n", fileName);
		if (!language.IsEmpty)
			fields.AppendF("\t\t\t<string name=\"language\">{}</string>\n", language);
		if (!className.IsEmpty)
		{
			let key = (typeName == EditorProject.cOldNativeType) ? "className" : "assemblyClass";
			fields.AppendF("\t\t\t<string name=\"{}\">{}</string>\n", key, className);
		}
		let text = scope String();
		text.AppendF("""
			<root>
				<string name="guid">{}</string>
				<string name="typeName">{}</string>
				<string name="source">{}</string>
				<array name="dataVersions" count="1">
					<u64 name="type">1</u64>
					<u32 name="version">0</u32>
				</array>
				<object name="payload">
					<object>

			""", id, typeName, fileName);
		text.Append(fields);
		text.Append("\t\t</object>\n\t</object>\n</root>\n");
		let content = PathJoin(projectDir, "Content", .. scope .());
		let folder = group.IsEmpty ? scope String(content) : PathJoin(content, group, .. scope .());
		Test.Assert(CreateDirectory(folder));
		let file = PathJoin(folder, scope $"{name}.xasset", .. scope .());
		Test.Assert(WriteFile(file, .((uint8*)text.Ptr, text.Length)) case .Ok);
	}
}
