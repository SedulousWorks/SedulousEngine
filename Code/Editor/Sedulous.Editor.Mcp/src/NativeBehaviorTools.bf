using System;
using System.Collections;
using Sedulous.Core;
using Sedulous.Json;
using Sedulous.Mcp;
using Sedulous.Script;
using Sedulous.Script.Resource;
using Sedulous.Script.Pipeline;

namespace Sedulous.Editor.Mcp;

/// native_behavior_list: the native behavior classes this host has built in (the project's plugins'
/// classes marked NativeBehavior), each as the cook reads it (its kind, properties with their
/// defaults, and handlers, or why it would not cook), by the name a scene or the run behavior names
/// it with (language native).
static class NativeBehaviorTools
{
	public static void Register(McpServer server)
	{
		server.RegisterTool("native_behavior_list",
			"LIST the native behavior classes (classes a project's plugin builds in, marked NativeBehavior, deriving from RunBehavior, SceneBehavior or EntityBehavior): each one's className (its full name, the key behavior_add and the run behavior name it by, with language native), name, kind, properties (the fields it marks BehaviorProperty: name, type, default, assetType) and handlers (its On<Name> methods, by the names scripts use: onStart), as the cook reads it, or `error` when it would not cook. The cook builds every one; nothing needs making for it.",
			scope SchemaBuilder().Build(), .ReadOnly,
			new (arguments, outResult, outError) => List(outResult));
	}

	private static bool List(JsonValue outResult)
	{
		let classes = JsonValue.MakeArray();
		let className = scope String();
		for (let type in Type.Types)
		{
			if (!NativeBehaviorTypes.IsNativeBehavior(type))
				continue;
			className.Clear();
			type.GetFullName(className);
			let harvested = scope BehaviorClassSource();
			let why = scope String();
			let cooks = NativeBehaviorHarvest.Harvest(type, harvested, why);

			let entry = JsonValue.MakeObject();
			entry.Set("className", JsonValue.MakeString(className));
			entry.Set("name", JsonValue.MakeString(type.GetName(.. scope .())));
			entry.Set("kind", JsonValue.MakeString(BehaviorKinds.TypeName(NativeBehaviorTypes.KindOf(type))));
			if (!cooks)
				entry.Set("error", JsonValue.MakeString(why));
			let properties = JsonValue.MakeArray();
			for (let property in harvested.Properties)
			{
				let p = JsonValue.MakeObject();
				p.Set("name", JsonValue.MakeString(property.Name));
				p.Set("type", JsonValue.MakeString(ScriptPropertyNames.TypeName(property.Type)));
				switch (property.Type)
				{
				case .Float, .Int: p.Set("default", JsonValue.MakeNumber(property.Default.Number));
				case .Bool: p.Set("default", JsonValue.MakeBool(property.Default.Boolean));
				case .String: p.Set("default", JsonValue.MakeString((property.Default.Text != null) ? property.Default.Text : ""));
				default:
				}
				if (!property.AssetType.IsEmpty)
					p.Set("assetType", JsonValue.MakeString(property.AssetType));
				properties.Add(p);
			}
			entry.Set("properties", properties);
			let handlers = JsonValue.MakeArray();
			for (let handler in harvested.Handlers)
				handlers.Add(JsonValue.MakeString(handler));
			entry.Set("handlers", handlers);
			classes.Add(entry);
		}
		outResult.Set("classes", classes);
		return true;
	}

}
