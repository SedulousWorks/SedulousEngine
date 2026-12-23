using System;
using System.Collections;
using Sedulous.Json;

namespace Sedulous.Mcp;

/// The protocol layer: JSON-RPC 2.0, the MCP lifecycle, and the tool and resource registry.
///
/// Transport abstract on purpose. Tools and resources REGISTER against a server rather than
/// being switched on inside it, so a host contributes what it has without this layer knowing
/// what hosts exist.
///
/// Implements the v1 subset: initialize, ping, tools/list, tools/call, resources/list and
/// resources/read.
class McpServer
{
	/// The pinned protocol revision. A client asking for another is answered with THIS one,
	/// because it is the only one this server actually speaks.
	public const String ProtocolVersion = "2025-06-18";

	private List<Tool> mTools = new .() ~ DeleteContainerAndItems!(_);

	/// A change to the tool table made while a handler ran, applied when it returns.
	private class PendingToolChange
	{
		public bool Remove;
		/// The tool to remove.
		public String Name = new .() ~ delete _;
		/// The tool to add. OWNED until applied.
		public Tool Tool;

		public ~this()
		{
			delete Tool;
		}
	}
	/// While a tool's handler runs, changes to the tool table wait here, in order, and apply when it
	/// returns: a handler that opens a project loads its plugins, which register and unregister
	/// tools, and a tool or a call entry deleted under the running handler left it running from
	/// freed memory.
	private List<PendingToolChange> mPendingToolChanges = new .() ~ DeleteContainerAndItems!(_);
	private bool mInHandler = false;

	/// A call in flight, known by the transport's id, or by its line when it gave none.
	private class CallEntry
	{
		public ToolCall Call ~ delete _;
		/// The line, when the call has no id. OWNED.
		public String Line ~ delete _;
		/// The server's number for the call, the same in each of its reports.
		public uint64 Serial;
		/// The tool it calls, what it was called with and the tool's annotations, for its reports.
		public String Tool = new .() ~ delete _;
		public JsonValue Arguments ~ delete _;
		public ToolAnnotations Annotations;
		/// Since its first entry.
		public System.Diagnostics.Stopwatch Clock = new .(true) ~ delete _;
	}

	/// The calls that answered NotFinished and have not answered since. OWNED.
	private List<CallEntry> mCalls = new .() ~ DeleteContainerAndItems!(_);
	/// The identity of the message HandleLine is handling: its id, or its line when nought.
	private uint64 mCallId = 0;
	private StringView mCallLine;

	/// The index of the call in flight under the current identity, a new one started when there
	/// is none.
	private int FindOrStartCall()
	{
		for (int i < mCalls.Count)
		{
			let entry = mCalls[i];
			if ((mCallId != 0) ? (entry.Call.Id == mCallId) : ((entry.Line != null) && (entry.Line == mCallLine)))
				return i;
		}
		let entry = new CallEntry();
		entry.Call = new ToolCall();
		entry.Call.Id = mCallId;
		entry.Serial = mNextSerial++;
		if (mCallId == 0)
			entry.Line = new String(mCallLine);
		mCalls.Add(entry);
		return mCalls.Count - 1;
	}

	private int FindCallIndex(ToolCall call)
	{
		for (int i < mCalls.Count)
		{
			if (mCalls[i].Call === call)
				return i;
		}
		return -1;
	}

	/// The call is over: it and its state are deleted.
	private void EndCall(int index)
	{
		if (index < 0)
			return;
		delete mCalls[index];
		mCalls.RemoveAt(index);
	}
	private List<Resource> mResources = new .() ~ DeleteContainerAndItems!(_);
	private List<ResourceProvider> mProviders = new .() ~ DeleteContainerAndItems!(_);
	private String mServerName = new .("engine-mcp") ~ delete _;
	private String mServerVersion = new .("0.1.0") ~ delete _;
	private delegate void(ToolCallReport report) mToolObserver ~ delete _;
	/// The client that last initialized, by its clientInfo.
	private String mClientName = new .() ~ delete _;
	private String mClientVersion = new .() ~ delete _;
	private uint64 mNextSerial = 1;
	private McpPathPolicy mPaths = new .() ~ delete _;

	public StringView ServerName => mServerName;
	public StringView ServerVersion => mServerVersion;
	public int ToolCount => mTools.Count;

	/// The registered tools' names, in registration order, appended.
	public void ToolNames(List<String> outNames)
	{
		for (let tool in mTools)
			outNames.Add(new .(tool.Name));
	}

	/// Whether `name` is served, as the table stands once the changes a running handler queued
	/// apply: a plugin reloaded from a tool call removes its old tools and adds its new ones in one
	/// handler, and a name queued to leave is free for the tool that replaces it.
	public bool HasTool(StringView name)
	{
		var served = FindTool(name) != null;
		for (let change in mPendingToolChanges)
		{
			if (change.Remove ? (change.Name == name) : (change.Tool.Name == name))
				served = !change.Remove;
		}
		return served;
	}

	/// Removes the tool `name` (a plugin's, as it unloads); false when there is none. A call to
	/// it in flight ends with it, its state deleted; when its transport hands it back, it is a
	/// call to an unknown tool.
	public bool UnregisterTool(StringView name)
	{
		if (mInHandler) // applied when the running handler returns
		{
			let known = FindTool(name) != null;
			let change = new PendingToolChange();
			change.Remove = true;
			change.Name.Set(name);
			mPendingToolChanges.Add(change);
			return known;
		}
		for (int i < mTools.Count)
		{
			if (mTools[i].Name != name)
				continue;
			delete mTools[i];
			mTools.RemoveAt(i);
			for (int c = mCalls.Count - 1; c >= 0; c--)
			{
				if (mCalls[c].Tool == name)
					EndCall(c);
			}
			return true;
		}
		return false;
	}
	public int ResourceCount => mResources.Count;

	public void SetServerInfo(StringView name, StringView version)
	{
		mServerName.Set(name);
		mServerVersion.Set(version);
	}

	/// Told of each tools/call as it starts running across pumps, finishes or is abandoned
	/// (ToolCallReport), on the dispatching thread: a host refreshes what a write tool changed,
	/// or shows the agent's activity. OWNERSHIP transfers.
	public void SetToolObserver(delegate void(ToolCallReport report) observer)
	{
		delete mToolObserver;
		mToolObserver = observer;
	}

	/// Where the tools may read and write files by a path they are given; the host fills it, and
	/// a tool keeps it for its calls (it lives as long as the server).
	public McpPathPolicy Paths => mPaths;

	/// The client that last initialized, by its clientInfo; empty before any did.
	public StringView ClientName => mClientName;
	public StringView ClientVersion => mClientVersion;

	private void Report(CallEntry entry, ToolCallPhase phase, bool isError = false, StringView result = default)
	{
		if (mToolObserver == null)
			return;
		var report = ToolCallReport();
		report.Serial = entry.Serial;
		report.Phase = phase;
		report.Tool = entry.Tool;
		report.Arguments = entry.Arguments;
		report.Annotations = entry.Annotations;
		report.IsError = isError;
		report.Result = result;
		report.Elapsed = entry.Clock.Elapsed;
		mToolObserver(report);
	}

	/// Answers a tools/call refused before any tool ran (-32602), and tells the observer, with a
	/// serial of its own.
	private JsonValue Refuse(JsonValue id, StringView tool, JsonValue arguments, ToolAnnotations annotations, StringView why)
	{
		if (mToolObserver != null)
		{
			var report = ToolCallReport();
			report.Serial = mNextSerial++;
			report.Phase = .Refused;
			report.Tool = tool;
			report.Arguments = arguments;
			report.Annotations = annotations;
			report.IsError = true;
			report.Result = why;
			mToolObserver(report);
		}
		return MakeError(id, .InvalidParams, why);
	}

	/// Registers a tool. OWNERSHIP of the schema and the handler transfers.
	/// The annotations say what the tool does to the world, and have no default: an
	/// unannotated write would read as a read. The context, when given, is owned by the tool
	/// and deleted with it: a handler's closure cannot clean up after itself.
	public void RegisterTool(StringView name, StringView description, JsonValue inputSchema,
		ToolAnnotations annotations, Tool.Handler handler, Object context = null)
	{
		AddTool(new Tool(name, description, inputSchema, annotations, handler, context));
	}

	/// Registers a tool whose handler sees its call (ToolCall): one that answers NotFinished
	/// and keeps what it started in the call's State. OWNERSHIP as RegisterTool.
	public void RegisterTool(StringView name, StringView description, JsonValue inputSchema,
		ToolAnnotations annotations, Tool.CallHandler handler, Object context = null)
	{
		AddTool(new Tool(name, description, inputSchema, annotations, handler, context));
	}

	/// Adds `tool` (TAKEN) now, or when the running handler returns.
	private void AddTool(Tool tool)
	{
		if (mInHandler)
		{
			let change = new PendingToolChange();
			change.Tool = tool;
			mPendingToolChanges.Add(change);
			return;
		}
		mTools.Add(tool);
	}

	/// The changes made while a handler ran, in order.
	private void ApplyPendingToolChanges()
	{
		while (!mPendingToolChanges.IsEmpty)
		{
			let change = mPendingToolChanges.PopFront();
			if (change.Remove)
				UnregisterTool(change.Name);
			else
			{
				mTools.Add(change.Tool);
				change.Tool = null;
			}
			delete change;
		}
	}

	/// The index of the call with server number `serial`; -1 when it has gone.
	private int FindCallBySerial(uint64 serial)
	{
		for (int i < mCalls.Count)
		{
			if (mCalls[i].Serial == serial)
				return i;
		}
		return -1;
	}

	/// The caller of an unfinished call went away (its connection closed): the call ends, its
	/// state deleted, as if it had answered. Nothing when the id names no call in flight.
	public void AbandonCall(uint64 callId)
	{
		if (callId == 0)
			return;
		for (int i < mCalls.Count)
		{
			if (mCalls[i].Call.Id == callId)
			{
				// Heard Started before (a call in flight answered NotFinished), so heard ending too.
				if (mCalls[i].Call.IsReentry)
					Report(mCalls[i], .Abandoned);
				EndCall(i);
				return;
			}
		}
	}

	/// The host is stopping with this call unfinished: it ends with an error result saying `why`,
	/// its state deleted, and the response line to send its caller is written to `outResponse`.
	/// `line` is the call's message, for its id. False, and nothing written, when the id names no
	/// call in flight.
	public bool StopCall(uint64 callId, StringView line, StringView why, String outResponse)
	{
		if (callId == 0)
			return false;
		for (int i < mCalls.Count)
		{
			if (mCalls[i].Call.Id != callId)
				continue;
			let parsed = scope JsonParseResult();
			JsonParser.Parse(line, parsed);
			let id = (parsed.Ok && parsed.Value.IsObject) ? parsed.Value.Get("id") : null;
			let item = JsonValue.MakeObject();
			item.Set("type", JsonValue.MakeString("text"));
			item.Set("text", JsonValue.MakeString(why));
			let content = JsonValue.MakeArray();
			content.Add(item);
			let result = JsonValue.MakeObject();
			result.Set("isError", JsonValue.MakeBool(true));
			result.Set("content", content);
			Report(mCalls[i], .Finished, true, why);
			EndCall(i);
			let response = MakeResult(id, result);
			defer delete response;
			response.ToString(outResponse);
			return true;
		}
		return false;
	}

	/// How many calls are in flight: answered NotFinished and not yet answered or abandoned.
	public int CallsInFlight => mCalls.Count;

	/// Registers a static resource. OWNERSHIP of the reader and the context transfers.
	public void RegisterResource(StringView uri, StringView name, StringView mimeType,
		StringView description, Resource.Reader reader, Object context = null)
	{
		mResources.Add(new Resource(uri, name, mimeType, description, reader, context));
	}

	/// Registers a dynamic set. OWNERSHIP transfers.
	public void RegisterResourceProvider(ResourceProvider provider)
	{
		mProviders.Add(provider);
	}

	/// Handles ONE message and says how it went: Answered with the response line appended to
	/// outResponse, Notification with nothing to write, or NotFinished, where a tool asked to be
	/// re-entered and the transport hands the SAME line in again on its next pump.
	///
	/// Malformed input never throws: it becomes a protocol error line, because a crash on bad
	/// input is a denial of service on a process an agent is driving.
	///
	/// `callId` is the transport's identity for the message, the same every time it hands an
	/// unfinished call back in (the HTTP host numbers each pending request). Nought when it
	/// has none: the call is then known by its line, so a transport re-entering one line at a
	/// time needs nothing more.
	public LineState HandleLine(StringView line, String outResponse, uint64 callId = 0)
	{
		mCallId = callId;
		mCallLine = line;
		let parsed = scope JsonParseResult();
		JsonParser.Parse(line, parsed);

		if (!parsed.Ok)
			return WriteError(null, .ParseError, "Parse error", outResponse);

		let message = parsed.Value;
		// A top level array is a batch, which later revisions of the specification dropped.
		if (message.IsArray)
			return WriteError(null, .InvalidRequest, "Batch requests are not supported",
				outResponse);
		if (!message.IsObject)
			return WriteError(null, .InvalidRequest, "Invalid Request", outResponse);

		let method = message.Get("method");
		let id = message.Get("id");
		let hasId = message.Has("id");

		if ((method == null) || !method.IsString)
		{
			if (hasId)
				return WriteError(id, .InvalidRequest,
					"Invalid Request: 'method' must be a string", outResponse);
			// A malformed notification is ignored, which is what JSON-RPC asks for.
			return .Notification;
		}

		// No id means a notification. Every one of them, including initialized and cancelled,
		// is accepted SILENTLY.
		if (!hasId)
			return .Notification;

		let response = Dispatch(method.AsString(), message.Get("params"), id);
		if (response == null)
			return .NotFinished;
		defer delete response;
		response.ToString(outResponse);
		return .Answered;
	}

	// ---- Dispatch ---------------------------------------------------------------------------

	/// The response to send, or null when a tool is not finished.
	private JsonValue Dispatch(StringView method, JsonValue parameters, JsonValue id)
	{
		switch (method)
		{
		case "initialize": return Initialize(id, parameters);
		case "ping": return MakeResult(id, JsonValue.MakeObject());
		case "tools/list": return ToolsList(id);
		case "tools/call": return ToolsCall(id, parameters);
		case "resources/list": return ResourcesList(id);
		case "resources/read": return ResourcesRead(id, parameters);
		default:
			return MakeError(id, .MethodNotFound, scope $"method not found: {method}");
		}
	}

	private JsonValue Initialize(JsonValue id, JsonValue parameters)
	{
		// Who connected, as it named itself; a client that names nothing replaces the last one with
		// nobody in particular.
		mClientName.Clear();
		mClientVersion.Clear();
		let client = (parameters != null) ? parameters.Get("clientInfo") : null;
		if (client != null)
		{
			let clientName = client.Get("name");
			let clientVersion = client.Get("version");
			if ((clientName != null) && clientName.IsString)
				mClientName.Set(clientName.AsString());
			if ((clientVersion != null) && clientVersion.IsString)
				mClientVersion.Set(clientVersion.AsString());
		}
		let result = JsonValue.MakeObject();
		result.Set("protocolVersion", JsonValue.MakeString(ProtocolVersion));

		let capabilities = JsonValue.MakeObject();
		// Present but empty: the presence of the key is what advertises the capability.
		capabilities.Set("tools", JsonValue.MakeObject());
		capabilities.Set("resources", JsonValue.MakeObject());
		result.Set("capabilities", capabilities);

		let info = JsonValue.MakeObject();
		info.Set("name", JsonValue.MakeString(mServerName));
		info.Set("version", JsonValue.MakeString(mServerVersion));
		result.Set("serverInfo", info);

		return MakeResult(id, result);
	}

	private JsonValue ToolsList(JsonValue id)
	{
		let tools = JsonValue.MakeArray();
		for (let tool in mTools)
		{
			let entry = JsonValue.MakeObject();
			entry.Set("name", JsonValue.MakeString(tool.Name));
			entry.Set("description", JsonValue.MakeString(tool.Description));
			entry.Set("inputSchema", tool.InputSchema.Clone());
			let hints = JsonValue.MakeObject();
			hints.Set("readOnlyHint", JsonValue.MakeBool(tool.Annotations.IsReadOnly));
			hints.Set("destructiveHint", JsonValue.MakeBool(tool.Annotations.IsDestructive));
			hints.Set("idempotentHint", JsonValue.MakeBool(tool.Annotations.IsIdempotent));
			hints.Set("openWorldHint", JsonValue.MakeBool(tool.Annotations.IsOpenWorld));
			entry.Set("annotations", hints);
			tools.Add(entry);
		}

		let result = JsonValue.MakeObject();
		result.Set("tools", tools);
		return MakeResult(id, result);
	}

	private JsonValue ToolsCall(JsonValue id, JsonValue parameters)
	{
		// Absent arguments are an empty object, so a tool taking none needs no special case; read
		// first, so a refused call is heard with them.
		var arguments = (parameters != null) ? parameters.Get("arguments") : null;
		JsonValue owned = null;
		defer { delete owned; }
		if ((arguments == null) || arguments.IsNull)
		{
			owned = JsonValue.MakeObject();
			arguments = owned;
		}

		let name = (parameters != null) ? parameters.Get("name") : null;
		if ((name == null) || !name.IsString)
			return Refuse(id, "", arguments, .ReadOnly, "tools/call requires a string 'name'");

		let tool = FindTool(name.AsString());
		if (tool == null)
			return Refuse(id, name.AsString(), arguments, .ReadOnly, scope $"unknown tool '{name.AsString()}'");

		let schemaError = scope String();
		if (!McpSchema.ValidateArgs(arguments, tool.InputSchema, schemaError))
			return Refuse(id, tool.Name, arguments, tool.Annotations, scope $"{tool.Name}: {schemaError}");

		// Run the tool. One that is not finished is asked again next pump, with the same line
		// and so the same arguments. BOTH finished outcomes are successful JSON-RPC responses:
		// a tool that fails is reported as error CONTENT, because the failure is the agent's
		// business rather than the protocol's.
		let toolResult = JsonValue.MakeObject();
		defer delete toolResult;
		let toolError = scope String();
		// The call this is: the one already in flight under this identity, or a new one.
		var callIndex = FindOrStartCall();
		var entry = mCalls[callIndex];
		var call = entry.Call;
		if (!call.IsReentry)
		{
			entry.Tool.Set(tool.Name);
			delete entry.Arguments;
			entry.Arguments = arguments.Clone();
			entry.Annotations = tool.Annotations;
		}
		let serial = entry.Serial;
		let wasInHandler = mInHandler;
		mInHandler = true;
		let outcome = (tool.CallRun != null)
			? tool.CallRun(call, arguments, toolResult, toolError)
			: tool.Run(arguments, toolResult, toolError);
		mInHandler = wasInHandler;
		if (!mInHandler)
			ApplyPendingToolChanges(); // may end this very call (its tool unregistered)
		callIndex = FindCallBySerial(serial);
		if (callIndex < 0)
		{
			// Its tool went while it ran: answered as finished all the same.
			let goneItem = JsonValue.MakeObject();
			goneItem.Set("type", JsonValue.MakeString("text"));
			goneItem.Set("text", JsonValue.MakeString("the tool was removed while it ran"));
			let goneContent = JsonValue.MakeArray();
			goneContent.Add(goneItem);
			let goneResult = JsonValue.MakeObject();
			goneResult.Set("isError", JsonValue.MakeBool(true));
			goneResult.Set("content", goneContent);
			return MakeResult(id, goneResult);
		}
		entry = mCalls[callIndex];
		call = entry.Call;
		if (outcome == .NotFinished)
		{
			if (!call.IsReentry)
			{
				call.IsReentry = true;
				Report(entry, .Started);
			}
			return null;
		}

		let item = JsonValue.MakeObject();
		item.Set("type", JsonValue.MakeString("text"));
		let result = JsonValue.MakeObject();

		if (outcome == .Answered)
		{
			item.Set("text", JsonValue.MakeString(toolResult.ToString(.. scope String())));
			result.Set("isError", JsonValue.MakeBool(false));
		}
		else
		{
			item.Set("text", JsonValue.MakeString(toolError));
			result.Set("isError", JsonValue.MakeBool(true));
		}

		let content = JsonValue.MakeArray();
		content.Add(item);
		result.Set("content", content);
		let isError = outcome != .Answered;
		Report(entry, .Finished, isError, isError ? StringView(toolError) : item.Get("text").AsString());
		EndCall(FindCallIndex(call)); // answered: its state goes
		return MakeResult(id, result);
	}

	private JsonValue ResourcesList(JsonValue id)
	{
		let dynamic = scope List<Resource>();
		defer { ClearAndDeleteItems!(dynamic); }
		for (let provider in mProviders)
			provider.List(dynamic);

		let entries = JsonValue.MakeArray();
		for (let resource in mResources)
			entries.Add(DescribeResource(resource));
		for (let resource in dynamic)
			entries.Add(DescribeResource(resource));

		let result = JsonValue.MakeObject();
		result.Set("resources", entries);
		return MakeResult(id, result);
	}

	private JsonValue ResourcesRead(JsonValue id, JsonValue parameters)
	{
		let uriValue = (parameters != null) ? parameters.Get("uri") : null;
		if ((uriValue == null) || !uriValue.IsString)
			return MakeError(id, .InvalidParams, "resources/read requires a string 'uri'");

		let uri = scope String(uriValue.AsString());
		let text = scope String();
		let error = scope String();
		let mimeType = scope String();

		if (let resource = FindResource(uri))
		{
			mimeType.Set(resource.MimeType);
			if ((resource.Read == null) || !resource.Read(text, error))
				return MakeError(id, .InternalError, error);
		}
		else if (!ReadFromProviders(uri, text, error, mimeType))
		{
			return error.IsEmpty
				? MakeError(id, .InvalidParams, scope $"unknown resource '{uri}'")
				: MakeError(id, .InternalError, error);
		}

		let entry = JsonValue.MakeObject();
		entry.Set("uri", JsonValue.MakeString(uri));
		entry.Set("mimeType", JsonValue.MakeString(mimeType));
		entry.Set("text", JsonValue.MakeString(text));

		let contents = JsonValue.MakeArray();
		contents.Add(entry);

		let result = JsonValue.MakeObject();
		result.Set("contents", contents);
		return MakeResult(id, result);
	}

	/// Offers the uri to each provider in turn. True when one answered; an error left behind
	/// means a provider CLAIMED the uri and failed, which is a different answer from nobody
	/// owning it.
	private bool ReadFromProviders(StringView uri, String outText, String outError,
		String outMimeType)
	{
		for (let provider in mProviders)
		{
			switch (provider.Read(uri, outText, outError))
			{
			case .NotMine:
				continue;
			case .Failed:
				if (outError.IsEmpty)
					outError.Set("resource read failed");
				return false;
			case .Ok:
				// The mime type comes from the provider's own listing, which is the only
				// place that knows it.
				outMimeType.Set("text/plain");
				let listed = scope List<Resource>();
				defer { ClearAndDeleteItems!(listed); }
				provider.List(listed);
				for (let entry in listed)
				{
					if (entry.Uri == uri)
					{
						outMimeType.Set(entry.MimeType);
						break;
					}
				}
				return true;
			}
		}
		return false;
	}

	private static JsonValue DescribeResource(Resource resource)
	{
		let entry = JsonValue.MakeObject();
		entry.Set("uri", JsonValue.MakeString(resource.Uri));
		entry.Set("name", JsonValue.MakeString(resource.Name));
		entry.Set("mimeType", JsonValue.MakeString(resource.MimeType));
		entry.Set("description", JsonValue.MakeString(resource.Description));
		return entry;
	}

	private Tool FindTool(StringView name)
	{
		for (let tool in mTools)
		{
			if (tool.Name == name)
				return tool;
		}
		return null;
	}

	private Resource FindResource(StringView uri)
	{
		for (let resource in mResources)
		{
			if (resource.Uri == uri)
				return resource;
		}
		return null;
	}

	// ---- Envelopes ---------------------------------------------------------------------------

	/// The response envelope. The id is ECHOED VERBATIM, so a string id stays a string and a
	/// number stays a number, which is what a client matches its request against.
	private static JsonValue Envelope(JsonValue id)
	{
		let response = JsonValue.MakeObject();
		response.Set("jsonrpc", JsonValue.MakeString("2.0"));
		response.Set("id", (id != null) ? id.Clone() : JsonValue.MakeNull());
		return response;
	}

	private static JsonValue MakeResult(JsonValue id, JsonValue result)
	{
		let response = Envelope(id);
		response.Set("result", result);
		return response;
	}

	private static JsonValue MakeError(JsonValue id, RpcError code, StringView message)
	{
		let error = JsonValue.MakeObject();
		error.Set("code", JsonValue.MakeNumber((double)(int32)code));
		error.Set("message", JsonValue.MakeString(message));

		let response = Envelope(id);
		response.Set("error", error);
		return response;
	}

	private static LineState WriteError(JsonValue id, RpcError code, StringView message,
		String outResponse)
	{
		let response = MakeError(id, code, message);
		defer delete response;
		response.ToString(outResponse);
		return .Answered;
	}
}
