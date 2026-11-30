using Sedulous.Core;

namespace Sedulous.Navigation;

struct NavigationAgentTag
{
}

/// An agent in a NavigationCrowd: stale once removed, so a kept copy never names the agent the
/// crowd puts in its place next.
typealias NavigationAgentId = Handle<NavigationAgentTag>;
