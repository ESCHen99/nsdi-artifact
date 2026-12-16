#ifndef __ERROR_H__
#define __ERROR_H__
#include <stdio.h>
#include <unistd.h>
#include <stdlib.h>

/*
 * LOG_ERR - Conditional error logging and exit macro
 *
 * Usage:
 *   LOG_ERR(condition, "format string", ...);
 *
 * Parameters:
 *   cond - Expression to evaluate. If true, logs error and exits.
 *   fmt  - printf-style format string describing the error.
 *   ...  - Optional format arguments (can be omitted if fmt has no specifiers).
 *
 * Behavior:
 *   - If cond is true: prints "[file:line] message: errno_string" to stderr,
 *     then calls exit(EXIT_FAILURE).
 *   - If cond is false: no action taken.
 *
 * Examples:
 *   LOG_ERR(fd == -1, "Failed to open file");
 *   LOG_ERR(ptr == NULL, "Failed to allocate %zu bytes", size);
 */
#define LOG_ERR(cond, fmt, ...) \
    do { \
        if (cond) { \
            fprintf(stderr, "[%s:%d] " fmt, __FILE__, __LINE__ __VA_OPT__(,) __VA_ARGS__); \
            perror(": "); \
            exit(EXIT_FAILURE); \
        } \
    } while (0)

#endif