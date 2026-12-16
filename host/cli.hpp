#pragma once

#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>

enum ParamType { P_U64, P_U8, P_F64, P_BOOL, P_STR };

struct Param {
    const char *flag;
    size_t      offset;
    ParamType   type;
    bool        required;
};

#define PARAM(Cfg, f, field, ptype, req) \
    { f, offsetof(Cfg, field), ptype, req }

static void print_usage(const char *prog, const Param params[], int n,
                         const void *defaults) {
    fprintf(stderr, "usage: %s [options]\n", prog);
    for (int j = 0; j < n; j++) {
        const void *def = (const char *)defaults + params[j].offset;
        switch (params[j].type) {
            case P_U64: fprintf(stderr, "  %-20s <uint>   (default: %lu)\n", params[j].flag, *(const uint64_t *)def); break;
            case P_U8:  fprintf(stderr, "  %-20s <uint>   (default: %u)\n",  params[j].flag, *(const uint8_t *)def);  break;
            case P_F64: fprintf(stderr, "  %-20s <float>  (default: %g)\n",  params[j].flag, *(const double *)def);   break;
            case P_BOOL:fprintf(stderr, "  %-20s\n", params[j].flag); break;
            case P_STR: {
                const char *s = *(const char *const *)def;
                fprintf(stderr, "  %-20s <str>    (default: %s)\n", params[j].flag, s ? s : "(none)");
                break;
            }
        }
    }
}

static bool parse_args(int argc, char **argv, const Param params[], int n,
                        void *cfg) {
    bool seen[64] = {};
    for (int i = 1; i < argc; i++) {
        bool found = false;
        for (int j = 0; j < n; j++) {
            if (strcmp(argv[i], params[j].flag) != 0) continue;
            found = true;
            seen[j] = true;
            void *dst = (char *)cfg + params[j].offset;
            if (params[j].type == P_BOOL) {
                *(bool *)dst = true;
            } else {
                if (i + 1 >= argc) {
                    fprintf(stderr, "error: %s requires a value\n", params[j].flag);
                    return false;
                }
                const char *val = argv[++i];
                // Accept "0x..." as hex, everything else as decimal.
                int base = (val[0] == '0' && (val[1] == 'x' || val[1] == 'X')) ? 16 : 10;
                switch (params[j].type) {
                    case P_U64: *(uint64_t *)dst    = (uint64_t)strtoull(val, nullptr, base); break;
                    case P_U8:  *(uint8_t *)dst     = (uint8_t)strtoul(val, nullptr, base);   break;
                    case P_F64: *(double *)dst      = atof(val);                              break;
                    case P_STR: *(const char **)dst = val;                                    break;
                    default: break;
                }
            }
            break;
        }
        if (!found) {
            fprintf(stderr, "error: unknown flag '%s'\n", argv[i]);
            print_usage(argv[0], params, n, cfg);
            return false;
        }
    }
    for (int j = 0; j < n; j++) {
        if (params[j].required && !seen[j]) {
            fprintf(stderr, "error: %s is required\n", params[j].flag);
            print_usage(argv[0], params, n, cfg);
            return false;
        }
    }
    return true;
}