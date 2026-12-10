using System;

namespace Sedulous.Core;

/// Why an operation failed.
///
/// Beef already has Result<T, TErr>, so a status is Result<void, ErrorCode> and success is
/// the Ok case rather than an enum member: the enum names failures only.
[Scriptable(.AllPublic)]
enum ErrorCode
{
	Unknown,
	InvalidArgument,
	OutOfRange,
	OutOfMemory,
	NotFound,
	NotSupported,
	AlreadyExists,
	Internal,
	/// Told to stop through its CancelToken, and stopped.
	Cancelled,
	/// No longer matches what it serves (a swap chain its surface outgrew): make it again.
	OutOfDate,
	/// What it needs is not here (a plugin not loaded): not done, and no fault of its own.
	Unavailable,
	/// Where it would write is read-only (a plugin's content in a distribution): nothing written.
	ReadOnly
}
