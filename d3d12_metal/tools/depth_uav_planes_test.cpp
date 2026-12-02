// Test of src/depth_uav_planes.h: which barriers copy which layers and planes of a depth-stencil texture's UAV planes,
// which UAV views get a plane, and the copy kind. No GPU, no game; runs on any host.
// Build and run: d3d12_metal/tools/depth_uav_planes_test.sh
#include "depth_uav_planes.h"

#include <cstdio>

namespace {

namespace dup = leonida::depth_uav_planes;

int failures = 0;
void check(bool ok, const char* what) {
    std::printf("%s %s\n", ok ? "PASS" : "FAIL", what);
    if (!ok) ++failures;
}
bool same(const dup::Span& s, std::uint32_t first, std::uint32_t count, unsigned planes) {
    return s.first == first && s.count == count && s.planes == planes;
}

// D3D12CalcSubresource
constexpr std::uint32_t sub(std::uint32_t mip, std::uint32_t layer, std::uint32_t plane, std::uint32_t mips,
                            std::uint32_t layers) {
    return mip + layer * mips + plane * mips * layers;
}

constexpr std::uint32_t dxgi_d32_float = 40, dxgi_d24_unorm_s8_uint = 45, dxgi_d32_float_s8x24_uint = 20,
                        dxgi_r16_uint = 57, dxgi_r32_uint = 42;

void legacy_index() {
    // A one-layer, one-mip D16 shadow map: index 0 is its depth.
    check(same(dup::span_of_index(0, 1, 1), 0, 1, 1), "index 0 of a 1x1 texture: layer 0, depth");
    // Every subresource: all layers, both planes.
    check(same(dup::span_of_index(dup::all_subresources, 3, 6), 0, ~0u, 3), "all subresources: every layer, both planes");
    // A 6-layer array with 1 mip: layer 4 depth, layer 4 stencil.
    check(same(dup::span_of_index(sub(0, 4, 0, 1, 6), 1, 6), 4, 1, 1), "6 layers: layer 4 depth");
    check(same(dup::span_of_index(sub(0, 4, 1, 1, 6), 1, 6), 4, 1, 2), "6 layers: layer 4 stencil");
    // 3 mips, 4 layers: only mip 0 of each layer and plane has a plane texture.
    for (std::uint32_t plane = 0; plane < 2; ++plane)
        for (std::uint32_t layer = 0; layer < 4; ++layer)
            for (std::uint32_t mip = 0; mip < 3; ++mip) {
                const dup::Span s = dup::span_of_index(sub(mip, layer, plane, 3, 4), 3, 4);
                if (mip ? s.count != 0 || s.planes != 0 : !same(s, layer, 1, 1u << plane)) {
                    std::printf("  mip %u layer %u plane %u -> first %u count %u planes %u\n", mip, layer, plane,
                                s.first, s.count, s.planes);
                    check(false, "3 mips x 4 layers x 2 planes: mip 0 maps to (layer, plane), other mips to nothing");
                    return;
                }
            }
    check(true, "3 mips x 4 layers x 2 planes: mip 0 maps to (layer, plane), other mips to nothing");
    // Past plane 1 there is no plane (the old code took any such index for the stencil).
    check(dup::span_of_index(sub(0, 0, 2, 1, 4), 1, 4).planes == 0, "an index past plane 1 names no plane");
    // A binding that reports 0 mips or layers is treated as 1.
    check(same(dup::span_of_index(1, 0, 0), 0, 1, 2), "0 mips / 0 layers read as 1: index 1 is the stencil");
}

void enhanced_range() {
    check(same(dup::span_of_mips(0, 0, 1, 0, 1), 0, 1, 1), "mips 0+1, layer 0, plane 0: depth");
    check(same(dup::span_of_mips(0, 2, 3, 0, 2), 2, 3, 3), "layers 2+3, planes 0+2: both");
    check(same(dup::span_of_mips(0, 0, 6, 1, 1), 0, 6, 2), "plane 1 alone: stencil");
    check(dup::span_of_mips(1, 0, 6, 0, 2).planes == 0 && dup::span_of_mips(1, 0, 6, 0, 2).count == 0,
          "a range from mip 1 does not reach the planes (mip 0 only)");
    check(dup::span_of_mips(0, 0, 1, 0, 0).planes == 0, "no planes in the range: nothing");
    // first_plane + plane_count past 2^32: the 32-bit sum wrapped to 0 and dropped the stencil.
    check(same(dup::span_of_mips(0, 0, 1, 1, 0xffffffffu), 0, 1, 2), "plane 1 + 0xffffffff planes: stencil (no wrap)");
    check(same(dup::span_of_mips(0, 0, 1, 0, 0xffffffffu), 0, 1, 3), "plane 0 + 0xffffffff planes: both");
    check(dup::span_of_mips(0, 0, 1, 2, 5).planes == 0, "planes from 2 on: nothing");
}

void layers_clamp() {
    check(dup::copy_layers({0, ~0u, 3}, 6) == 6, "every layer of 6: 6");
    check(dup::copy_layers({4, ~0u, 1}, 6) == 2, "from layer 4 of 6: 2");
    check(dup::copy_layers({2, 3, 1}, 6) == 3, "layers 2+3 of 6: 3");
    check(dup::copy_layers({5, 3, 1}, 6) == 1, "layers 5+3 of 6: clamped to 1");
    check(dup::copy_layers({6, 1, 1}, 6) == 0, "layer 6 of 6: none");
    check(dup::copy_layers({0, 1, 1}, 0) == 1, "a texture reporting 0 layers has 1");
}

void fits_and_kinds() {
    // The census (round 16): D16 shadow maps' depth as R16_UNORM, screen depths as R32_FLOAT / R16_UNORM, a D24S8
    // stencil as R8_UINT.
    check(dup::plane_fits(0, dup::dxgi_r16_unorm, dup::dxgi_d16_unorm, true, false), "D16 depth as R16_UNORM: a plane");
    check(dup::plane_kind(0, dup::dxgi_r16_unorm, dup::dxgi_d16_unorm) == dup::kind_depth,
          "D16 depth as R16_UNORM: the same bytes");
    check(!dup::plane_fits(0, dup::dxgi_r32_float, dup::dxgi_d16_unorm, true, false), "D16 depth as R32_FLOAT: none");
    check(dup::plane_fits(0, dup::dxgi_r32_float, dxgi_d32_float, true, false), "D32 depth as R32_FLOAT: a plane");
    check(dup::plane_kind(0, dup::dxgi_r32_float, dxgi_d32_float) == dup::kind_depth, "D32 depth as R32_FLOAT: the same bytes");
    check(dup::plane_fits(0, dup::dxgi_r16_unorm, dxgi_d32_float, true, false), "D32 depth as R16_UNORM: a plane");
    check(dup::plane_kind(0, dup::dxgi_r16_unorm, dxgi_d32_float) == dup::kind_depth_unorm16,
          "D32 depth as R16_UNORM: converted");
    check(dup::plane_kind(0, dup::dxgi_r16_unorm, dxgi_d32_float_s8x24_uint) == dup::kind_depth_unorm16,
          "D32S8 depth as R16_UNORM: converted");
    check(dup::plane_kind(0, dup::dxgi_r16_unorm, dxgi_d24_unorm_s8_uint) == dup::kind_depth_unorm16,
          "D24S8 (stored as D32S8) depth as R16_UNORM: converted");
    check(dup::plane_fits(1, dup::dxgi_r8_uint, dxgi_d24_unorm_s8_uint, true, true), "D24S8 stencil as R8_UINT: a plane");
    check(dup::plane_kind(1, dup::dxgi_r8_uint, dxgi_d24_unorm_s8_uint) == dup::kind_stencil, "stencil plane: stencil kind");
    check(!dup::plane_fits(1, dup::dxgi_r8_uint, dxgi_d32_float, true, false), "stencil of a texture without one: none");
    check(!dup::plane_fits(0, dup::dxgi_r16_unorm, dxgi_d32_float, false, true), "depth of a texture without one: none");
    check(!dup::plane_fits(0, dxgi_r16_uint, dup::dxgi_d16_unorm, true, false), "R16_UINT: none (not asked by the title)");
    check(!dup::plane_fits(0, dxgi_r32_uint, dxgi_d32_float, true, false), "R32_UINT: none (not asked by the title)");
    check(!dup::plane_fits(2, dup::dxgi_r8_uint, dxgi_d24_unorm_s8_uint, true, true), "plane 2: none");
}

}  // namespace

int main() {
    legacy_index();
    enhanced_range();
    layers_clamp();
    fits_and_kinds();
    std::printf("depth_uav_planes_test: %s (%d failed)\n", failures ? "FAIL" : "PASS", failures);
    return failures ? 1 : 0;
}
