/* fpga_buf.h — shared between kernel module and userspace */
#ifndef FPGA_BUF_H
#define FPGA_BUF_H

#include <linux/ioctl.h>
#include <linux/types.h>

#define FPGA_BUF_MAGIC  'F'

/* Returned by FPGA_BUF_GET_INFO */
struct fpga_buf_info {
    __u64 phys_addr;   /* physical base address of the buffer */
    __u64 size;        /* total size in bytes */
};

/*
 * FPGA_BUF_GET_INFO  — fill struct fpga_buf_info with phys addr + size
 * FPGA_BUF_ZERO      — memset the entire buffer to 0 (kernel side)
 * FPGA_BUF_SYNC      — flush any write-back caches over the full region
 */
#define FPGA_BUF_GET_INFO  _IOR(FPGA_BUF_MAGIC, 0, struct fpga_buf_info)
#define FPGA_BUF_ZERO      _IO (FPGA_BUF_MAGIC, 1)
#define FPGA_BUF_SYNC      _IO (FPGA_BUF_MAGIC, 2)

#endif /* FPGA_BUF_H */
