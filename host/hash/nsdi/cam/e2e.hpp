#ifndef E2E_HPP_
#define E2E_HPP_

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <vector>
#include <x86intrin.h>

#ifndef NUM_BUCKETS_POWER
#define NUM_BUCKETS_POWER 19
#endif

#ifndef SLOTS_PER_BUCKET_POW
#define SLOTS_PER_BUCKET_POW 5
#endif

static_assert(NUM_BUCKETS_POWER <= 32, "NUM_BUCKETS_POWER must be <= 32");
static_assert(SLOTS_PER_BUCKET_POW <= 32, "SLOTS_PER_BUCKET_POW must be <= 32");

#define NUM_BUCKETS (1u << NUM_BUCKETS_POWER)
#define SLOTS_PER_BUCKET (1u << SLOTS_PER_BUCKET_POW)

#define hashsize(n) ((unsigned long int)1u << (n))
#define hashmask(n) (hashsize(n) - 1)

#define SLOT_KEY_LINES 1
#define SLOT_DATA_LINES 8

union cache_line_t {
    uint8_t byte[64];
    uint32_t word[16];
    uint64_t dword[8];
};

struct Slot {
    cache_line_t key[SLOT_KEY_LINES];
    cache_line_t data[SLOT_DATA_LINES];
};

struct Bucket {
    cache_line_t lock;
    Slot slot[SLOTS_PER_BUCKET];
};

struct HashT {
    Bucket bucket[NUM_BUCKETS];
};

// ---- Hash functions ----
// Mirrors request_gen/get.sv:
//   bucket_hash = req_key * 32'h9E3779B1
//   slot_hash   = req_key * 32'h85EBCA6B
//   bucket_idx  = bucket_hash >> (32 - NUM_BUCKETS_POWER)
//   slot_idx    = slot_hash   >> (32 - SLOTS_PER_BUCKET_POW)

static inline uint32_t hash_mul_high(uint64_t key, uint32_t mult, uint32_t power) {
    const uint32_t key32 = static_cast<uint32_t>(key);
    const uint32_t product = key32 * mult;
    return (power == 32) ? product : (product >> (32 - power));
}

static inline uint32_t hash_to_bucket(uint64_t key) {
    return hash_mul_high(key, 0x9E3779B1u, NUM_BUCKETS_POWER);
}

static inline uint32_t hash_to_slot(uint64_t key) {
    return hash_mul_high(key, 0x85EBCA6Bu, SLOTS_PER_BUCKET_POW);
}

// ---- PA offset helpers (byte offsets within HashT) ----

static inline uint64_t bucket_lock_offset(uint32_t b) {
    return static_cast<uint64_t>(b) * sizeof(Bucket);
}

static inline uint64_t slot_key_offset(uint32_t b, uint32_t s, uint32_t k) {
    return static_cast<uint64_t>(b) * sizeof(Bucket)
         + sizeof(cache_line_t)
         + static_cast<uint64_t>(s) * sizeof(Slot)
         + static_cast<uint64_t>(k) * sizeof(cache_line_t);
}

static inline uint64_t slot_data_offset(uint32_t b, uint32_t s, uint32_t d) {
    return static_cast<uint64_t>(b) * sizeof(Bucket)
         + sizeof(cache_line_t)
         + static_cast<uint64_t>(s) * sizeof(Slot)
         + static_cast<uint64_t>(SLOT_KEY_LINES + d) * sizeof(cache_line_t);
}

// =========================================
// Zipf sampler
// =========================================
struct ZipfSampler {
    std::vector<double> cdf;
    uint64_t n;
    double alpha;
    uint64_t rng_state;
    uint64_t offset;

    ZipfSampler(uint64_t n, double alpha, uint64_t seed, uint64_t offset = 0)
        : n(n), alpha(alpha), rng_state(seed ? seed : 1), offset(n > 0 ? (offset % n) : 0) {
        cdf.resize(n);
        double sum = 0.0;
        for (uint64_t i = 0; i < n; i++) {
            sum += 1.0 / std::pow(static_cast<double>(i + 1), alpha);
            cdf[i] = sum;
        }
        for (uint64_t i = 0; i < n; i++)
            cdf[i] /= sum;
    }

    uint64_t sample() {
        const double u = rand_double();
        uint64_t lo = 0;
        uint64_t hi = n - 1;
        while (lo < hi) {
            const uint64_t mid = lo + (hi - lo) / 2;
            if (cdf[mid] < u)
                lo = mid + 1;
            else
                hi = mid;
        }
        return (lo + offset) % n;
    }

private:
    uint64_t xorshift64() {
        rng_state ^= rng_state << 13;
        rng_state ^= rng_state >> 7;
        rng_state ^= rng_state << 17;
        return rng_state;
    }

    double rand_double() {
        return static_cast<double>(xorshift64()) / static_cast<double>(UINT64_MAX);
    }
};

// =========================================
// Busy-wait delay
// =========================================
static inline void spin_cycle(uint64_t iters) {
    for (volatile uint64_t i = 0; i < iters; ++i) {
    }
}

// =========================================
// Trace entry
// =========================================
struct trace_entry {
    uint8_t  delay;
    uint8_t  op;
    uint8_t  policy;
    uint64_t addr;
};

static const uint8_t OP_NB_READ      = 0;
static const uint8_t OP_BLK_READ     = 2;
static const uint8_t OP_S_FENCE      = 4;
static const uint8_t OP_M_FENCE      = 5;
static const uint8_t OP_LOCK_ACQ     = 6;
static const uint8_t OP_LOCK_RELEASE = 7;

// =========================================
// Trace packing
// =========================================
static inline void write_bits(uint8_t *buf, int bit_off, int nbits, __uint128_t val) {
    for (int b = 0; b < nbits; b++) {
        const int pos = bit_off + b;
        if ((val >> b) & 1)
            buf[pos / 8] |= 1u << (pos % 8);
        else
            buf[pos / 8] &= ~(1u << (pos % 8));
    }
}

static inline void pack_word(uint8_t *hdm_dst, const trace_entry *entries, int n) {
    uint8_t buf[64] = {};
    for (int j = 0; j < n; j++) {
        const __uint128_t v = (static_cast<__uint128_t>(entries[j].delay) << 70)
                            | (static_cast<__uint128_t>(entries[j].op) << 62)
                            | (static_cast<__uint128_t>(entries[j].policy) << 58)
                            | static_cast<__uint128_t>(entries[j].addr);
        write_bits(buf, j * 78, 78, v);
    }
    std::memcpy(hdm_dst, buf, 64);
}

static inline uint64_t write_trace(void *hdm_base, const std::vector<trace_entry> &trace) {
    uint8_t *p = static_cast<uint8_t *>(hdm_base);
    for (size_t i = 0; i < trace.size(); i += 6, p += 64) {
        const int n = static_cast<int>(std::min<size_t>(6, trace.size() - i));
        pack_word(p, &trace[i], n);
    }
    return static_cast<uint64_t>(p - static_cast<uint8_t *>(hdm_base));
}

#endif
