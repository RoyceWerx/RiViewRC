#version 460 core

#include <flutter/runtime_effect.glsl>

// RiViewRC Impeller GPU AR Path Ribbon Fragment Shader
// Renders inside the projected path polygon clip:
//   - Perspective distance-fog fade & subtle volumetric ribbon fill
//   - Speed-matched perspective-foreshortened flowing V-chevrons
//   - Perspective-flat transverse asphalt slowdown floor bar + gradient skirt
//   - Strict Night Stealth zero-bloom cap when uNightStealth > 0.5

uniform vec2 uResolution;
uniform vec4 uColor;
uniform float uScrollPhase;
uniform float uAlphaScale;
uniform float uNightStealth;
uniform float uSlowdownY;
uniform float uSlowdownActive;
uniform float uSlowdownWarmth;
uniform float uTopY;
uniform float uBottomY;
uniform float uCenterX;
uniform float uHalfWidth;

out vec4 fragColor;

void main() {
  vec2 fragCoord = FlutterFragCoord().xy;

  float spanY = max(1.0, uBottomY - uTopY);
  // Perspective depth: 0.0 at far horizon tip, 1.0 at bottom near ego bumper
  float t = clamp((fragCoord.y - uTopY) / spanY, 0.0, 1.0);

  // Normalized lateral coordinate across the tapered perspective ribbon
  float localHalfW = max(8.0, uHalfWidth * mix(0.14, 1.0, pow(t, 1.25)));
  float uLat = clamp((fragCoord.x - uCenterX) / localHalfW, -1.5, 1.5);
  float absLat = abs(uLat);

  // Smooth distance-fog fade near horizon + gentle bottom fade near bumper
  float horizonFog = smoothstep(0.0, 0.30, t);
  float bottomSoft = 1.0 - smoothstep(0.94, 1.0, t) * 0.25;
  // Soft anti-aliased edge feathering + crisp edge rails
  float edgeFeather = 1.0 - smoothstep(0.84, 1.05, absLat);
  float edgeRail = smoothstep(0.76, 0.90, absLat) * (1.0 - smoothstep(0.93, 1.04, absLat));

  // Base volumetric fill alpha (strictly capped in Night Stealth)
  float baseAlpha = uColor.a * uAlphaScale * horizonFog * bottomSoft * edgeFeather;
  if (uNightStealth > 0.5) {
    baseAlpha = min(baseAlpha, 0.08);
  }

  // Subtle center sheen (disabled in Night Stealth for zero glare/bloom)
  float sheen = (1.0 - uNightStealth) * (1.0 - smoothstep(0.0, 0.7, absLat)) * 0.14 * t;
  vec3 rgb = uColor.rgb + vec3(sheen);

  // Subtle rail accent along left/right borders
  float railAlpha = edgeRail * horizonFog * uAlphaScale * (uNightStealth > 0.5 ? 0.16 : 0.42);
  vec3 railRgb = mix(uColor.rgb, vec3(0.88, 0.98, 1.0), uNightStealth > 0.5 ? 0.15 : 0.45);

  // Perspective-foreshortened flowing V-chevrons driven by uScrollPhase
  float perspDist = 1.45 / (t + 0.18);
  float chevronField = fract(perspDist - uScrollPhase - absLat * 0.28);
  float chevronLine = smoothstep(0.0, 0.09, chevronField) * (1.0 - smoothstep(0.09, 0.24, chevronField));
  float chevronMask = smoothstep(0.14, 0.34, t) * (1.0 - smoothstep(0.88, 0.98, t)) * (1.0 - smoothstep(0.62, 0.85, absLat));
  float chevronAlpha = chevronLine * chevronMask * uAlphaScale * (uNightStealth > 0.5 ? 0.14 : 0.34);
  if (uNightStealth > 0.5) {
    chevronAlpha = min(chevronAlpha, 0.18);
  }
  vec3 chevronRgb = mix(uColor.rgb, vec3(1.0), uNightStealth > 0.5 ? 0.20 : 0.55);

  // Compose ribbon + rails + chevrons
  float outAlpha = clamp(baseAlpha + railAlpha + chevronAlpha, 0.0, 1.0);
  vec3 outRgb = rgb * baseAlpha + railRgb * railAlpha + chevronRgb * chevronAlpha;

  // Perspective-flat transverse asphalt slowdown floor bar + trailing skirt
  if (uSlowdownActive > 0.5) {
    float dy = fragCoord.y - uSlowdownY;
    float barCore = 1.0 - smoothstep(1.2, 3.6, abs(dy));
    float skirt = smoothstep(0.0, 3.0, dy) * (1.0 - smoothstep(3.0, 44.0, dy));

    vec3 calmBar = vec3(0.133, 0.827, 0.933);
    vec3 warmBar = vec3(0.961, 0.620, 0.043);
    vec3 tightBar = vec3(1.000, 0.353, 0.212);
    vec3 barRgb = mix(calmBar, mix(warmBar, tightBar, uSlowdownWarmth), clamp(uSlowdownWarmth * 1.25, 0.0, 1.0));

    float barAlphaCap = uNightStealth > 0.5 ? 0.42 : 0.88;
    float skirtAlphaCap = uNightStealth > 0.5 ? 0.07 : 0.16;
    float barA = barCore * barAlphaCap * edgeFeather;
    float skirtA = skirt * skirtAlphaCap * edgeFeather;
    float haloA = (1.0 - uNightStealth) * (1.0 - smoothstep(2.0, 9.0, abs(dy))) * 0.18 * edgeFeather;

    outRgb += barRgb * (barA + skirtA + haloA);
    outAlpha = clamp(outAlpha + barA + skirtA + haloA, 0.0, 1.0);
  }

  // Premultiplied alpha output for Flutter RuntimeEffect
  vec3 finalRgb = outAlpha > 1e-4 ? clamp(outRgb / outAlpha, 0.0, 1.0) : vec3(0.0);
  fragColor = vec4(finalRgb * outAlpha, outAlpha);
}
