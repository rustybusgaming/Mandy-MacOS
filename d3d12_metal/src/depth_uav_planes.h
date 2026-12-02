#pragma once
// The arithmetic of the depth-stencil UAV planes (GTA6RT_METAL_DEPTH_UAV_PLANES=1), apart from Metal and D3D12 types so
// tools/depth_uav_planes_test.sh checks it on any host:
//   shims/d3d12_metal_device.cpp  Resource::note_uav_plane (which views get a plane), Resource::uav_planes (copy kind)
//   src/metal_replay.cpp          Replay::depth_span / depth_uav_copy (what a barrier copies)
// A UAV of a depth or stencil plane writes a colour texture of the same size and layers ("the plane"), mip 0 only. The
// replay copies the plane in at the texture's transition into UNORDERED_ACCESS and out at the one out of it.

#include <algorithm>
#include <cstdint>

namespace leonida::depth_uav_planes {

// DXGI values (no windows.h here).
inline constexpr std::uint32_t dxgi_r32_float = 41, dxgi_d16_unorm = 55, dxgi_r16_unorm = 56, dxgi_r8_uint = 62;
inline constexpr std::uint32_t all_subresources = 0xffffffffu;

// Mip-0 layers [first, first + count) and planes (bit 0 depth, bit 1 stencil) a barrier covers. count 0 or planes 0:
// nothing to copy.
struct Span {
    std::uint32_t first = 0, count = 0;
    unsigned planes = 0;
};

// A legacy subresource index (D3D12CalcSubresource: mip + layer * mips + plane * mips * layers); all_subresources is
// every layer of both planes. An index past plane 1 names no plane of a depth-stencil texture.
constexpr Span span_of_index(std::uint32_t index, std::uint32_t mips, std::uint32_t layers) {
    if (index == all_subresources) return {0, ~0u, 3u};
    mips = std::max(1u, mips);
    layers = std::max(1u, layers);
    if (index % mips) return {};
    const std::uint32_t slice = index / mips;
    const std::uint32_t plane = slice / layers;
    if (plane > 1) return {};
    return {slice % layers, 1u, 1u << plane};
}

// An enhanced barrier's range with mip_count > 0 (mip_count 0 means index_or_first_mip is a subresource index: use
// span_of_index). Mip 0 must be inside the range. The plane bits are taken in 64 bits: first_plane + plane_count can
// pass 2^32.
constexpr Span span_of_mips(std::uint32_t first_mip, std::uint32_t first_layer, std::uint32_t layer_count,
                            std::uint32_t first_plane, std::uint32_t plane_count) {
    if (first_mip) return {};
    Span s{first_layer, layer_count, 0u};
    const std::uint64_t end = std::uint64_t(first_plane) + plane_count;
    for (std::uint64_t p = first_plane; p < 2 && p < end; ++p) s.planes |= 1u << p;
    return s;
}

// The layers of a span that a texture of `layers` layers has: 0 when the span starts past them.
constexpr std::uint32_t copy_layers(const Span& s, std::uint32_t layers) {
    layers = std::max(1u, layers);
    return s.first >= layers ? 0u : std::min(s.count, layers - s.first);
}

// Whether a UAV of `view_format` on `plane` gets a plane texture: depth as R16_UNORM (of any depth format) or as
// R32_FLOAT (not of a D16 texture, whose depth has 16 bits), stencil as R8_UINT. `depth_format` is the DXGI format of
// the texture's Metal binding; the texture's shape (2D, one mip, one sample) is checked by the caller.
constexpr bool plane_fits(unsigned plane, std::uint32_t view_format, std::uint32_t depth_format, bool has_depth,
                          bool has_stencil) {
    if (plane > 1) return false;
    if (plane) return has_stencil && view_format == dxgi_r8_uint;
    return has_depth &&
           (view_format == dxgi_r16_unorm || (view_format == dxgi_r32_float && depth_format != dxgi_d16_unorm));
}

// The copy kind, as gpu::PlaneCopyKind (port/metal gpu.h): 0 depth (the same bytes: D16 <-> R16_UNORM, 32-bit depth
// <-> R32_FLOAT), 1 depth_unorm16 (32-bit float depth <-> R16_UNORM, converted), 2 stencil.
inline constexpr std::uint32_t kind_depth = 0, kind_depth_unorm16 = 1, kind_stencil = 2;
constexpr std::uint32_t plane_kind(unsigned plane, std::uint32_t plane_format, std::uint32_t depth_format) {
    if (plane) return kind_stencil;
    return plane_format == dxgi_r16_unorm && depth_format != dxgi_d16_unorm ? kind_depth_unorm16 : kind_depth;
}

}  // namespace leonida::depth_uav_planes
