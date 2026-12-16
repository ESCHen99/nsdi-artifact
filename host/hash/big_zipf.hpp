#ifndef BIG_ZIPF_HPP_
#define BIG_ZIPF_HPP_

// Host-side support for hw/request_gen/big_zipf_alias.sv.
//
// The old zipf_alias stored one Vose alias entry per key, so a key space of N
// cost N table entries. big_zipf_alias stores one alias entry per *segment* of
// the key space: software partitions [0, key_range) into power-of-two-width
// segments, computes the exact Zipf mass of each, and builds the alias table
// over segments. The hardware then draws
//
//     key = base[s] + (uniform & mask[s])
//
// so a fixed 1024-entry table covers any key space up to 2^32 and the key
// space becomes a pure software decision.
//
// The emitted pmf is a staircase: exact per-segment mass, uniform within each
// segment. Two error sources are therefore worth keeping separate, and this
// header exposes both:
//
//   MODEL  error -- staircase vs true Zipf. A property of the segmentation
//                   alone; computed here with no hardware involved.
//   SAMPLED error -- what the device emits vs the staircase it was programmed
//                   with. Should be pure sampling noise.
//
// Everything here is ported from hw/request_gen/tb/tb_big_zipf_alias.sv, which
// is the validated reference for the register semantics and the table math.
//
// The register map itself lives in kv-e2e.hpp (`namespace big_zipf_alias`),
// alongside the other endpoint register maps; this header owns the table math
// and the programming sequence.

#include "kv-e2e.hpp"

#include <cmath>
#include <cstdint>
#include <cstdio>
#include <ctime>
#include <string>
#include <unistd.h>
#include <vector>

namespace big_zipf {

// ---------------------------------------------------------------------------
// Table
// ---------------------------------------------------------------------------
struct ZipfTable {
    // NUM_SEGS entries each. Segments [n_used, NUM_SEGS) are zero-mass padding.
    std::vector<uint32_t> base;
    std::vector<uint32_t> mask;    // 2^n - 1
    std::vector<uint32_t> alias;   // segment index
    std::vector<uint16_t> prob;    // quantized to PROB_W bits
    std::vector<double>   seg_p;   // target mass per segment (sums to 1)

    std::vector<uint32_t> key2seg; // key_range entries, for the staircase pmf

    uint32_t n_used    = 0;
    uint32_t key_range = 0;
    uint32_t subs      = 0;        // sub-bands actually used (0 = flat)
    double   alpha     = 0.0;
    double   tv_model  = 0.0;      // total variation, staircase vs true Zipf
};

struct ZipfSeeds { uint32_t a, b, c; };

// ---------------------------------------------------------------------------
// Segmentation
// ---------------------------------------------------------------------------
//
// Every segment width must be a power of two (the hardware holds a ready-made
// mask, not a bit count). Bases need not be aligned -- big_zipf_alias.sv:471
// composes the key with a `+` rather than an `|` precisely so software is free
// to place a segment anywhere.

namespace detail {

inline void emit_seg(ZipfTable &t, uint32_t base, uint32_t width) {
    t.base[t.n_used] = base;
    t.mask[t.n_used] = width - 1;
    t.n_used++;
}

// One segment per key. Exactly representable, so the model error is zero.
// = tb_big_zipf_alias.sv::build_segmentation_flat, its D1 config.
inline void build_flat(ZipfTable &t) {
    for (uint32_t i = 0; i < t.key_range; i++)
        emit_seg(t, i, 1);
}

// Dyadic bands over the key space, each split into `subs` power-of-two
// sub-segments. Key k has Zipf rank k+1, so band j spans [2^(j-1), 2^j) and its
// density varies by at most 2^alpha; each sub-band therefore varies by at most
// 2^(alpha/subs).
//
// = tb_big_zipf_alias.sv::build_segmentation_dyadic, generalized: the testbench
// only handles power-of-two key spaces, but -key-range is a free uint64. Bands
// are clipped to key_range and any remainder is tiled by greedy binary
// decomposition, which keeps every width a power of two for arbitrary n.
//
// Returns false if the segmentation needs more than NUM_SEGS entries.
inline bool build_dyadic(ZipfTable &t, uint32_t subs) {
    const uint32_t cap = big_zipf_alias::NUM_SEGS;

    // Key 0 (rank 1) alone -- the head of a Zipf is always worth an exact
    // segment, it carries the most mass by a wide margin.
    emit_seg(t, 0, 1);

    for (uint64_t band = 1; band < t.key_range; band <<= 1) {
        const uint64_t band_end = (band * 2 < t.key_range) ? band * 2 : t.key_range;

        // Ideal sub-width from the *unclipped* band, so a clipped final band
        // keeps the same resolution as the full bands before it.
        uint64_t target_w = band / subs;
        if (target_w < 1) target_w = 1;

        uint64_t pos = band;
        while (pos < band_end) {
            uint64_t w = target_w;
            while (w > band_end - pos) w >>= 1;   // shrink to fit; stays 2^n
            if (t.n_used >= cap) return false;
            emit_seg(t, static_cast<uint32_t>(pos), static_cast<uint32_t>(w));
            pos += w;
        }
    }
    return true;
}

// Vose's alias construction over all NUM_SEGS entries.
// = tb_big_zipf_alias.sv::build_alias.
inline uint16_t quant(double x) {
    double v = x * static_cast<double>(1u << big_zipf_alias::PROB_W) + 0.5;
    if (v < 0.0) return 0;
    if (v > static_cast<double>(big_zipf_alias::MAXP)) return big_zipf_alias::MAXP;
    return static_cast<uint16_t>(v);
}

inline void build_alias(ZipfTable &t) {
    const uint32_t N = big_zipf_alias::NUM_SEGS;

    std::vector<double> sc(N);
    for (uint32_t i = 0; i < N; i++) {
        sc[i]      = t.seg_p[i] * static_cast<double>(N);
        t.prob[i]  = 0;
        t.alias[i] = 0;
    }

    std::vector<uint32_t> small, large;
    small.reserve(N);
    large.reserve(N);
    for (uint32_t i = N; i-- > 0; ) {
        if (sc[i] < 1.0) small.push_back(i);
        else             large.push_back(i);
    }

    while (!small.empty() && !large.empty()) {
        uint32_t l = small.back(); small.pop_back();
        uint32_t g = large.back(); large.pop_back();

        t.prob[l]  = quant(sc[l]);
        t.alias[l] = g;

        sc[g] = (sc[g] + sc[l]) - 1.0;
        if (sc[g] < 1.0) small.push_back(g);
        else             large.push_back(g);
    }

    // Leftovers sit within float epsilon of 1.0. Quantize rather than forcing
    // MAXP, and alias to segment 0 rather than to self, so a hypothetical
    // zero-mass leftover cannot emit a phantom key.
    while (!large.empty()) {
        uint32_t g = large.back(); large.pop_back();
        t.prob[g]  = quant(sc[g]);
        t.alias[g] = 0;
    }
    while (!small.empty()) {
        uint32_t l = small.back(); small.pop_back();
        t.prob[l]  = quant(sc[l]);
        t.alias[l] = 0;
    }
}

} // namespace detail

// ---------------------------------------------------------------------------
// build_zipf_table: segmentation + exact per-segment Zipf mass + Vose alias
// ---------------------------------------------------------------------------
inline ZipfTable build_zipf_table(double alpha, uint32_t key_range) {
    const uint32_t N = big_zipf_alias::NUM_SEGS;

    ZipfTable t;
    t.alpha     = alpha;
    t.key_range = key_range ? key_range : 1;
    t.base.assign(N, 0);
    t.mask.assign(N, 0);
    t.alias.assign(N, 0);
    t.prob.assign(N, 0);
    t.seg_p.assign(N, 0.0);

    if (t.key_range <= N) {
        detail::build_flat(t);
        t.subs = 0;
    } else {
        // Back off the sub-band count until the segmentation fits. 32 is enough
        // for every key space up to 2^32, so this only fires on odd key ranges.
        for (uint32_t subs = big_zipf_alias::DEFAULT_SUBS; subs >= 1; subs >>= 1) {
            t.n_used = 0;
            if (detail::build_dyadic(t, subs)) { t.subs = subs; break; }
        }
        if (t.n_used == 0 || t.n_used > N) {
            fprintf(stderr, "big_zipf: key_range=%u does not fit in %u segments\n",
                    t.key_range, N);
            t.n_used = 0;
            return t;
        }
    }

    // Pad the tail with zero-mass entries. The pipeline indexes the table with
    // SEG_W uniform bits, so ALL NUM_SEGS entries are live -- there is no
    // segment-count register. Vose gives padding prob=0, so it always takes its
    // alias and never emits a key of its own. Leaving it unwritten emits
    // garbage (big_zipf_alias.sv:140-145).
    for (uint32_t i = t.n_used; i < N; i++) {
        t.base[i] = 0;
        t.mask[i] = 0;
    }

    // key -> segment, and the exact Zipf mass of each segment.
    t.key2seg.assign(t.key_range, 0);
    for (uint32_t s = 0; s < t.n_used; s++) {
        const uint64_t w = static_cast<uint64_t>(t.mask[s]) + 1;
        for (uint64_t o = 0; o < w; o++) {
            const uint64_t k = static_cast<uint64_t>(t.base[s]) + o;
            if (k < t.key_range) t.key2seg[k] = s;
        }
    }

    double zsum = 0.0;
    for (uint32_t k = 0; k < t.key_range; k++) {
        const double pk = std::pow(static_cast<double>(k) + 1.0, -alpha);
        zsum += pk;
        t.seg_p[t.key2seg[k]] += pk;
    }
    for (uint32_t s = 0; s < t.n_used; s++)
        t.seg_p[s] /= zsum;

    detail::build_alias(t);

    // Model error: the staircase this segmentation can represent vs true Zipf.
    // No sampling involved, so this is the "how close to Zipf can this design
    // get" number.
    double tv = 0.0;
    for (uint32_t k = 0; k < t.key_range; k++) {
        const double want = std::pow(static_cast<double>(k) + 1.0, -alpha) / zsum;
        const uint32_t s  = t.key2seg[k];
        const double got  = t.seg_p[s] / (static_cast<double>(t.mask[s]) + 1.0);
        tv += std::fabs(got - want);
    }
    t.tv_model = 0.5 * tv;

    return t;
}

// Programmed probability of a single key: exact segment mass spread uniformly
// across the segment.
inline double staircase_pmf(const ZipfTable &t, uint32_t key) {
    if (key >= t.key_range) return 0.0;
    const uint32_t s = t.key2seg[key];
    return t.seg_p[s] / (static_cast<double>(t.mask[s]) + 1.0);
}

// ---------------------------------------------------------------------------
// Device programming
// ---------------------------------------------------------------------------

// Two passes over the shared write pointer for ALIAS_DATA and SEG_DATA.
// For single-bank hardware (big_zipf_alias_single), ensure the generator is
// disabled (CTRL=0) before programming.
// = big_zipf_alias_single.sv:138-140.
inline void program_zipf_table(Accel &accel, uint64_t ep, const ZipfTable &t) {
    const uint32_t N = big_zipf_alias::NUM_SEGS;

    accel.reg_write(ep, big_zipf_alias::TABLE_ADDR, 0);
    for (uint32_t s = 0; s < N; s++) {
        const uint64_t data = (static_cast<uint64_t>(t.alias[s]) << 16)
                            |  static_cast<uint64_t>(t.prob[s]);
        accel.reg_write(ep, big_zipf_alias::ALIAS_DATA, data);
    }

    accel.reg_write(ep, big_zipf_alias::TABLE_ADDR, 0);
    for (uint32_t s = 0; s < N; s++) {
        const uint64_t data = (static_cast<uint64_t>(t.mask[s]) << 32)
                            |  static_cast<uint64_t>(t.base[s]);
        accel.reg_write(ep, big_zipf_alias::SEG_DATA, data);
    }
}

// Atomic commit for double-buffered variant (no-op on single-bank variant where BANK=0).
inline void commit_zipf_bank(Accel &accel, uint64_t ep, uint32_t bank) {
    accel.reg_write(ep, big_zipf_alias::BANK, bank & 1);
}

// KEY_LIMIT never clamps -- it only arms the STAT_OOR counter, which is the
// cheapest way to catch a mis-built segment table.
inline void set_key_limit(Accel &accel, uint64_t ep, uint32_t key_range) {
    accel.reg_write(ep, big_zipf_alias::KEY_LIMIT, key_range);
}

// KEY_OFFSET shifts the generated key distribution by `offset` modulo KEY_LIMIT.
inline void set_key_offset(Accel &accel, uint64_t ep, uint32_t offset) {
    accel.reg_write(ep, big_zipf_alias::KEY_OFFSET, offset);
}

// LFSR C is new in big_zipf_alias: it supplies the uniform draw *inside* the
// selected segment. Leaving it at its reset value still works, but every run
// then picks the same offsets within each segment.
inline ZipfSeeds seed_zipf(Accel &accel, uint64_t ep, bool random_seed) {
    ZipfSeeds s;
    if (random_seed) {
        // Mix nanosecond-resolution monotonic time with PID so back-to-back
        // runs within the same second still get distinct seeds.
        struct timespec ts;
        clock_gettime(CLOCK_MONOTONIC, &ts);
        const uint64_t mix = (static_cast<uint64_t>(ts.tv_sec) << 32)
                           ^ static_cast<uint64_t>(ts.tv_nsec)
                           ^ (static_cast<uint64_t>(getpid()) * 2654435761ull);
        const uint32_t lo = static_cast<uint32_t>(mix);
        const uint32_t hi = static_cast<uint32_t>(mix >> 32);
        s.a = lo | 1;                                  // seed 0 is rejected by HW
        s.b = (hi * 2654435761u) | 1;
        s.c = ((lo ^ hi) * 2246822519u) | 1;
    } else {
        s.a = 0xDEADBEEFu;   // the module's own reset values
        s.b = 0xCAFEBABEu;
        s.c = 0x12345678u;
    }
    accel.reg_write(ep, big_zipf_alias::SEED_A, s.a);
    accel.reg_write(ep, big_zipf_alias::SEED_B, s.b);
    accel.reg_write(ep, big_zipf_alias::SEED_C, s.c);
    return s;
}

// Guard against running against a bitstream that still has the old zipf_alias.
// Without this the symptom is garbage keys, not an error.
inline bool check_bitstream(Accel &accel, uint64_t ep) {
    const uint64_t magic = accel.reg_read(ep, big_zipf_alias::MAGIC);
    const uint64_t segs  = accel.reg_read(ep, big_zipf_alias::CFG_NUM_SEGS);

    if (magic != big_zipf_alias::MAGIC_SINGLE_VALUE && magic != big_zipf_alias::MAGIC_DUAL_VALUE) {
        fprintf(stderr, "big_zipf: MAGIC = 0x%016lx, expected 0x%016lx (single) or 0x%016lx (dual)\n",
                magic, big_zipf_alias::MAGIC_SINGLE_VALUE, big_zipf_alias::MAGIC_DUAL_VALUE);
        if (magic == big_zipf_alias::LEGACY_MAGIC_VALUE)
            fprintf(stderr, "big_zipf: that is the legacy zipf_alias magic -- the "
                            "loaded bitstream predates the big_zipf_alias swap in "
                            "zipf_requests.sv\n");
        return false;
    }
    if (segs != big_zipf_alias::NUM_SEGS) {
        fprintf(stderr, "big_zipf: CFG_NUM_SEGS = %lu, host built for %u\n",
                segs, big_zipf_alias::NUM_SEGS);
        return false;
    }
    return true;
}

} // namespace big_zipf

#endif // BIG_ZIPF_HPP_
