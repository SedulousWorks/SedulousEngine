namespace Sedulous.RHI;

/// Colour and alpha blending, which are configured independently.
struct BlendState
{
	public BlendComponent Color = .();
	public BlendComponent Alpha = .();

	public this() {}

	public this(BlendComponent color, BlendComponent alpha)
	{
		Color = color; Alpha = alpha;
	}

	/// Ordinary alpha blending: srcAlpha times source, plus one minus srcAlpha times what
	/// is there.
	public static BlendState AlphaBlend => .(
		.(.SrcAlpha, .OneMinusSrcAlpha, .Add),
		.(.One, .OneMinusSrcAlpha, .Add));

	/// For source whose colour is already multiplied by its alpha, which composites
	/// correctly through intermediate targets where straight alpha does not.
	public static BlendState PremultipliedAlpha => .(
		.(.One, .OneMinusSrcAlpha, .Add),
		.(.One, .OneMinusSrcAlpha, .Add));

	/// Accumulate, as the bloom upsample chain does.
	public static BlendState Additive => .(
		.(.One, .One, .Add),
		.(.One, .One, .Add));

	/// Adds the source weighted by its alpha, the way additive particles and materials glow: clear
	/// texels add nothing, and fading the alpha fades the glow rather than only darkening its
	/// colour. The alpha channel accumulates as Additive's does.
	public static BlendState AlphaAdditive => .(
		.(.SrcAlpha, .One, .Add),
		.(.One, .One, .Add));

	/// Colour adds and alpha keeps the larger: what a distortion's offsets need, which sum in any
	/// order while the alpha keeps the nearest drawing surface's reverse Z depth.
	public static BlendState AdditiveMaxAlpha => .(
		.(.One, .One, .Add),
		.(.One, .One, .Max));

	public static BlendState Multiply => .(
		.(.Dst, .Zero, .Add),
		.(.DstAlpha, .Zero, .Add));
}
