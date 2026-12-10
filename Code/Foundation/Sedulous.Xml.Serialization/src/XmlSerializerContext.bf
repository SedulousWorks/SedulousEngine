using System;
using System.Collections;
using Sedulous.Core.IO;
using Sedulous.Core.Serialization;
using Sedulous.Xml;

namespace Sedulous.Xml.Serialization;

/// Holds an XML serializer and the document it works on.
///
/// A text backend cannot write straight through: it builds a document and only then knows
/// what the bytes are. This is what keeps that document alive for as long as the
/// serializer refers to it, and writes it out at the end.
class XmlSerializerContext : SerializerContext
{
	/// Only set for a read: the parsed source. A write builds its own inside the
	/// serializer.
	private XmlDocument mDocument ~ delete _;
	private XmlSerializer mSerializer ~ delete _;

	/// The first read of a document read for its leading elements: enough for an envelope's
	/// header, which sits in its first lines.
	public const int cLeadingRead = 4096;

	/// A read with a `rootElementLimit` reads the stream a piece at a time until the root's first
	/// that many elements parse, so the rest of a large file is neither read nor parsed; nought
	/// reads it whole.
	public this(IStream stream, SerializeMode mode, uint32 rootElementLimit = 0)
	{
		if (mode == .Write)
		{
			mSerializer = new XmlSerializer();
			return;
		}

		mDocument = new XmlDocument();

		var settings = XmlParseSettings.Default;
		settings.RootElementLimit = rootElementLimit;
		let size = stream.Size();
		let total = (size > 0) ? (int)size : 0;
		let text = scope String();
		bool whole = size >= 0;
		var parsed = XmlResult.UnexpectedEndOfFile;
		int want = (rootElementLimit == 0) ? total : Math.Min(total, cLeadingRead);
		while (whole)
		{
			let have = text.Length;
			if (want > have)
			{
				let raw = text.PrepareBuffer(want - have);
				let read = stream.Read(.((uint8*)raw, want - have));
				// A short read leaves the string sized for what was asked rather than what
				// arrived, so the tail would be uninitialised.
				if (read < (want - have))
				{
					text.Length = have + Math.Max(read, 0);
					whole = false;
					break;
				}
			}
			parsed = mDocument.Parse(text, settings);
			// A piece that parses short of the limit may still have more after it (another root,
			// say) for the whole read to check.
			if ((want >= total) || ((parsed == .Ok) && mDocument.StoppedAtLimit))
				break;
			want = Math.Min(total, want * 4);
		}
		if (!whole)
			parsed = .UnexpectedEndOfFile;

		// Built after the parse: the serializer starts its read at the document's root.
		mSerializer = new XmlSerializer(mDocument);

		// A document that is not what its file held fails the read, saying why, so a loader
		// never takes a damaged file for an empty one and saves its defaults over it.
		if (!whole)
			mSerializer.FailDocument("the file could not be read whole");
		else if (parsed != .Ok)
			mSerializer.FailDocument(scope $"the file is not well-formed XML ({parsed.Describe})");
	}

	public override Serializer Serializer => mSerializer;

	public override void Flush(IStream output)
	{
		if (mSerializer.Mode != .Write)
			return;

		let text = scope String();
		mSerializer.GetOutput(text);
		if (!text.IsEmpty)
			output.Write(.((uint8*)text.Ptr, text.Length));
	}
}
