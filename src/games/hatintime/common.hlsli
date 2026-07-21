#ifndef SRC_GAMES_HATINTIME_COMMON_HLSLI_
#define SRC_GAMES_HATINTIME_COMMON_HLSLI_

#include "./shared.h"
#include "./psycho_test24.hlsli"  // experimental PsychoV test24 tone mapper (HLSL-only)

#define TONE_MAP_TYPE_PSYCHO_TEST24 4.f

// Vanilla packed 2D strip LUT sample: 16 slices laid out horizontally, addressed in
// gamma 2.2 space, with half-texel centering and a manual lerp across the z slices.
// Byte-identical in both UberPostProcess permutations, so it lives here rather than
// being duplicated. Kept as direct tex2D addressing (rather than renodx::lut::Sample)
// so the exact vanilla packed/offset addressing is preserved.
float3 SampleColorGradingLUT(sampler s, float3 color, float size) {
  color = saturate(color);

  const float max_index = size - 1.f;
  const float slice = 1.f / size;
  const float texel_size = slice * slice;

  float z_position = color.z * max_index;
  float z_integer = floor(z_position);
  float z_fraction = z_position - z_integer;

  const float x_offset = (color.r * max_index * texel_size) + (texel_size * 0.5f);
  const float y_offset = (color.g * max_index * slice) + (slice * 0.5f);
  const float z_offset = z_integer * slice;

  float2 uv = float2(z_offset + x_offset, y_offset);

  float3 color0 = tex2D(s, uv).rgb;
  uv.x += slice;
  float3 color1 = tex2D(s, uv).rgb;

  return lerp(color0, color1, z_fraction);
}

// PsychoV test24 through the vanilla SDR LUT, in the Starfield / Wobbly Life shape:
// tone map to HDR first, compress that HDR result into the LUT's SDR domain, apply the
// vanilla grade there, then undo the compression to return to the HDR reference range.
//
// This is deliberately not the delta-reconstruction bridge the other tone mappers use.
// In that shape the LUT is addressed with renodrt::NeutralSDR(untonemapped) and the
// grade is recovered as a delta against that neutral, so the curve only ever sees a
// signal that was already flattened to SDR. Here test24 receives the full untonemapped
// scene, and the LUT is applied to its output, so saturated highlights keep their hue
// and purity through the grade instead of being rebuilt from a clipped proxy.
//
// Two-stage compression, matching Starfield:
//   1. AdaptiveD65 gamut compression pulls out-of-gamut HDR chroma inward, so the LUT
//      is not addressed with colors the SDR grade never had an opinion about.
//   2. N2 max-channel scaling brings magnitude into the LUT's [0, 1] domain.
// Both are exactly inverted after the sample. test24's own internal gamut_compression
// is left at its default: it targets the display gamut, which is a separate concern
// from getting into and out of the LUT's domain.
float3 ApplyPsychoTest24WithVanillaLUT(float3 untonemapped, sampler lut_sampler) {
  // peak = display headroom ratio (peak nits relative to diffuse white).
  float peak = max(RENODX_PEAK_WHITE_NITS / RENODX_DIFFUSE_WHITE_NITS, 1.f + 1e-3f);

  float3 psychov_hdr = renodx::tonemap::psychov::psychotm_test24(
      untonemapped,
      peak,
      RENODX_TONE_MAP_EXPOSURE,
      RENODX_TONE_MAP_HIGHLIGHTS,
      RENODX_TONE_MAP_SHADOWS,
      RENODX_TONE_MAP_CONTRAST,
      RENODX_TONE_MAP_SATURATION);  // purity_scale = Saturation slider

  // The adaptive-state magnitude cancels between the compress/decompress pair, so its
  // absolute value is arbitrary; mid gray is the conventional choice.
  float3 adaptive_state_lms = renodx::color::lms::from::BT709(float3(0.18f, 0.18f, 0.18f));
  float gamut_compression_scale = renodx::color::gamut::ComputeGamutCompressionScaleBT709AdaptiveD65(
      psychov_hdr,
      adaptive_state_lms,
      1.f);
  float3 psychov_compressed = renodx::color::gamut::GamutCompressBT709AdaptiveD65(
      psychov_hdr,
      adaptive_state_lms,
      gamut_compression_scale);

  float n2_scale = renodx::tonemap::neutwo::ComputeMaxChannelScale(psychov_compressed);
  float3 n2_sdr = psychov_compressed * n2_scale;

  float3 graded_linear = renodx::color::gamma::DecodeSafe(
      SampleColorGradingLUT(
          lut_sampler,
          renodx::color::gamma::EncodeSafe(n2_sdr, 2.2f),
          16.f),
      2.2f);
  graded_linear = lerp(n2_sdr, graded_linear, RENODX_COLOR_GRADE_STRENGTH);

  float3 graded_compressed = renodx::math::DivideSafe(
      graded_linear, n2_scale.xxx, graded_linear);
  return renodx::color::gamut::GamutDecompressBT709AdaptiveD65(
      graded_compressed,
      adaptive_state_lms,
      gamut_compression_scale);
}

// graded_sdr_color is the vanilla LUT result the caller already computed off
// renodrt::NeutralSDR(untonemapped); it feeds the stock delta bridge for every tone
// mapper except test24, which builds its own grade path above and ignores it.
float3 ApplyToneMapPass(float3 untonemapped, float3 graded_sdr_color, sampler lut_sampler) {
  if (RENODX_TONE_MAP_TYPE == TONE_MAP_TYPE_PSYCHO_TEST24) {
    return ApplyPsychoTest24WithVanillaLUT(untonemapped, lut_sampler);
  }

  return renodx::draw::ToneMapPass(untonemapped, graded_sdr_color);
}

#endif  // SRC_GAMES_HATINTIME_COMMON_HLSLI_
