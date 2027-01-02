using System;
using System.Collections;
using Sedulous.Content;
using Sedulous.Core;
using Sedulous.Json;
using Sedulous.Mcp;
using Sedulous.Pipeline.Core;
using Sedulous.Sprites;
using Sedulous.Sprites.Pipeline;
using Sedulous.VFS;

namespace Sedulous.Editor.Mcp;

/// sprite_atlas_read / sprite_atlas_edit: a sprite atlas for an agent. The read gives the atlas's
/// texture, scale and sheet size, its frames, and its clips. The edit adds, replaces and removes
/// clips and sets the scale, then writes the atlas once; a clip naming a frame the sheet does not
/// have refuses the call and nothing is written.
static class SpriteAtlasTools
{
	/// How many tools Register registers (part of EngineTools.cEngineToolCount).
	public const int cToolCount = 2;

	public static void Register(McpServer server, ProjectSession session)
	{
		let readSchema = scope SchemaBuilder();
		readSchema.Str("guid", "the atlas's guid (asset_list: type SpriteAtlasAsset)", true);
		readSchema.Str("framePrefix", "only the frames whose names start with this");
		server.RegisterTool("sprite_atlas_read",
			"A sprite atlas (a sprite sheet, such as one imported from a property list .plist): its texture, its pixels per unit, the sheet's size (sheetWidth, sheetHeight; 0 when not known), its frames (name, rectangle on the sheet, untrimmed size, trim offset, rotated), and its clips (name, frames in order, secondsPerFrame, loop, duration, events at a frame). `framePrefix` lists only the frames starting with it.",
			readSchema.Build(), .ReadOnly,
			new (arguments, outResult, outError) =>
			{
				let opened = scope Opened();
				if (!Open(session, arguments, opened, outError))
					return false;
				AtlasJson(opened.Target, opened.Atlas, opened.Frames, McpTools.ArgString(arguments, "framePrefix", .. scope .()), outResult);
				return true;
			});

		let editSchema = scope SchemaBuilder();
		editSchema.Str("guid", "the atlas's guid", true);
		editSchema.Arr("clips", "object", "clips to add, or to replace by name");
		editSchema.Arr("removeClips", "string", "names of clips to remove");
		editSchema.Number("pixelsPerUnit", "how many sheet pixels make one world unit");
		server.RegisterTool("sprite_atlas_edit",
			"Edit a sprite atlas's clips and scale, written once; a refused clip refuses the call and nothing is written. `clips` is a list of {name, frames? (frame names in order) or framePrefix? (every frame starting with it, ordered by the number its name ends in), secondsPerFrame? (default 0.1), loop? (default true), events? ([{frame (the clip's frame from 0), name}])}; a clip of an existing name replaces it. `removeClips` names clips to remove. `pixelsPerUnit` sets the scale. A sprite draws a frame by its SpriteComponent's atlas and frame; a SpriteAnimatorComponent plays a clip by name (clip, or its manager's Play), raising spriteEvent at its events and spriteFinished when a clip played once ends. Returns the atlas as sprite_atlas_read gives it, without its frames. asset_cook before a game plays it.",
			editSchema.Build(), .Overwrites,
			new (arguments, outResult, outError) =>
			{
				let opened = scope Opened();
				if (!Open(session, arguments, opened, outError))
					return false;
				let reason = scope String();
				if (!Apply(opened.Atlas, opened.Frames, arguments, reason))
				{
					outError.AppendF("{}. Nothing was written.", reason);
					return false;
				}
				if (opened.Target.WriteObject(opened.Atlas) case .Err)
				{
					outError.AppendF("could not write '{}'", opened.Target.Name);
					return false;
				}
				if (session.OnAssetWritten != null)
					session.OnAssetWritten(opened.Target.Id);
				AtlasJson(opened.Target, opened.Atlas, null, "", outResult);
				return true;
			});
	}

	/// The atlas `guid` names, read, and its frames. An atlas saved before atlases held their frames
	/// takes them from its file here, so an edit writes them with it.
	private class Opened
	{
		public Instance Target;
		public SpriteAtlasAsset Atlas ~ delete _;
		public List<SpriteFrame> Frames => Atlas.Frames.Items;
	}

	private static bool Open(ProjectSession session, JsonValue arguments, Opened outOpened, String outError)
	{
		if (!session.IsOpen)
		{
			outError.Append(McpTools.cNoProject);
			return false;
		}
		if (!McpTools.ParseGuid(McpTools.ArgString(arguments, "guid", .. scope .()), outError, let id))
			return false;
		let instance = session.Project.SourceDb.GetInstance(id);
		if (instance == null)
		{
			outError.AppendF("no asset with guid {} in the open project", id);
			return false;
		}
		outOpened.Target = instance;
		let object = instance.ReadObject();
		outOpened.Atlas = object as SpriteAtlasAsset;
		if (outOpened.Atlas == null)
		{
			delete object;
			outError.AppendF("'{}' is not a sprite atlas (asset_list's type SpriteAtlasAsset)", instance.Name);
			return false;
		}
		let atlas = outOpened.Atlas;
		if (atlas.HasOwnFrames)
			return true;

		let sourcesMount = scope NativeFileSystem(session.Project.SourcesRoot(.. scope .()));
		session.Project.LinkSourceFolders(sourcesMount);
		let context = scope AssetBuildContext();
		context.Sources = sourcesMount;
		let sheet = scope PropertyListSpriteSheet();
		if (SpriteAtlasAssetBuilder.ReadSheet(atlas, context, sheet) case .Err)
		{
			outError.AppendF("could not read '{}''s sheet {} as a sprite sheet", instance.Name, atlas.FileName.Value);
			return false;
		}
		atlas.TakeSheet(sheet);
		return true;
	}

	/// A clip from its JSON, its frames checked against the sheet's; null, and why, when refused.
	/// OWNED by the caller.
	private static SpriteClip ReadClip(JsonValue json, List<SpriteFrame> frames, String outError)
	{
		let name = (json != null) ? json.Get("name") : null;
		if ((name == null) || name.AsString().IsEmpty)
		{
			outError.Append("a clip needs a `name`");
			return null;
		}
		let clip = new SpriteClip();
		clip.Name.Set(name.AsString());
		let listed = json.Get("frames");
		let prefixArg = json.Get("framePrefix");
		let prefix = (prefixArg != null) ? prefixArg.AsString() : StringView();
		if ((listed != null) && listed.IsArray)
		{
			for (int i < listed.Count)
				clip.Frames.Add(new .(listed.At(i).AsString()));
		}
		else if (!prefix.IsEmpty)
		{
			let names = scope List<String>();
			for (let frame in frames)
				names.Add(frame.Name);
			SpriteClip.FramesWithPrefix(names, prefix, clip.Frames);
			if (clip.Frames.IsEmpty)
			{
				outError.AppendF("no frame of the sheet starts with '{}'", prefix);
				delete clip;
				return null;
			}
		}
		else
		{
			outError.AppendF("clip '{}' needs `frames` or `framePrefix`", clip.Name);
			delete clip;
			return null;
		}

		for (let wanted in clip.Frames)
		{
			bool found = false;
			for (let frame in frames)
				found = found || (frame.Name == wanted);
			if (!found)
			{
				outError.AppendF("the sheet has no frame '{}' (sprite_atlas_read lists them)", wanted);
				delete clip;
				return null;
			}
		}

		let seconds = json.Get("secondsPerFrame");
		if ((seconds != null) && !seconds.IsNull)
		{
			if (!seconds.IsNumber || (seconds.AsNumber() <= 0.0))
			{
				outError.Append("`secondsPerFrame` is a number above nought");
				delete clip;
				return null;
			}
			clip.SecondsPerFrame = (float)seconds.AsNumber();
		}
		let loop = json.Get("loop");
		clip.Loop = (loop != null) ? loop.AsBool(true) : true;
		let events = json.Get("events");
		let eventCount = (events != null) ? events.Count : 0;
		for (int i < eventCount)
		{
			let entry = events.At(i);
			let frameArg = entry.Get("frame");
			let frame = ((frameArg != null) && frameArg.IsNumber) ? frameArg.AsInt(-1) : -1;
			let eventName = (entry.Get("name") != null) ? entry.Get("name").AsString() : StringView();
			if ((frame < 0) || (frame >= clip.Frames.Count) || eventName.IsEmpty)
			{
				outError.AppendF("event {} needs a `name` and a `frame` from 0 to {}", i, clip.Frames.Count - 1);
				delete clip;
				return null;
			}
			clip.Events.Add(new .((int32)frame, eventName));
		}
		return clip;
	}

	/// The atlas as the read gives it; `frames` null leaves the frames out.
	private static void AtlasJson(Instance instance, SpriteAtlasAsset atlas, List<SpriteFrame> frames, StringView prefix, JsonValue outResult)
	{
		outResult.Set("guid", McpTools.GuidToJson(instance.Id));
		outResult.Set("name", JsonValue.MakeString(instance.Name));
		outResult.Set("sheet", JsonValue.MakeString(atlas.FileName.Value));
		outResult.Set("texture", (atlas.Texture.Id == Guid.Empty) ? JsonValue.MakeNull() : McpTools.GuidToJson(atlas.Texture.Id));
		outResult.Set("pixelsPerUnit", JsonValue.MakeNumber(atlas.PixelsPerUnit));
		outResult.Set("sheetWidth", JsonValue.MakeNumber(atlas.SheetWidth));
		outResult.Set("sheetHeight", JsonValue.MakeNumber(atlas.SheetHeight));
		if (frames != null)
		{
			let list = JsonValue.MakeArray();
			for (let frame in frames)
			{
				if (!frame.Name.StartsWith(prefix))
					continue;
				let entry = JsonValue.MakeObject();
				entry.Set("name", JsonValue.MakeString(frame.Name));
				entry.Set("x", JsonValue.MakeNumber(frame.X));
				entry.Set("y", JsonValue.MakeNumber(frame.Y));
				entry.Set("width", JsonValue.MakeNumber(frame.Width));
				entry.Set("height", JsonValue.MakeNumber(frame.Height));
				entry.Set("sourceWidth", JsonValue.MakeNumber(frame.SourceWidth));
				entry.Set("sourceHeight", JsonValue.MakeNumber(frame.SourceHeight));
				let offset = JsonValue.MakeArray();
				offset.Add(JsonValue.MakeNumber(frame.Offset.X));
				offset.Add(JsonValue.MakeNumber(frame.Offset.Y));
				entry.Set("offset", offset);
				entry.Set("rotated", JsonValue.MakeBool(frame.Rotated));
				list.Add(entry);
			}
			outResult.Set("frames", list);
		}
		let clips = JsonValue.MakeArray();
		for (let clip in atlas.Clips)
		{
			let entry = JsonValue.MakeObject();
			entry.Set("name", JsonValue.MakeString(clip.Name));
			let names = JsonValue.MakeArray();
			for (let frame in clip.Frames)
				names.Add(JsonValue.MakeString(frame));
			entry.Set("frames", names);
			entry.Set("secondsPerFrame", JsonValue.MakeNumber(clip.SecondsPerFrame));
			entry.Set("loop", JsonValue.MakeBool(clip.Loop));
			entry.Set("duration", JsonValue.MakeNumber(clip.Duration));
			let events = JsonValue.MakeArray();
			for (let clipEvent in clip.Events)
			{
				let item = JsonValue.MakeObject();
				item.Set("frame", JsonValue.MakeNumber(clipEvent.Frame));
				item.Set("name", JsonValue.MakeString(clipEvent.Name));
				events.Add(item);
			}
			entry.Set("events", events);
			clips.Add(entry);
		}
		outResult.Set("clips", clips);
	}

	/// The edit's changes to `atlas`, in order: removals, then clips, then the scale. False, and
	/// why, when refused; the caller then writes nothing.
	private static bool Apply(SpriteAtlasAsset atlas, List<SpriteFrame> frames, JsonValue arguments, String outError)
	{
		let removals = arguments.Get("removeClips");
		let removalCount = (removals != null) ? removals.Count : 0;
		for (int i < removalCount)
		{
			let name = removals.At(i).AsString();
			bool removed = false;
			for (int at = atlas.Clips.Count - 1; at >= 0; at--)
			{
				if (atlas.Clips[at].Name == name)
				{
					delete atlas.Clips[at];
					atlas.Clips.RemoveAt(at);
					removed = true;
				}
			}
			if (!removed)
			{
				outError.AppendF("no clip '{}' to remove", name);
				return false;
			}
		}

		let clips = arguments.Get("clips");
		let clipCount = (clips != null) ? clips.Count : 0;
		for (int i < clipCount)
		{
			let reason = scope String();
			let clip = ReadClip(clips.At(i), frames, reason);
			if (clip == null)
			{
				outError.AppendF("clip {} refused - {}", i, reason);
				return false;
			}
			bool replaced = false;
			for (let existing in atlas.Clips)
			{
				if (!replaced && (existing.Name == clip.Name))
				{
					existing.CopyFrom(clip);
					replaced = true;
				}
			}
			if (replaced)
				delete clip;
			else
				atlas.Clips.Add(clip);
		}

		let scale = arguments.Get("pixelsPerUnit");
		if ((scale != null) && !scale.IsNull)
		{
			if (!scale.IsNumber || (scale.AsNumber() <= 0.0))
			{
				outError.Append("`pixelsPerUnit` is a number above nought");
				return false;
			}
			atlas.PixelsPerUnit = (float)scale.AsNumber();
		}
		return true;
	}
}
