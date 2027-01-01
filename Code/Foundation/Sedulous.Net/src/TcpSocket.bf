using System;
using System.Net;

namespace Sedulous.Net;

/// A connected TCP stream: a client connection, or one a listener accepted.
///
/// For the HTTP, WebSocket and debugger transports, NOT for the UDP game transport. IPv4
/// only.
class TcpSocket
{
	private Socket mSocket = new .() ~ delete _;
	private bool mConnectFailed = false;
	private bool mConnecting = false;

	/// An unconnected socket. Connect fills one in.
	public this() {}

	/// Adopts an already connected socket, taking OWNERSHIP of it.
	public this(Socket adopted)
	{
		delete mSocket;
		mSocket = adopted;
	}

	public ~this()
	{
		mSocket.Close();
	}

	/// Starts a connect to a host and port and returns without waiting for its answer: poll
	/// ConnectStatus until it settles. A game dials from its main thread, and a connect that
	/// waited would stand the game still, seconds for a refusing port on Windows and twenty and
	/// more for an address that never answers. The host may be a dotted quad or a name; THE NAME
	/// LOOKUP STILL BLOCKS, so this belongs at a connect edge rather than in a frame.
	///
	/// Not open when the host does not resolve or the connect fails at once.
	public static TcpSocket Connect(StringView host, uint16 port)
	{
		let result = new TcpSocket();
		if (!NetAddress.ResolveHostIPv4(host, let ip))
		{
			result.mConnectFailed = true;
			return result;
		}

		Socket.Init();
		let handle = Socket.[Friend]socket((int32)Socket.AF_INET, (int32)Socket.SOCK_STREAM, (int32)Socket.IPPROTO_TCP);
		if (handle == Socket.INVALID_SOCKET)
		{
			result.mConnectFailed = true;
			return result;
		}
		result.mSocket.[Friend]mHandle = handle;
		SocketInheritance.KeepFromChildren(result.mSocket);
		result.mSocket.Blocking = false;

		Socket.SockAddr_in address = default;
		address.sin_family = (int16)Socket.AF_INET;
		address.sin_port = (uint16)Socket.htons((int16)port);
		address.sin_addr = .((uint8)(ip >> 24), (uint8)(ip >> 16), (uint8)(ip >> 8), (uint8)ip);
		if (Socket.[Friend]connect(handle, &address, sizeof(Socket.SockAddr_in)) == Socket.SOCKET_ERROR)
		{
			let error = Socket.[Friend]GetLastError();
			if ((error != .InProgress) && (error != .WouldBlock))
			{
				result.mSocket.Close();
				result.mConnectFailed = true;
				return result;
			}
			result.mConnecting = true;
		}
		else
			result.mSocket.[Friend]mIsConnected = true;
		return result;
	}

	public bool IsOpen => mSocket.IsOpen;

	/// One when connected, nought while still connecting, minus one when it failed.
	public int32 ConnectStatus
	{
		get
		{
			if (mConnectFailed)
				return -1;
			if (!mSocket.IsOpen)
				return -1;
			if (mConnecting)
				return Settle();
			return mSocket.IsConnected ? 1 : 0;
		}
	}

	/// Asks, without waiting, whether the connect has settled, and keeps what it learns.
	private int32 Settle()
	{
		let handle = mSocket.NativeSocket;
#if BF_PLATFORM_WINDOWS
		// Windows reports a failed connect in the exception set; its poll once missed it.
		Socket.FDSet writable = default;
		writable.Add(handle);
		Socket.FDSet failed = default;
		failed.Add(handle);
		let ready = Socket.Select(null, &writable, &failed, (int)0);
		if (ready == 0)
			return 0;
		if ((ready < 0) || failed.IsSet(handle))
			return Fail();
		if (!writable.IsSet(handle))
			return 0;
#else
		var poll = Socket.PollFD(handle, .Out);
		let ready = Socket.Poll(&poll, 1, 0);
		if (ready == 0)
			return 0;
		if ((ready < 0) || ((poll.revents & (.Error | .Hangup)) != 0))
			return Fail();
		if ((poll.revents & .Out) == 0)
			return 0;
#endif
		int32 error = 0;
		int32 length = sizeof(int32);
		if ((getsockopt(handle, (int32)Socket.SOL_SOCKET, cSoError, &error, &length) != 0) || (error != 0))
			return Fail();
		mConnecting = false;
		mSocket.[Friend]mIsConnected = true;
		return 1;
	}

	private int32 Fail()
	{
		mConnecting = false;
		mConnectFailed = true;
		return -1;
	}

#if BF_PLATFORM_WINDOWS || BF_PLATFORM_MACOS || BF_PLATFORM_IOS
	private const int32 cSoError = 0x1007;
#else
	private const int32 cSoError = 4;
#endif

	/// corlib never reads a socket's pending error, which is how a connect that settled says
	/// whether it failed.
	[CLink, CallingConvention(.Stdcall)]
	private static extern int32 getsockopt(Socket.HSocket socket, int32 level, int32 name, void* value, int32* length);

	/// Bytes sent, which MAY BE FEWER than asked for; nought means try again, and minus one
	/// means the peer is gone.
	public int64 Send(Span<uint8> data)
	{
		if (!mSocket.IsOpen)
			return -1;
		switch (mSocket.Send(data.Ptr, data.Length))
		{
		case .Ok(let sent): return (int64)sent;
		// The send buffer is full, which is BACKPRESSURE and not a failure. Reporting it as
		// an error would make a caller abandon a live connection.
		case .Err(.WouldBlock): return 0;
		case .Err: return -1;
		}
	}

	/// Bytes read; nought means nothing yet, and minus one means closed.
	public int64 Receive(Span<uint8> outData)
	{
		if (!mSocket.IsOpen)
			return -1;
		switch (mSocket.Recv(outData.Ptr, outData.Length))
		{
		case .Ok(let received): return (int64)received;
		// NOTHING YET is not the same as GONE, and the whole non blocking model rests on the
		// difference: a caller that cannot tell them apart drops every live connection on its
		// first quiet read.
		case .Err(.WouldBlock): return 0;
		case .Err: return -1;
		}
	}

	public void Close() => mSocket.Close();

	/// The socket underneath, for a caller that needs to poll several at once.
	public Socket Handle => mSocket;
}
