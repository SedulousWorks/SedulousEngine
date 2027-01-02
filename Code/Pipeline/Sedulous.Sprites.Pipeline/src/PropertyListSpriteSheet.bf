using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Json;
using Sedulous.Sprites;
using Sedulous.Xml;

namespace Sedulous.Sprites.Pipeline;

/// An XML property list read into JSON values: a dict an object (its keys in the document's
/// order), an array an array, a string a string, an integer or a real a number, true and false a
/// bool. A date reads as its text and data as its base64 text, which no reader here needs decoded.
/// The binary property list is not read: the files this serves (sprite sheets) are XML.
static class PropertyList
{
	/// The list's value, the caller's to delete; null for text that is not XML or not a property
	/// list.
	public static JsonValue Read(StringView text)
	{
		let document = scope XmlDocument();
		if (document.Parse(text) != .Ok)
			return null;
		let root = document.RootElement;
		if ((root == null) || (root.TagName != "plist"))
			return null;
		let value = root.FirstChildElement;
		return (value != null) ? ReadValue(value) : null;
	}

	private static JsonValue ReadValue(XmlElement element)
	{
		let tag = element.TagName;
		if (tag == "dict")
			return ReadDict(element);
		if (tag == "array")
		{
			let array = JsonValue.MakeArray();
			for (var item = element.FirstChildElement; item != null; item = item.NextSiblingElement)
			{
				let read = ReadValue(item);
				if (read == null)
				{
					delete array;
					return null;
				}
				array.Add(read);
			}
			return array;
		}
		if ((tag == "string") || (tag == "date") || (tag == "data"))
			return JsonValue.MakeString(element.GetTextContent(.. scope .()));
		if ((tag == "integer") || (tag == "real"))
		{
			if (double.Parse(element.GetTextContent(.. scope .())) case .Ok(let number))
				return JsonValue.MakeNumber(number);
			return null;
		}
		if ((tag == "true") || (tag == "false"))
			return JsonValue.MakeBool(tag == "true");
		return null;
	}

	/// Keys and values alternate; a key without its value is malformed.
	private static JsonValue ReadDict(XmlElement element)
	{
		let dict = JsonValue.MakeObject();
		var key = element.FirstChildElement;
		while (key != null)
		{
			let value = key.NextSiblingElement;
			let read = ((key.TagName == "key") && (value != null)) ? ReadValue(value) : null;
			if (read == null)
			{
				delete dict;
				return null;
			}
			dict.Set(key.GetTextContent(.. scope .()), read);
			key = value.NextSiblingElement;
		}
		return dict;
	}
}

/// A sprite sheet as a property list describes it: the texture file it names, the sheet's size,
/// and its frames ordered by name, in the frame layouts 0 to 3 sprite sheet tools write. A foreign
/// format, read only by the importer; an atlas asset stores the frames as its own.
class PropertyListSpriteSheet
{
	/// As the list names it, relative to the list's folder; empty when none.
	public String TextureFileName = new .() ~ delete _;
	/// Nought when the list does not say.
	public int32 Width;
	public int32 Height;
	public List<SpriteFrame> Frames = new .() ~ DeleteContainerAndItems!(_);

	/// Whether `text` is a sprite sheet's property list: a dictionary with a frames dictionary,
	/// which a particle system's list does not have.
	public static bool IsSpriteSheet(StringView text)
	{
		let root = PropertyList.Read(text);
		defer delete root;
		if ((root == null) || !root.IsObject)
			return false;
		let frames = root.Get("frames");
		return (frames != null) && frames.IsObject;
	}

	/// Reads a sheet's property list into this sheet, in any of the four frame layouts (format
	/// nought to three). InvalidArgument for text that is not a sprite sheet, a frame without its
	/// rectangle, or a frame whose name is empty or holds a line break (an asset stores a frame a
	/// line), and NotSupported for a layout it does not know.
	public Result<void, ErrorCode> Read(StringView text)
	{
		let root = PropertyList.Read(text);
		defer delete root;
		let frames = ((root != null) && root.IsObject) ? root.Get("frames") : null;
		if ((frames == null) || !frames.IsObject)
			return .Err(.InvalidArgument);

		int32 format = 0;
		TextureFileName.Clear();
		Width = 0;
		Height = 0;
		ClearAndDeleteItems!(Frames);
		let metadata = root.Get("metadata");
		if ((metadata != null) && metadata.IsObject)
		{
			format = (int32)Number(metadata, "format", 0.0);
			let real = metadata.Get("realTextureFileName");
			let named = metadata.Get("textureFileName");
			if ((real != null) && real.IsString)
				TextureFileName.Set(real.AsString());
			else if (named != null)
				TextureFileName.Set(named.AsString());
			if (Pair(metadata, "size", let width, let height))
			{
				Width = (int32)width;
				Height = (int32)height;
			}
		}
		if ((format < 0) || (format > 3))
			return .Err(.NotSupported);

		let names = scope List<StringView>();
		for (let name in frames.Keys)
			names.Add(name);
		names.Sort(scope (a, b) => StringView.Compare(a, b, false));
		for (let name in names)
		{
			// An asset stores a frame a line, its name last: a name must be there and hold no break.
			if (name.IsEmpty || name.Contains('\n') || name.Contains('\r'))
			{
				ClearAndDeleteItems!(Frames);
				return .Err(.InvalidArgument);
			}
			let entry = frames.Get(name);
			let frame = new SpriteFrame();
			frame.Name.Set(name);
			if ((entry == null) || !entry.IsObject || !ReadFrame(entry, format, frame))
			{
				delete frame;
				ClearAndDeleteItems!(Frames);
				return .Err(.InvalidArgument);
			}
			Frames.Add(frame);
		}
		return .Ok;
	}

	/// The numbers of "{a,b}" or "{{a,b},{c,d}}", braces and spaces stepped over; false unless
	/// there are exactly `outNumbers.Length`.
	private static bool ParseNumbers(StringView text, Span<float> outNumbers)
	{
		int found = 0;
		int start = 0;
		for (int i = 0; i <= text.Length; i++)
		{
			let c = (i == text.Length) ? ',' : text[i];
			if ((c != ',') && (c != '{') && (c != '}'))
				continue;
			var part = StringView(text, start, i - start);
			part.Trim();
			start = i + 1;
			if (part.IsEmpty)
				continue;
			if (found == outNumbers.Length)
				return false;
			switch (double.Parse(part))
			{
			case .Ok(let number):
				outNumbers[found++] = (float)number;
			case .Err:
				return false;
			}
		}
		return found == outNumbers.Length;
	}

	private static bool Pair(JsonValue entry, StringView key, out float a, out float b)
	{
		a = 0.0f;
		b = 0.0f;
		let value = entry.Get(key);
		float[2] numbers = .();
		if ((value == null) || !value.IsString || !ParseNumbers(value.AsString(), .(&numbers[0], 2)))
			return false;
		a = numbers[0];
		b = numbers[1];
		return true;
	}

	private static double Number(JsonValue entry, StringView key, double fallback)
	{
		let value = entry.Get(key);
		if (value == null)
			return fallback;
		if (value.IsNumber)
			return value.AsNumber();
		if (value.IsString)
		{
			if (double.Parse(value.AsString()) case .Ok(let parsed))
				return parsed;
		}
		return fallback;
	}

	private static bool ReadFrame(JsonValue entry, int32 format, SpriteFrame frame)
	{
		if (format == 0)
		{
			frame.X = (int32)Number(entry, "x", 0.0);
			frame.Y = (int32)Number(entry, "y", 0.0);
			frame.Width = (int32)Number(entry, "width", 0.0);
			frame.Height = (int32)Number(entry, "height", 0.0);
			frame.Offset = .((float)Number(entry, "offsetX", 0.0), (float)Number(entry, "offsetY", 0.0));
			frame.SourceWidth = (int32)Number(entry, "originalWidth", frame.Width);
			frame.SourceHeight = (int32)Number(entry, "originalHeight", frame.Height);
			return (frame.Width > 0) && (frame.Height > 0);
		}

		// One and two name the rectangle "frame", three "textureRect"; three's offset, source size
		// and turn have their own names too. Only two and three can turn a frame.
		let three = format == 3;
		let rect = entry.Get(three ? "textureRect" : "frame");
		float[4] numbers = .();
		if ((rect == null) || !rect.IsString || !ParseNumbers(rect.AsString(), .(&numbers[0], 4)))
			return false;
		frame.X = (int32)numbers[0];
		frame.Y = (int32)numbers[1];
		frame.Width = (int32)numbers[2];
		frame.Height = (int32)numbers[3];
		frame.SourceWidth = frame.Width;
		frame.SourceHeight = frame.Height;
		if (Pair(entry, three ? "spriteOffset" : "offset", let offsetX, let offsetY))
			frame.Offset = .(offsetX, offsetY);
		if (Pair(entry, three ? "spriteSourceSize" : "sourceSize", let sourceWidth, let sourceHeight))
		{
			frame.SourceWidth = (int32)sourceWidth;
			frame.SourceHeight = (int32)sourceHeight;
		}
		let rotated = entry.Get(three ? "textureRotated" : "rotated");
		if ((format >= 2) && (rotated != null) && rotated.IsBool)
			frame.Rotated = rotated.AsBool();
		return (frame.Width > 0) && (frame.Height > 0);
	}
}
