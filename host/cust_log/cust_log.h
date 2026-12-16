/* cust_log.h — shared between kernel module and userspace */
#ifndef CUST_LOG_H
#define CUST_LOG_H

#include <linux/ioctl.h>
#include <linux/types.h>

#define CUST_LOG_MAGIC  'C'

/* Returned by CUST_LOG_GET_INFO */
struct cust_log_info {
    __u64 phys_addr;   /* physical base address of the cust_log buffer */
    __u64 size;        /* total size in bytes */
};

/*
 * CUST_LOG_GET_INFO  — fill struct cust_log_info with phys addr + size
 * CUST_LOG_ZERO      — memset the entire buffer to 0 (kernel side)
 */
#define CUST_LOG_GET_INFO  _IOR(CUST_LOG_MAGIC, 0, struct cust_log_info)
#define CUST_LOG_ZERO      _IO (CUST_LOG_MAGIC, 1)

#endif /* CUST_LOG_H */
