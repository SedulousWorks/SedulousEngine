using System;

namespace Sedulous.Resource;

/// The application's current resource manager, which it offers its subsystems on their manager
/// (RegisterService): a getter, since the manager changes with the project. It answers null
/// between projects.
class ApplicationResources
{
	public delegate ResourceManager() Current ~ delete _;

	/// The manager now, or null: none, or no getter.
	public ResourceManager Get() => (Current != null) ? Current() : null;
}
