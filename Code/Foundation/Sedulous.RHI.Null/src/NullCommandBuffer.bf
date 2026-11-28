using Sedulous.RHI;

namespace Sedulous.RHI.Null;

class NullCommandBuffer : ICommandBuffer
{
	/// From its encoder's Finish; ended when it is submitted.
	public SubmissionTracker.Recording Recording;
}
