using System;
using Sedulous.Core;
using Sedulous.Core.IO;
using Sedulous.Core.Logging;
using Sedulous.Json;
using Sedulous.Mcp;
using Sedulous.Mcp.Http;
using Sedulous.Pipeline.Core;
using Sedulous.Pipeline.Importer;
using Sedulous.Editor.Core;
using Sedulous.Editor.Project;
using Sedulous.Editor.Mcp;

namespace Sedulous.Editor.App;

/// What EditorMcpHost.Start binds and writes.
struct EditorMcpHostConfig
{
	/// Nought lets the operating system choose (tests); the preference's port otherwise.
	public uint16 Port = 0;
	/// The bearer secret; the transport refuses to serve without one. BORROWED.
	public StringView Token = default;
	/// Where mcp-token is written for a local agent; empty writes it nowhere. BORROWED.
	public StringView TokenFileDirectory = default;
}

/// The editor's MCP host. It serves the engine surface every host serves (EngineTools,
/// pointed at the editor's LIVE project: one content database, one writer) plus this host's
/// own host_info, over localhost HTTP and SSE behind a bearer token, and is pumped ONCE PER
/// FRAME on the main thread, so a tool may touch anything the editor owns. It lives for one
/// open project, or for the project manager with none (the project's tools then refuse, as the
/// stdio host's do before project_open): the application starts it once the project's services
/// are up and stops it before they go. The token is also written to a file beside the editor's settings, so a
/// local agent configures itself.
class EditorMcpHost
{
	/// The token file's name under EditorMcpHostConfig.TokenFileDirectory.
	public const String cTokenFileName = "mcp-token";

	private McpServer mServer = new .() ~ delete _;
	private McpHttpHost mHttp ~ delete _;
	private ProjectSession mSession;

	/// Told of each tools/call as it starts running, finishes or is abandoned, so the application
	/// can show the agent's activity. Owned.
	public delegate void(ToolCallReport report) OnCall ~ delete _;
	/// What the editor shows, for host_info: "projectManager" or "editor". Null: the project
	/// manager without a project, the editor with one. Owned.
	public delegate void(String outScreen) Screen ~ delete _;

	/// Registers the shared engine surface over the session (pointed at the editor's live
	/// project), this host's host_info, and every domain's MCP tool contribution on the context
	/// (what the scene editor and the like serve over the live editor); the operations are how
	/// this host runs the cook, import and export behind their tools. Every reference must
	/// outlive the host: the application owns them all for the project's life.
	public this(EditorContext context, ProjectSession session, EditorLogBuffer logBuffer, BuilderRegistry builders,
		ImporterRegistry importers, EngineToolPaths paths, IProjectOperations operations, StringView buildStamp)
	{
		mHttp = new .(mServer);
		mSession = session;
		// Distinct from the stdio host's "engine-mcp": an agent talking to both tells them apart.
		mServer.SetServerInfo("engine-editor-mcp", Sedulous.Engine.Project.EngineVersion.Display);
		EngineTools.Register(mServer, mSession, builders, importers, context.Creators, logBuffer, paths, operations);
		context.ApplyMcpToolContributions(mServer); // the domains' live tools
		// An agent's write over a source asset is a change made outside its page, like an apply
		// to prefab: the open pages editing it are told and refresh by their own rule (a clean
		// page reloads, a dirty one warns and keeps its edits).
		delete mSession.OnAssetWritten;
		mSession.OnAssetWritten = new (assetId) => { context.NotifyAssetExternallyModified(assetId); };
		delete mSession.OnSettingsChanged;
		mSession.OnSettingsChanged = new () => { context.NotifyProjectSettingsChanged(); };
		// A Game tab's run holds play in editor's saves until it stops: the save tools wait for it.
		delete mSession.SavesInUse;
		mSession.SavesInUse = new () => GameRunPages.AnyHoldsPlaySaves(context);
		McpHostInfo.Register(mServer, buildStamp,
			new (outState) =>
			{
				outState.Set("kind", JsonValue.MakeString("editor"));
				let project = mSession.Project;
				let screen = scope String();
				if (Screen != null)
					Screen(screen);
				else
					screen.Append((project == null) ? "projectManager" : "editor");
				outState.Set("screen", JsonValue.MakeString(screen));
				outState.Set("projectOpen", JsonValue.MakeBool(project != null));
				if (project != null)
				{
					outState.Set("projectName", JsonValue.MakeString(project.Name));
					outState.Set("projectDirectory", JsonValue.MakeString(project.Directory));
				}
			});
		mServer.SetToolObserver(new (report) =>
			{
				if (OnCall != null)
					OnCall(report);
			});
	}

	public ~this()
	{
		Stop();
		// The session outlives this host; what it announces to must not.
		DeleteAndNullify!(mSession.OnAssetWritten);
		DeleteAndNullify!(mSession.OnSettingsChanged);
		DeleteAndNullify!(mSession.SavesInUse);
	}

	public bool IsRunning => mHttp.IsRunning;
	public uint16 BoundPort => mHttp.BoundPort;
	/// An agent is waiting on a tool that is not finished: keep pumping.
	public bool HasPendingRequest => mHttp.HasPendingRequest;
	public McpServer Server => mServer;

	/// Binds the port and writes the token file. False when the port is taken (another
	/// editor, most likely) or the token is empty; the host then serves nothing.
	public bool Start(EditorMcpHostConfig config)
	{
		McpHttpConfig http = .();
		http.Port = config.Port;
		http.Token = config.Token;
		if (!mHttp.Start(http))
			return false;
		if (!config.TokenFileDirectory.IsEmpty)
		{
			// Beside the settings file, readable by the user alone: a local agent of the user's
			// reads the secret instead of the user pasting it, and no other account can.
			CreateDirectory(config.TokenFileDirectory);
			let path = PathJoin(config.TokenFileDirectory, cTokenFileName, .. scope .());
			if (WriteFileAtomic(path, .((uint8*)config.Token.Ptr, config.Token.Length), .OwnerOnly) case .Err)
				GlobalLog(.Warning, scope $"MCP: the token file could not be written under '{config.TokenFileDirectory}', agents must take the token from Preferences");
		}
		return true;
	}

	public void Stop() => mHttp.Stop();
	/// Stops, answering each call still waiting with an error that gives `why`.
	public void Stop(StringView why) => mHttp.Stop(why);

	/// One pump of the transport: answers a waiting call, re-enters a not finished one. Once
	/// per frame, on the main thread.
	public void Pump() => mHttp.Pump();
}
