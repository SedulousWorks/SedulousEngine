using Sedulous.Core;

namespace Sedulous.RenderGraph;

struct RGResourceTag
{
}

/// A handle to a graph resource, either a texture or a buffer: stale once the graph recycles the
/// resource, so a handle kept from an earlier frame never reaches what took its slot, and another
/// graph's fails here.
typealias RGHandle = Handle<RGResourceTag>;
