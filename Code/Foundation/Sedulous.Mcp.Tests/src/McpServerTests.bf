using System;
using System.Collections;
using Sedulous.Json;
using Sedulous.Mcp;

namespace Sedulous.Mcp.Tests;

/// The protocol layer: lifecycle, dispatch, and what each kind of failure looks like on the
/// wire.
class McpServerTests
{
	/// Handles one line and parses the response back into a value the caller owns. Null for a
	/// notification, which gets no reply at all.
	private static JsonValue Ask(McpServer server, StringView request)
	{
		let line = scope String();
		if (server.HandleLine(request, line) != .Answered)
			return null;
		return JsonValue.Parse(line);
	}

	/// The error code from a response, or nought when it carried a result instead.
	private static int64 ErrorCode(JsonValue response)
	{
		let error = response.Get("error");
		return (error != null) ? error.Get("code").AsInt() : 0;
	}

	[Test]
	public static void InitializeReportsTheVersionCapabilitiesAndServerInfo()
	{
		let server = scope McpServer();
		server.SetServerInfo("test-server", "9.9.9");

		let response = Ask(server, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\"}");
		defer delete response;

		let result = response.Get("result");
		Test.Assert(result.Get("protocolVersion").AsString() == McpServer.ProtocolVersion);
		// The keys being PRESENT is what advertises the capability.
		Test.Assert(result.Get("capabilities").Has("tools"));
		Test.Assert(result.Get("capabilities").Has("resources"));
		Test.Assert(result.Get("serverInfo").Get("name").AsString() == "test-server");
		Test.Assert(result.Get("serverInfo").Get("version").AsString() == "9.9.9");
	}

	[Test]
	public static void ANotificationNeverGetsAResponse()
	{
		let server = scope McpServer();
		let line = scope String();

		// No id means a notification, whatever the method is.
		Test.Assert(server.HandleLine("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}", line) == .Notification);
		Test.Assert(server.HandleLine("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/cancelled\"}", line) == .Notification);
		Test.Assert(server.HandleLine("{\"jsonrpc\":\"2.0\",\"method\":\"something/unknown\"}", line) == .Notification);
		// A malformed notification is ignored too, which is what JSON-RPC asks for.
		Test.Assert(server.HandleLine("{\"jsonrpc\":\"2.0\"}", line) == .Notification);
	}

	[Test]
	public static void PingAnswersAnEmptyResult()
	{
		let server = scope McpServer();
		let response = Ask(server, "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"ping\"}");
		defer delete response;

		Test.Assert(response.Get("result").IsObject);
		Test.Assert(response.Get("id").AsInt() == 7);
	}

	[Test]
	public static void TheRequestIdTypeIsEchoedVerbatim()
	{
		let server = scope McpServer();

		let numeric = Ask(server, "{\"jsonrpc\":\"2.0\",\"id\":42,\"method\":\"ping\"}");
		defer delete numeric;
		Test.Assert(numeric.Get("id").IsNumber);
		Test.Assert(numeric.Get("id").AsInt() == 42);

		// A string id must come back a STRING: a client matches its request by exact value.
		let text = Ask(server, "{\"jsonrpc\":\"2.0\",\"id\":\"abc\",\"method\":\"ping\"}");
		defer delete text;
		Test.Assert(text.Get("id").IsString);
		Test.Assert(text.Get("id").AsString() == "abc");
	}

	[Test]
	public static void ToolsListEmitsEveryToolsAnnotationsAsTheMcpHints()
	{
		let server = scope McpServer();
		server.RegisterTool("echo", "echoes", scope SchemaBuilder().Build(), .ReadOnly,
			new (arguments, outResult, outError) => true);
		server.RegisterTool("clobber", "replaces a thing", scope SchemaBuilder().Build(), .Overwrites,
			new (arguments, outResult, outError) => true);
		let response = Ask(server, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/list\"}");
		defer delete response;
		let tools = response.Get("result").Get("tools");
		Test.Assert(tools.Count == 2);
		JsonValue Find(StringView name)
		{
			for (int i < tools.Count)
				if (tools.At(i).Get("name").AsString() == name)
					return tools.At(i).Get("annotations");
			return null;
		}
		let echo = Find("echo");
		Test.Assert(echo != null);
		Test.Assert(echo.Get("readOnlyHint").AsBool());
		Test.Assert(!echo.Get("destructiveHint").AsBool());
		Test.Assert(echo.Get("idempotentHint").AsBool());
		Test.Assert(!echo.Get("openWorldHint").AsBool());
		let clobber = Find("clobber");
		Test.Assert(clobber != null);
		Test.Assert(!clobber.Get("readOnlyHint").AsBool());
		Test.Assert(clobber.Get("destructiveHint").AsBool());
		Test.Assert(clobber.Get("idempotentHint").AsBool());
	}

	[Test]
	public static void ToolsListEmitsNamesDescriptionsAndSchemas()
	{
		let server = scope McpServer();
		let schema = scope SchemaBuilder();
		schema.Str("path", "where to look", true);
		server.RegisterTool("find", "finds things", schema.Build(), .ReadOnly,
			new (arguments, outResult, outError) => true);

		let response = Ask(server, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/list\"}");
		defer delete response;

		let tools = response.Get("result").Get("tools");
		Test.Assert(tools.Count == 1);
		Test.Assert(tools.At(0).Get("name").AsString() == "find");
		Test.Assert(tools.At(0).Get("description").AsString() == "finds things");
		Test.Assert(tools.At(0).Get("inputSchema").Get("type").AsString() == "object");
		Test.Assert(tools.At(0).Get("inputSchema").Get("properties").Has("path"));
	}

	[Test]
	public static void AToolCallRoundTripsThroughTheRegistry()
	{
		let server = scope McpServer();
		let schema = scope SchemaBuilder();
		schema.Str("name", "who to greet", true);
		server.RegisterTool("greet", "says hello", schema.Build(), .ReadOnly,
			new (arguments, outResult, outError) =>
			{
				outResult.Set("greeting",
					JsonValue.MakeString(scope $"hello {arguments.Get("name").AsString()}"));
				return true;
			});

		let response = Ask(server,
			"{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"greet\",\"arguments\":{\"name\":\"world\"}}}");
		defer delete response;

		let result = response.Get("result");
		Test.Assert(!result.Get("isError").AsBool());
		// The tool's value arrives JSON stringified inside a text content item.
		let text = result.Get("content").At(0).Get("text").AsString();
		Test.Assert(text.Contains("hello world"));
	}

	[Test]
	public static void AToolFailureIsASuccessfulResponseCarryingTheRealText()
	{
		let server = scope McpServer();
		server.RegisterTool("boom", "always fails", scope SchemaBuilder().Build(), .ReadOnly,
			new (arguments, outResult, outError) =>
			{
				outError.Set("the pipeline is not built");
				return false;
			});

		let response = Ask(server,
			"{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"boom\"}}");
		defer delete response;

		// A tool failing is the agent's business, not the protocol's, so this is a result and
		// not an error envelope.
		Test.Assert(response.Get("error") == null);
		let result = response.Get("result");
		Test.Assert(result.Get("isError").AsBool());
		Test.Assert(result.Get("content").At(0).Get("text").AsString()
			== "the pipeline is not built");
	}

	[Test]
	public static void AMissingRequiredFieldIsAProtocolErrorNamingTheField()
	{
		let server = scope McpServer();
		let schema = scope SchemaBuilder();
		schema.Str("path", "where", true);
		server.RegisterTool("find", "finds", schema.Build(), .ReadOnly,
			new (arguments, outResult, outError) => true);

		let response = Ask(server,
			"{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"find\",\"arguments\":{}}}");
		defer delete response;

		Test.Assert(ErrorCode(response) == (int64)RpcError.InvalidParams);
		// The message names the field, because that is what an agent acts on.
		Test.Assert(response.Get("error").Get("message").AsString().Contains("path"));
	}

	/// A misspelt argument was ignored, so the call did something other than what was asked
	/// (pie_run given `timeline` for `input` ran with no input). It is a protocol error naming
	/// the tool, the argument and the ones the tool takes; a tool that takes nothing says so; a
	/// schema with additionalProperties takes any field.
	[Test]
	public static void AnUndeclaredArgumentIsAProtocolErrorNamingWhatTheToolTakes()
	{
		let server = scope McpServer();
		let schema = scope SchemaBuilder();
		schema.Number("duration", "how long");
		schema.Str("input", "the timeline");
		server.RegisterTool("play", "plays", schema.Build(), .ReadOnly,
			new (arguments, outResult, outError) => true);
		server.RegisterTool("ping", "pings", scope SchemaBuilder().Build(), .ReadOnly,
			new (arguments, outResult, outError) => true);
		let open = scope SchemaBuilder();
		open.Str("name", "a name");
		open.AnyFields();
		server.RegisterTool("bag", "takes anything", open.Build(), .ReadOnly,
			new (arguments, outResult, outError) => true);

		let misspelt = Ask(server,
			"{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"play\",\"arguments\":{\"duration\":2,\"timeline\":\"x\"}}}");
		defer delete misspelt;
		Test.Assert(ErrorCode(misspelt) == (int64)RpcError.InvalidParams);
		let message = misspelt.Get("error").Get("message").AsString();
		Test.Assert(message == "play: no argument 'timeline' (it takes: duration, input)", scope String(message));

		let none = Ask(server,
			"{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"ping\",\"arguments\":{\"loud\":true}}}");
		defer delete none;
		Test.Assert(ErrorCode(none) == (int64)RpcError.InvalidParams);
		Test.Assert(none.Get("error").Get("message").AsString() == "ping: no argument 'loud' (it takes none)");

		let anything = Ask(server,
			"{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/call\",\"params\":{\"name\":\"bag\",\"arguments\":{\"name\":\"a\",\"colour\":\"red\"}}}");
		defer delete anything;
		Test.Assert(anything.Get("error") == null, "additionalProperties takes any field");
	}

	/// The same check at every depth: a probe given `field` for `fields` read worldPosition. A
	/// nested object and each element of an object array are held to their fields, named by
	/// path; an array's elements are held to its item type; a Map takes any key.
	[Test]
	public static void ANestedUndeclaredFieldIsRefusedByItsPath()
	{
		let server = scope McpServer();
		let probe = scope SchemaBuilder();
		probe.Str("entity", "which", true);
		probe.Arr("fields", "string", "what");
		let until = scope SchemaBuilder();
		until.Str("op", "how", true);
		until.Any("value", "what");
		let schema = scope SchemaBuilder();
		schema.ObjectArr("probes", probe, "reads");
		schema.Obj("until", until, "stops");
		schema.Arr("at", "number", "times");
		schema.Map("options", "toggles");
		server.RegisterTool("run", "runs", schema.Build(), .ReadOnly,
			new (arguments, outResult, outError) => true);

		void Expect(StringView arguments, StringView error)
		{
			let response = Ask(server, scope $"{{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{{\"name\":\"run\",\"arguments\":{arguments}}}}}");
			defer delete response;
			if (error.IsEmpty)
			{
				Test.Assert(response.Get("error") == null, scope String(arguments));
				return;
			}
			Test.Assert(ErrorCode(response) == (int64)RpcError.InvalidParams, scope String(arguments));
			let message = response.Get("error").Get("message").AsString();
			Test.Assert(message == error, scope String(message));
		}

		Expect("{\"probes\":[{\"entity\":\"a\"},{\"entity\":\"b\",\"field\":\"x\"}]}",
			"run: no field 'probes[1].field' (it takes: entity, fields)");
		Expect("{\"probes\":[{\"fields\":[\"x\"]}]}", "run: missing required field 'probes[0].entity'");
		Expect("{\"probes\":[{\"entity\":\"a\",\"fields\":[\"x\",3]}]}",
			"run: field 'probes[0].fields[1]' must be of type string");
		Expect("{\"probes\":[\"a\"]}", "run: field 'probes[0]' must be of type object");
		Expect("{\"until\":{\"op\":\"<\",\"valu\":1}}", "run: no field 'until.valu' (it takes: op, value)");
		Expect("{\"until\":{\"op\":1}}", "run: field 'until.op' must be of type string");
		Expect("{\"at\":[1,\"x\"]}", "run: field 'at[1]' must be of type number");
		Expect("{\"probes\":[{\"entity\":\"a\",\"fields\":[\"x\"]}],\"until\":{\"op\":\"==\",\"value\":true},\"at\":[1],\"options\":{\"Anything\":true}}", "");
	}

	[Test]
	public static void AWrongFieldTypeIsAProtocolErrorNamingTheField()
	{
		let server = scope McpServer();
		let schema = scope SchemaBuilder();
		schema.Integer("count", "how many", true);
		server.RegisterTool("take", "takes", schema.Build(), .ReadOnly,
			new (arguments, outResult, outError) => true);

		let response = Ask(server,
			"{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"take\",\"arguments\":{\"count\":\"lots\"}}}");
		defer delete response;

		Test.Assert(ErrorCode(response) == (int64)RpcError.InvalidParams);
		Test.Assert(response.Get("error").Get("message").AsString().Contains("count"));
	}

	[Test]
	public static void AValueOutsideAnEnumIsRefused()
	{
		let server = scope McpServer();
		let schema = scope SchemaBuilder();
		let choices = scope StringView[](  "read", "write");
		schema.Enum("mode", choices, "how", true);
		server.RegisterTool("open", "opens", schema.Build(), .ReadOnly,
			new (arguments, outResult, outError) => true);

		let response = Ask(server,
			"{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"open\",\"arguments\":{\"mode\":\"destroy\"}}}");
		defer delete response;

		Test.Assert(ErrorCode(response) == (int64)RpcError.InvalidParams);
	}

	[Test]
	public static void AnUnknownToolIsARefusalRatherThanACrash()
	{
		let server = scope McpServer();
		let response = Ask(server,
			"{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"nope\"}}");
		defer delete response;
		Test.Assert(ErrorCode(response) == (int64)RpcError.InvalidParams);
	}

	[Test]
	public static void AnUnknownMethodIsMethodNotFound()
	{
		let server = scope McpServer();
		let response = Ask(server, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"does/not/exist\"}");
		defer delete response;
		Test.Assert(ErrorCode(response) == (int64)RpcError.MethodNotFound);
	}

	[Test]
	public static void ABatchArrayIsRefused()
	{
		let server = scope McpServer();
		// Later revisions of the specification dropped batches.
		let response = Ask(server, "[{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}]");
		defer delete response;
		Test.Assert(ErrorCode(response) == (int64)RpcError.InvalidRequest);
		Test.Assert(response.Get("id").IsNull);
	}

	[Test]
	public static void GarbageIsAParseError()
	{
		let server = scope McpServer();
		let response = Ask(server, "this is not json");
		defer delete response;
		Test.Assert(ErrorCode(response) == (int64)RpcError.ParseError);
		Test.Assert(response.Get("id").IsNull);
	}

	[Test]
	public static void ANonStringMethodWithAnIdIsAnInvalidRequest()
	{
		let server = scope McpServer();
		let response = Ask(server, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":5}");
		defer delete response;
		Test.Assert(ErrorCode(response) == (int64)RpcError.InvalidRequest);
	}

	// ---- the tool observer ----

	[Test]
	public static void TheToolObserverHearsEveryCallARefusedOneAsRefusedAndNoOtherMethod()
	{
		let server = scope McpServer();
		let schema = scope SchemaBuilder();
		schema.Str("message", "what to echo", true);
		server.RegisterTool("echo", "echoes", schema.Build(), .ReadOnly,
			new (arguments, outResult, outError) => true);
		server.RegisterTool("fail", "always fails", scope SchemaBuilder().Build(), .ReadOnly,
			new (arguments, outResult, outError) =>
			{
				outError.Set("no");
				return false;
			});
		let heard = scope List<String>();
		defer ClearAndDeleteItems(heard);
		let serials = scope List<uint64>();
		server.SetToolObserver(new (report) =>
			{
				Test.Assert((report.Phase == .Finished) || (report.Phase == .Refused));
				Test.Assert(report.Arguments != null);
				Test.Assert(report.Annotations.IsReadOnly);
				Test.Assert(report.Elapsed >= TimeSpan(0));
				heard.Add(new $"{(report.Phase == .Refused) ? "refused" : "finished"}:{report.Tool}:{report.IsError ? "err" : "ok"}:{report.Arguments.ToString(.. scope .())}:{report.Result}");
				serials.Add(report.Serial);
			});

		for (let line in scope String[](
			"{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"echo\",\"arguments\":{\"message\":\"hi\"}}}",
			"{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"fail\"}}",
			// Refused before any tool ran (-32602): arguments the schema refuses, an unknown tool, no
			// name, its arguments heard. Not a tools/call at all: a ping.
			"{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/call\",\"params\":{\"name\":\"echo\",\"arguments\":{}}}",
			"{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"tools/call\",\"params\":{\"name\":\"nope\"}}",
			"{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"tools/call\",\"params\":{\"arguments\":{\"x\":1}}}",
			"{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"ping\"}"))
			delete Ask(server, line);

		Test.Assert(heard.Count == 5);
		Test.Assert(heard[0] == "finished:echo:ok:{\"message\":\"hi\"}:{}", heard[0]);
		Test.Assert(heard[1] == "finished:fail:err:{}:no", heard[1]); // no arguments read as {}
		Test.Assert(heard[2].StartsWith("refused:echo:err:{}:echo: "), heard[2]);
		Test.Assert(heard[3] == "refused:nope:err:{}:unknown tool 'nope'", heard[3]);
		Test.Assert(heard[4] == "refused::err:{\"x\":1}:tools/call requires a string 'name'", heard[4]);
		Test.Assert(serials[0] != serials[1]);
		Test.Assert((serials[2] != serials[3]) && (serials[3] != serials[4]));
		Test.Assert((serials[2] != serials[0]) && (serials[2] != serials[1]));

		// The agent is still answered -32602, the observer told or not.
		let refused = Ask(server, "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"tools/call\",\"params\":{\"name\":\"nope\"}}");
		defer delete refused;
		Test.Assert(ErrorCode(refused) == (int64)RpcError.InvalidParams);
		server.SetToolObserver(null);
		let unheard = Ask(server, "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"tools/call\",\"params\":{\"name\":\"nope\"}}");
		defer delete unheard;
		Test.Assert(ErrorCode(unheard) == (int64)RpcError.InvalidParams);
		Test.Assert(heard.Count == 6);
	}

	/// A tool's annotations say whether it changes authored data.
	[Test]
	public static void AToolsAnnotationsSayWhetherItChangesAuthoredData()
	{
		Test.Assert(ToolAnnotations.Creates.ChangesAuthoredData);
		Test.Assert(ToolAnnotations.Overwrites.ChangesAuthoredData);
		Test.Assert(ToolAnnotations.Deletes.ChangesAuthoredData);
		Test.Assert(!ToolAnnotations.ReadOnly.ChangesAuthoredData);
		Test.Assert(!ToolAnnotations.Rebuilds.ChangesAuthoredData);
		Test.Assert(!ToolAnnotations.Adjusts.ChangesAuthoredData);
	}

	/// The server keeps the client that last initialized, by its clientInfo.
	[Test]
	public static void TheServerKeepsTheClientThatLastInitialized()
	{
		let server = scope McpServer();
		Test.Assert(server.ClientName.IsEmpty);
		delete Ask(server, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-06-18\",\"clientInfo\":{\"name\":\"claude-code\",\"version\":\"2.1.0\"}}}");
		Test.Assert(server.ClientName == "claude-code");
		Test.Assert(server.ClientVersion == "2.1.0");
		// A client that names nothing replaces the last one with nobody in particular.
		delete Ask(server, "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"initialize\",\"params\":{}}");
		Test.Assert(server.ClientName.IsEmpty);
		Test.Assert(server.ClientVersion.IsEmpty);
	}

	// ---- a tool that is not finished ----

	private const String cSlowCall = "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"tools/call\",\"params\":{\"name\":\"slow\"}}";

	/// The call counter a slow tool shares with its test.
	private class SlowTool
	{
		public int Calls = 0;
		public int AnswerOnCall = 3;
	}

	/// A tool that answers on its AnswerOnCall'th entry and is not finished before that: the
	/// shape of a tool waiting on a background job, minus the job.
	private static void RegisterSlow(McpServer server, SlowTool slow)
	{
		server.RegisterTool("slow", "answers after a few re-entries", scope SchemaBuilder().Build(), .ReadOnly,
			new (arguments, outResult, outError) =>
			{
				slow.Calls++;
				if (slow.Calls < slow.AnswerOnCall)
					return .NotFinished;
				outResult.Set("calls", JsonValue.MakeNumber(slow.Calls));
				return .Answered;
			});
	}

	/// What the observer heard of one report.
	private class Heard
	{
		public uint64 Serial;
		public ToolCallPhase Phase;
		public String Tool = new .() ~ delete _;
		public bool Changes;
	}

	/// The observer hears a call that keeps running as Started once, then Finished or Abandoned,
	/// under the same serial.
	[Test]
	public static void TheObserverHearsACallThatKeepsRunningStartedThenFinishedOrAbandoned()
	{
		let server = scope McpServer();
		let slow = scope SlowTool();
		RegisterSlow(server, slow);
		server.RegisterTool("forever", "never finishes", scope SchemaBuilder().Build(), .Overwrites,
			new (arguments, outResult, outError) => ToolOutcome.NotFinished);
		let heard = scope List<Heard>();
		defer { ClearAndDeleteItems!(heard); }
		server.SetToolObserver(new (report) =>
			{
				let one = new Heard();
				one.Serial = report.Serial;
				one.Phase = report.Phase;
				one.Tool.Set(report.Tool);
				one.Changes = report.Annotations.ChangesAuthoredData;
				heard.Add(one);
			});

		let line = scope String();
		Test.Assert(server.HandleLine(cSlowCall, line) == .NotFinished);
		Test.Assert(server.HandleLine(cSlowCall, line) == .NotFinished);
		Test.Assert(server.HandleLine(cSlowCall, line) == .Answered);
		Test.Assert(heard.Count == 2);
		Test.Assert(heard[0].Phase == .Started);
		Test.Assert(heard[1].Phase == .Finished);
		Test.Assert(heard[0].Serial == heard[1].Serial);
		Test.Assert(heard[1].Tool == "slow");

		// Its caller leaves: Abandoned, under the serial it started with.
		const String cForever = "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/call\",\"params\":{\"name\":\"forever\"}}";
		line.Clear();
		Test.Assert(server.HandleLine(cForever, line, 41) == .NotFinished);
		Test.Assert(server.HandleLine(cForever, line, 41) == .NotFinished);
		server.AbandonCall(41);
		Test.Assert(heard.Count == 4);
		Test.Assert(heard[2].Phase == .Started);
		Test.Assert(heard[2].Changes);
		Test.Assert(heard[3].Phase == .Abandoned);
		Test.Assert(heard[3].Serial == heard[2].Serial);
		Test.Assert(heard[2].Serial != heard[0].Serial);
	}

	[Test]
	public static void AToolThatIsNotFinishedSaysSoUntilTheSameLineLandsItsAnswer()
	{
		let server = scope McpServer();
		let slow = scope SlowTool();
		RegisterSlow(server, slow);

		let line = scope String();
		Test.Assert(server.HandleLine(cSlowCall, line) == .NotFinished);
		Test.Assert(line.IsEmpty, "nothing to write while it waits");
		Test.Assert(server.HandleLine(cSlowCall, line) == .NotFinished);

		let response = Ask(server, cSlowCall);
		Test.Assert(response != null);
		defer delete response;
		Test.Assert(response.Get("id").AsInt() == 9);
		let result = response.Get("result");
		Test.Assert(!result.Get("isError").AsBool());
		Test.Assert(result.Get("content").At(0).Get("text").AsString().Contains("\"calls\":3"));
		Test.Assert(slow.Calls == 3);
	}

	/// What a call-aware tool keeps between entries; counts the ones deleted.
	class Ticket
	{
		public static int Deleted = 0;
		public int Number;
		public int Entries = 0;
		public ~this() { Deleted++; }
	}

	/// Each call gets a ticket on its first entry and answers it on the third: two identical
	/// calls in flight at once each come back to their own.
	private static void RegisterTicketed(McpServer server, int* issued)
	{
		server.RegisterTool("ticket", "answers its own ticket on the third entry", scope SchemaBuilder().Build(), .ReadOnly,
			new (call, arguments, outResult, outError) =>
			{
				if (!call.IsReentry)
				{
					let ticket = new Ticket();
					ticket.Number = ++*issued;
					call.State = ticket;
				}
				let ticket = (Ticket)call.State;
				if (++ticket.Entries < 3)
					return .NotFinished;
				outResult.Set("ticket", JsonValue.MakeNumber(ticket.Number));
				return .Answered;
			});
	}

	private const String cTicketCall = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"ticket\",\"arguments\":{}}}";

	/// A tool can leave the server (a plugin's, as its plugin unloads): it is no longer listed or
	/// callable, and a call to it in flight ends, its state deleted.
	[Test]
	public static void AnUnregisteredToolIsGoneFromTheListAndTheCallsItsCallsInFlightWithIt()
	{
		let server = scope McpServer();
		server.RegisterTool("echo", "echoes", scope SchemaBuilder().Build(), .ReadOnly,
			new (arguments, outResult, outError) => true);
		int issued = 0;
		RegisterTicketed(server, &issued);
		Ticket.Deleted = 0;
		Test.Assert(server.ToolCount == 2);
		let names = scope List<String>();
		defer { ClearAndDeleteItems!(names); }
		server.ToolNames(names);
		Test.Assert((names.Count == 2) && (names[0] == "echo") && (names[1] == "ticket"));
		Test.Assert(server.HasTool("echo"));

		let reply = scope String();
		Test.Assert(server.HandleLine(cTicketCall, reply, 5) == .NotFinished);
		Test.Assert(server.CallsInFlight == 1);

		Test.Assert(server.UnregisterTool("ticket"));
		Test.Assert(!server.UnregisterTool("ticket"), "gone already");
		Test.Assert(server.ToolCount == 1);
		Test.Assert(!server.HasTool("ticket"));
		Test.Assert(server.CallsInFlight == 0);
		Test.Assert(Ticket.Deleted == 1, "its state went with it");
		// Handed back, the call is to a tool there is none of.
		let again = Ask(server, cTicketCall);
		defer delete again;
		Test.Assert(again.Get("error").Get("message").AsString().Contains("unknown tool 'ticket'"));
		let listed = Ask(server, "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\"}");
		defer delete listed;
		Test.Assert(listed.Get("result").Get("tools").Count == 1);
	}

	[Test]
	public static void TwoIdenticalCallsInFlightEachKeepTheirOwnState()
	{
		let server = scope McpServer();
		int issued = 0;
		RegisterTicketed(server, &issued);
		Ticket.Deleted = 0;

		// Two callers send the very same line; the transport knows them apart (ids 101, 102).
		let reply = scope String();
		Test.Assert(server.HandleLine(cTicketCall, reply, 101) == .NotFinished);
		Test.Assert(server.HandleLine(cTicketCall, reply, 102) == .NotFinished);
		Test.Assert(issued == 2, "two calls, two tickets");
		Test.Assert(server.CallsInFlight == 2);
		// Interleaved re-entries: each call comes back to its own ticket.
		Test.Assert(server.HandleLine(cTicketCall, reply, 102) == .NotFinished);
		Test.Assert(server.HandleLine(cTicketCall, reply, 101) == .NotFinished);
		Test.Assert(server.HandleLine(cTicketCall, reply, 102) == .Answered);
		Test.Assert(reply.Contains("\\\"ticket\\\":2"), reply);
		reply.Clear();
		Test.Assert(server.HandleLine(cTicketCall, reply, 101) == .Answered);
		Test.Assert(reply.Contains("\\\"ticket\\\":1"), reply);
		Test.Assert(server.CallsInFlight == 0);
		Test.Assert(Ticket.Deleted == 2, "an answered call's state goes with it");

		// Without an id a call is known by its line, as a one-at-a-time transport re-enters it.
		reply.Clear();
		Test.Assert(server.HandleLine(cTicketCall, reply) == .NotFinished);
		Test.Assert(server.HandleLine(cTicketCall, reply) == .NotFinished);
		Test.Assert(server.HandleLine(cTicketCall, reply) == .Answered);
		Test.Assert(issued == 3, "one call across its three entries");

		// A caller that goes away: its call ends and its state is deleted, as if answered.
		Test.Assert(server.HandleLine(cTicketCall, reply, 200) == .NotFinished);
		Test.Assert(server.CallsInFlight == 1);
		server.AbandonCall(200);
		Test.Assert(server.CallsInFlight == 0);
		Test.Assert(Ticket.Deleted == 4);
		server.AbandonCall(200); // twice is nothing
	}

	[Test]
	public static void ServeReentersANotFinishedLineUntilItAnswers()
	{
		let server = scope McpServer();
		let slow = scope SlowTool();
		slow.AnswerOnCall = 4;
		RegisterSlow(server, slow);

		let transport = scope InMemoryTransport();
		transport.Push(cSlowCall);
		transport.Push("{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"ping\"}");
		McpServe.Serve(server, transport);

		// The waits wrote nothing, and the ping behind the slow call still got through.
		Test.Assert(transport.OutputCount == 2);
		Test.Assert(slow.Calls == 4, "entered once per attempt");
		let first = JsonValue.Parse(transport.Output(0));
		defer delete first;
		Test.Assert(first.Get("id").AsInt() == 9);
		Test.Assert(first.Get("result").Get("content").At(0).Get("text").AsString().Contains("\"calls\":4"));
		let second = JsonValue.Parse(transport.Output(1));
		defer delete second;
		Test.Assert(second.Get("id").AsInt() == 7);
	}

	/// A tool whose call changes the tool table (opening a project loads its plugins, which register
	/// and unregister theirs): the changes wait until it returns. Applied in place, a removal deleted
	/// the running tool and its call entry under the handler.
	[Test]
	public static void ToolsRegisteredOrRemovedByARunningToolApplyWhenItReturns()
	{
		let server = scope McpServer();
		server.RegisterTool("echo", "echoes", scope SchemaBuilder().Build(), .ReadOnly,
			new (arguments, outResult, outError) => true);
		server.RegisterTool("plugins", "swaps a plugin's tools", scope SchemaBuilder().Build(), .Rebuilds,
			new [=server] (arguments, outResult, outError) =>
			{
				let before = server.ToolCount;
				Test.Assert(server.UnregisterTool("echo"));
				for (int i < 64)
				{
					server.RegisterTool(scope String()..AppendF("added{}", i), "added", scope SchemaBuilder().Build(), .ReadOnly,
						new (a, r, e) => true);
				}
				// The table does not move until this returns, but a name answers as it will stand:
				// one queued to come is taken, one queued to go is free.
				Test.Assert(server.ToolCount == before);
				Test.Assert(server.HasTool("added0"));
				Test.Assert(!server.HasTool("echo"));
				return true;
			});
		let answer = Ask(server, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"plugins\",\"arguments\":{}}}");
		defer delete answer;
		Test.Assert(!answer.Get("result").Get("isError").AsBool());
		Test.Assert(server.HasTool("added63"));
		Test.Assert(!server.HasTool("echo"));
		Test.Assert(server.CallsInFlight == 0);

		// A tool that removes itself is answered all the same.
		server.RegisterTool("leaving", "removes itself", scope SchemaBuilder().Build(), .Rebuilds,
			new [=server] (arguments, outResult, outError) =>
			{
				server.UnregisterTool("leaving");
				return true;
			});
		let gone = Ask(server, "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"leaving\",\"arguments\":{}}}");
		defer delete gone;
		Test.Assert(gone.Get("result").Get("isError").AsBool());
		Test.Assert(!server.HasTool("leaving"));
		Test.Assert(server.CallsInFlight == 0);
	}
}
