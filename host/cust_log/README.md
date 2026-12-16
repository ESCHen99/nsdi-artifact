# CXL FPGA `cust_log` Kernel Driver

Dedicated Linux kernel character driver exposing `/dev/cust_log` (mode `0666`) to map the 4 GiB CXL HDM hardware flight recorder buffer (`0x4080000000`) directly into userspace without needing `/dev/mem` or root privileges.

---

## Features

* **Node**: `/dev/cust_log` (`mode = 0666`)
* **Physical Base**: `0x4080000000` (`CUST_LOG_PHYS_ADDR`)
* **Size**: 12 GiB (`0x300000000`)
* **Supported Operations**: `mmap()`, `read()`, `write()`, `lseek()`, `ioctl(CUST_LOG_GET_INFO)`, `ioctl(CUST_LOG_ZERO)`

---

## Build & Install

```bash
cd /home/fast-cxl/accel/cust_log

# Build kernel module and test binary
make

# Load module immediately
sudo insmod cust_log.ko

# (Optional) Install permanently across reboots
sudo make install
```

---

## Test Verification

```bash
./test_cust_log
```
