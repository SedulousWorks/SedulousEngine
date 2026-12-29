// Lesson 12: Cloak. A surface you see by what it does to the world behind it.
//
// Builds on lesson 4. New here: the third kind of surface, `// surface: distortion`. It lights
// nothing and has no colour: Surface() writes surface.distortion, how far to move the picture
// behind it, in world units along the surface (x along its tangent, y along its bitangent). The
// engine adds every distortion on screen together and bends the picture once, after the blended
// pass. Its MATERIAL must be set to Distortion on the material page (Blend Mode): the engine
// refuses a Distortion material on any other kind of shader, and this shader on any other blend.
// A float property named DistortionStrength scales the whole offset, so the material page has one
// slider for how strong it is; alpha fades it.
// surface: distortion

properties
{
    float   DistortionStrength = 0.12 [0, 0.5]; // how far, in world units, at the strongest
    float   Speed     = 0.25 [0, 2];            // how fast the ripple drifts
    float   Tiling    = 2    [0.25, 8];
    float   RimPower  = 1.5  [0.5, 6];          // how much more it bends at the silhouette
    Texture Pattern;                            // grey cloud noise
    Sampler MainSampler;
}

void Surface(SurfaceInput input, inout SurfaceOutput surface)
{
    // Two reads of one noise, drifting different ways, make the two directions of the offset.
    // Each is 0 to 1, so 2n - 1 turns it into -1 to 1 about nought.
    float2 uv = input.uv * Tiling;
    float across = Pattern.Sample(MainSampler, uv + float2(Time() * Speed, 0.0)).r;
    float up     = Pattern.Sample(MainSampler, uv * 1.3 + float2(0.0, -Time() * Speed)).r;
    float2 ripple = float2(across, up) * 2.0 - 1.0;

    // Light bends most where it grazes the surface: weak face-on, strong at the silhouette, so
    // the outline shows and the middle stays clear.
    float facing = saturate(dot(input.normal, input.viewDir));
    float rim = pow(1.0 - facing, RimPower);

    surface.distortion = ripple * (0.25 + 0.75 * rim);
}
