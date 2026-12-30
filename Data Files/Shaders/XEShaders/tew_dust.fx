int mgeflags = 14;

// ============================================================
// Combined underwater/cave dust + volumetric fogbox
// Dust:    vtastek v0.01a, tweaked by tewlwolow
// Fogbox:  G7 & Safebox, adapted to MGEXE by tewlwolow
// ============================================================

// ---------------- shared / lua-exposed params ----------------

float time;
float3 eyepos, eyevec;
float4x4 mview;
float4x4 mproj;
float waterlevel = 0.0;

float fognearstart, fognearrange;

// -- dust params --
float3 sunpos;
float2 rcpres;
float3 fognearcol;
float fov;

// ---------------- dust controls ----------------

// Share of grid cells holding a particle (sparseness). 0 disables.
float dustAmount = 0.08;

// Multiplier on dustAmount, 0 = no particles
float dustDensity = 1.0;

// Particle size. 1.0 = the underwater shader's size.
// Keep at or below 0.45, or particles get clipped at cell edges.
float dustSize = 0.4;

// Distance between particle cells, world units
float dustCellSize = 40.0;

// Air current, world units per second
float3 dustDrift = float3(0.6, 0.4, -0.35);  // negative z = slowly settling

// Individual sway: speed and distance (keep distance below 0.15 * cell size)
float dustTimeScale = 0.12;
float dustMotionScale = 3.0;

// How far dust is visible
float dustMaxDistance = 700.0;

// Fade in close to the camera
float dustFadeStart = 20.0;
float dustFadeEnd = 80.0;

// Dust visibility / brightness
float dustOpacity = 0.24;

// How much a particle hides what is behind it, 0 = purely additive
float dustOcclusion = 0.3;

// Earthy mineral tint, applied on top of the fog colour
float3 dustEarthTint = float3(1.0, 0.91, 0.78);

// 0 = all particles equally bright, 1 = some nearly invisible
float dustOpacityVariation = 0.3;

// Swirl: neighbouring particles move together, world units
float dustSwirl = 2.5;

// Cut dust off at the water surface. Set false if dry rooms lose their dust.
bool dustStopAtWater = true;

// Light response, estimated from the surrounding screen colours
float dustLightResponse = 0.7;   // 0 = off, 1 = full
float dustLightMin = 0.35;       // brightness in darkness
float dustLightGain = 5.0;       // how quickly it brightens
float dustLightTint = 0.35;      // how much it takes on the light's colour

// Neutral fallback color used when no fog volume is nearby
float3 dustBaseColor = float3(0.85, 0.82, 0.75);

// Dust thins with height above the floor, relative to fogRadius.z
float dustHeightFalloffRange = 1.5;
float dustHeightFalloffStrength = 0.65;

// Extra particle size near the floor, 0 = none
float dustPoolingBoost = 0.5;

// -- fogbox params --
float3 fogCenter;
float3 fogRadius;
float3 fogColor;
float fogDensity;

float fogDensityScale = 0.60;

// ---------------- constants ----------------

// Static 3-layer fog stack: low/dense, mid, high/wispy
static const float LAYER_CENTER_Z_FRAC[3] = { -0.6, 0.2, 1.1 };
static const float LAYER_RADIUS_Z_SCALE[3] = { 0.6, 1.0, 1.8 };

static const float HEIGHT_FALLOFF_RATE = 0.0044;

static const float NOISE_SCALE = 0.0015;
static const float2 DRIFT_SPEED = float2(18.0, 10.0);
static const float NOISE_SAMPLE_DIST = 400.0;
static const float DRIFT_MIN = 0.8;
static const float DRIFT_MAX = 1.2;

// http://www.iryoku.com/next-generation-post-processing-in-call-of-duty-advanced-warfare
float interleavedGradientNoise(float2 vpos) {
    float3 magic = float3(0.06711056, 0.00583715, 52.9829189);
    return frac(magic.z * frac(dot(vpos, magic.xy)));
}

// ---------------- textures ----------------

texture lastshader;
texture depthframe;

sampler s0 = sampler_state { texture = <lastshader>; addressu = clamp; addressv = clamp; magfilter = point;  minfilter = point;  };
sampler s2 = sampler_state { texture = <depthframe>;  addressu = clamp; addressv = clamp; magfilter = linear; minfilter = linear; };

// ---------------- shared helpers ----------------

float4 sample0(sampler2D s, float2 t) {
    return tex2Dlod(s, float4(t, 0.0, 0.0));
}

float3 toWorld(float2 tex) {
    float3 v = float3(mview[0][2], mview[1][2], mview[2][2]);
    v += (1.0/mproj[0][0] * (2.0*tex.x-1.0)).xxx * float3(mview[0][0], mview[1][0], mview[2][0]);
    v += (-1.0/mproj[1][1] * (2.0*tex.y-1.0)).xxx * float3(mview[0][1], mview[1][1], mview[2][1]);
    return v;
}

float hash21(float2 p) {
    p = frac(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return frac(p.x * p.y);
}

float noise2D(float2 p) {
    float2 i = floor(p);
    float2 f = frac(p);
    float a = hash21(i);
    float b = hash21(i + float2(1, 0));
    float c = hash21(i + float2(0, 1));
    float d = hash21(i + float2(1, 1));
    float2 u = f * f * (3.0 - 2.0 * f);
    return lerp(lerp(a, b, u.x), lerp(c, d, u.x), u.y);
}

// ---------------- dust particles ----------------

float3 hash3(float3 p)
{
    p = frac(p * float3(0.1031, 0.1030, 0.0973));
    p += dot(p, p.yxz + 33.33);
    return frac((p.xxy + p.yxx) * p.zyx);
}

// Opacity of one particle. q is the offset across the view ray,
// px the size of a pixel there.
float dustSprite(float2 q, float3 kind, float sizeMult, float px)
{
    // mostly fine grains, a few larger ones
    float size = dustSize * sizeMult * (0.6 + 1.0 * kind.y * kind.y);
    float a = 0;

    if (kind.x < 0.66)
    {
        // Soft mote with a faint halo
        float r = max(0.8 * size, px);
        float d2 = dot(q, q) / (r * r);
        a = (exp(-2 * d2) + 0.2 * exp(-0.25 * d2)) * saturate(0.8 * size / r + 0.3);
    }
    else if (kind.x < 0.84)
    {
        // Ragged flake
        float angle = atan2(q.y, q.x);
        float r = 1.8 * size * (1 + 0.3 * sin(3 * angle + 40 * kind.z) + 0.18 * sin(5 * angle + 17 * kind.z));
        float d = length(q * float2(1, 1.6));
        // last term stops sub-pixel flakes shimmering
        a = 0.8 * (1 - smoothstep(r - px, r + px, d)) * saturate(1.8 * size / px + 0.2);
    }
    else if (kind.x < 0.90)
    {
        // Curled fibre, tapering to its ends
        float len = 6.5 * size;
        float x = q.x / len;
        float y = q.y - len * ((kind.z - 0.5) * 0.9 * x * x + 0.12 * sin(4 * x + 20 * kind.z));
        float width = 0.4 * size * saturate(1 - x * x);
        float w = max(width, px);
        a = (1 - smoothstep(0.5 * w, 1.5 * w, abs(y))) * step(abs(x), 1) * saturate(width / w + 0.15);
    }
    else
    {
        // Clump of small grains
        float r = max(0.55 * size, px);
        float2 o1 = (kind.yz - 0.5) * 6 * size;
        float2 o2 = float2(kind.z - 0.8, 0.3 - kind.y) * 5 * size;
        float3 d2 = float3(dot(q, q), dot(q - o1, q - o1), dot(q - o2, q - o2)) / (r * r);
        a = saturate(dot(exp(-1.5 * d2), float3(1, 0.8, 0.6))) * saturate(0.55 * size / r + 0.3);
    }

    return a;
}

// Total dust coverage along the ray from the camera, up to maxDist.
// Walks the world space grid cell by cell.
float dustAlong(float3 rd, float maxDist, float pixel, out float meanDist)
{
    rd = normalize(rd + 0.00001);
    float3 origin = (eyepos - dustDrift * time) / dustCellSize;
    float3 cell = floor(origin);
    float3 dir = sign(rd);
    float3 tDelta = 1 / max(abs(rd), 0.0001);
    float3 tNext = (dir * (cell - origin) + 0.5 * dir + 0.5) * tDelta;
    float range = min(maxDist, dustMaxDistance);
    if (dustStopAtWater) {
        if (eyepos.z < waterlevel)
            range = 0;
        else if (rd.z < 0)
            range = min(range, (eyepos.z - waterlevel) / -rd.z);
    }
    float distSum = 0;
    float limit = range / dustCellSize;
    float share = saturate(dustAmount * dustDensity);
    float heightRange = max(1.0, fogRadius.z * dustHeightFalloffRange);
    float entry = 0;
    float total = 0;

    [loop] for (int i = 0; i < 48; i++)
    {
        if (entry > limit || total > 0.95)
            break;

        if (hash3(cell).x < share)
        {
            float3 kind = hash3(cell + 71.7);
            float3 place = hash3(cell + 19.3);
            float3 sway = dustMotionScale / dustCellSize
                        * sin(time * dustTimeScale * (2.5 + 3.0 * place) + 6.2831853 * place.zxy);
            float3 swirl = dustSwirl / dustCellSize
                         * sin(time * 0.25 + dot(cell, float3(0.7, 0.9, 0.5)) + float3(0.0, 2.1, 4.2));
            float3 rel = cell + 0.32 + 0.36 * place + sway + swirl - origin;
            float t = dot(rel, rd);
            float dist = t * dustCellSize;

            if (t > 0 && t < limit)
            {
                float3 offset = (rd * t - rel) * dustCellSize;
                float3 axis = hash3(cell + 43.1) - 0.5;
                axis = normalize(axis - rd * dot(axis, rd) + 0.0001);
                float2 q = float2(dot(offset, axis), dot(offset, cross(rd, axis)));

                // height above the floor: bigger and brighter low down
                float worldZ = eyepos.z + rel.z * dustCellSize;
                float h = smoothstep(0.0, 1.0, saturate((worldZ - fogCenter.z) / heightRange));
                float sizeMult = 1.0 + dustPoolingBoost * (1.0 - h);
                float heightFade = 1.0 - dustHeightFalloffStrength * h;

                float fade = smoothstep(dustFadeStart, dustFadeEnd, dist)
                           * (1.0 - saturate(dist / dustMaxDistance));
                float vary = 1.0 - dustOpacityVariation * place.x;

                float a = dustSprite(q, kind, sizeMult, dist * pixel) * fade * heightFade * vary;
                float added = (1 - total) * a;
                total += added;
                distSum += added * dist;
            }
        }

        entry = min(tNext.x, min(tNext.y, tNext.z));
        float3 axisStep = step(tNext, tNext.yzx) * step(tNext, tNext.zxy);
        cell += axisStep * dir;
        tNext += axisStep * tDelta;
    }

    meanDist = distSum / max(total, 0.0001);
    return total;
}

// ---------------- fogbox: box density ----------------

// https://www.shadertoy.com/view/Ml3GR8
float boxDensity(float3 wpos, float3 wdir, float3 p, float3 r, float dbuffer, out float tNear) {
    tNear = 0.0;

    float3 d = wdir;
    float3 o = wpos - p;

    float3 m = 1.0/d;
    float3 n = m*o;
    float3 k = abs(m)*r;
    float3 ta = -n - k;
    float3 tb = -n + k;
    float tN = max(max(ta.x, ta.y), ta.z);
    float tF = min(min(tb.x, tb.y), tb.z);
    if (tN > tF || tF < 0.0) return 0.0;

    if (tF < 0.0 || tN > dbuffer) return 0.0;

    tN = max(tN, 0.0);
    tNear = tN;

    float wl = waterlevel - 5;
    float3 waterProbe = wpos + wdir * tF;
    if (wpos.z > wl && waterProbe.z < wl)
        tF = (1.0 - (wl-waterProbe.z) / (wpos.z-waterProbe.z)) * tF;

    tF = min(tF, dbuffer);

    o += tN*d; tF = tF-tN; tN = 0.0;

    float3 a = 1.0-(o*o)/(r*r);
    float3 b = -2.0*(o*d)/(r*r);
    float3 c = -(d*d)/(r*r);

    float t1 = tF;
    float t2 = t1*t1;
    float t3 = t2*t1;
    float t4 = t2*t2;
    float t5 = t2*t3;
    float t6 = t3*t3;
    float t7 = t3*t4;

    float f = (t1/1.0) * (a.x*a.y*a.z)
            + (t2/2.0) * (a.x*a.y*b.z + a.x*b.y*a.z + b.x*a.y*a.z)
            + (t3/3.0) * (a.x*a.y*c.z + a.x*b.y*b.z + a.x*c.y*a.z + b.x*a.y*b.z + b.x*b.y*a.z + c.x*a.y*a.z)
            + (t4/4.0) * (a.x*b.y*c.z + a.x*c.y*b.z + b.x*a.y*c.z + b.x*b.y*b.z + b.x*c.y*a.z + c.x*a.y*b.z + c.x*b.y*a.z)
            + (t5/5.0) * (a.x*c.y*c.z + b.x*b.y*c.z + b.x*c.y*b.z + c.x*a.y*c.z + c.x*b.y*b.z + c.x*c.y*a.z)
            + (t6/6.0) * (b.x*c.y*c.z + c.x*b.y*c.z + c.x*c.y*b.z)
            + (t7/7.0) * (c.x*c.y*c.z);

    return f * fogDensityScale;
}

// Fog between the camera and tMax: returns the light the fog adds,
// trans is how much of what lies behind still shows.
float3 fogAlong(float3 pos, float3 dir, float tMax, out float trans) {
    float3 added = 0;
    trans = 1;

    if (fogDensity > 0.0) {
        float sampleStep = NOISE_SAMPLE_DIST / length(dir);

        [unroll]
        for (int i = 0; i < 3; i++) {
            float3 center = fogCenter;
            center.z += LAYER_CENTER_Z_FRAC[i] * fogRadius.z;

            float3 radius = fogRadius;
            radius.z *= LAYER_RADIUS_Z_SCALE[i];

            float tNear;
            float density = boxDensity(pos, dir, center, radius, tMax, tNear);
            if (density > 0.0) {
                float fogScalar = 1.0 / sqrt(dot(radius, radius));
                density = density * fogScalar * fogDensity;

                float heightAboveBase = max(0.0, center.z - fogCenter.z);
                density *= exp(-heightAboveBase * HEIGHT_FALLOFF_RATE);

                // sampled out along the ray, so patches form around you
                float3 samplePos = pos + dir * (tNear + sampleStep);
                float2 driftUV = (samplePos.xy + time * DRIFT_SPEED) * NOISE_SCALE;
                density *= lerp(DRIFT_MIN, DRIFT_MAX, noise2D(driftUV));

                float e = exp(-0.5 * density);
                added = lerp(fogColor * fogColor, added, e);
                trans *= e;
            }
        }
    }

    return added;
}

// Average colour of the screen around this pixel, linear
float3 nearbyLight(float2 tex) {
    float3 sum = 0;

    [unroll]
    for (int i = 0; i < 8; i++) {
        float angle = 0.7853982 * i;
        float radius = (i % 2 == 0) ? 0.05 : 0.12;
        sum += pow(sample0(s0, tex + radius * float2(cos(angle), sin(angle))).rgb, 2.2);
    }

    return sum / 8.0;
}

// ---------------- combined pass ----------------

float4 dustfog(float2 tex : TEXCOORD0, float2 vpos : VPOS) : COLOR0 {

    float4 scenecol = sample0(s0, tex);
    float3 v = toWorld(tex);           // un-normalized world ray
    float depth = sample0(s2, tex).r;

    // ================= DUST PASS =================
    // Tint dust to match the fog volume, neutral when there is no fog
    float3 dustTint = lerp(dustBaseColor, fogColor, saturate(fogDensity)) * dustEarthTint;
    float3 dustTintLinear = dustTint * dustTint;

    float meanDist;
    float coverage = dustAlong(v, depth * length(v), 2.0 * rcpres.x / mproj[0][0], meanDist);

    // Scene with fog up to the wall
    float sceneTrans;
    float3 sceneFog = fogAlong(eyepos, v, depth, sceneTrans);
    float3 color = pow(scenecol.rgb, 2.2) * sceneTrans + sceneFog;

    // Dust with fog only up to its own distance
    if (coverage > 0.0) {
        float3 light = nearbyLight(tex);
        float lum = dot(light, float3(0.2126, 0.7152, 0.0722));
        float brightness = lerp(1.0, min(dustLightMin + lum * dustLightGain, 2.0), dustLightResponse);
        float3 hue = lerp(1.0, clamp(light / max(lum, 0.001), 0.0, 2.0), dustLightTint * saturate(lum * 20.0));
        float3 dustColor = dustTintLinear * hue * brightness;

        float dustTrans;
        float3 dustFog = fogAlong(eyepos, v, meanDist / length(v), dustTrans);

        color = color * (1.0 - coverage * dustOcclusion)
              + coverage * (dustOcclusion * dustFog + dustOpacity * dustTrans * dustColor);
    }

    // linear -> gamma
    color = pow(color, 1.0/2.2);

    // dithering
    color += (interleavedGradientNoise(vpos) - 0.5) / 128.0;

    return float4(color, 1.0);
}

technique T0 < string MGEinterface = "MGE XE 0"; string category = "atmosphere"; >
{
    pass { PixelShader = compile ps_3_0 dustfog(); }
}
