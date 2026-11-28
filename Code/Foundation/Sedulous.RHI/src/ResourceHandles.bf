using Sedulous.Core;

namespace Sedulous.RHI;

// The handles that name a device's resources: a slot and a generation, stale once the resource is
// destroyed, and failing on another device. The tags make each kind a type of its own.

struct BufferTag
{
}

struct TextureTag
{
}

struct TextureViewTag
{
}

struct SamplerTag
{
}

/// Names a device's buffer.
typealias BufferHandle = Handle<BufferTag>;
/// Names a device's texture.
typealias TextureHandle = Handle<TextureTag>;
/// Names a device's texture view.
typealias TextureViewHandle = Handle<TextureViewTag>;
/// Names a device's sampler.
typealias SamplerHandle = Handle<SamplerTag>;
