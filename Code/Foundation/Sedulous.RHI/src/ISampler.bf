namespace Sedulous.RHI;

/// A backend's texture sampler (filtering, addressing, comparison).
///
/// It lives in its device's table: everything outside the backend names it by SamplerHandle.
interface ISampler
{
	SamplerDesc Desc { get; }
}
