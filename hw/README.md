# hw

## Blocks (`memcache/accel.sv`)

- `common/reg_tree/` — AXI-Lite register tree
- `common/axi/` — `axi_bus_interface`, `axi_priority_mux_2_1`
- `common/fifo/` — `fifo`, `skid_buffer`
- `common/utils/` — `histogram`, `timestamp_tree`
- `request_gen/` — `zipf_requests`, `big_zipf_alias_single`, `get`, `addr_pipeline`, `new_put/`
- `cam/` — `cam_top`, `cam_comp_pipelines`, `cust_log`
- `mock/` — `ddr_mc_top_common_pkg`, `afu_top`

## Run

```bash
make lint
make test
make clean
```

## Tests (`make test`)

- `common/tb/tb_reg_tree.sv` (`run_reg_tree`) — 16-endpoint AXI-Lite register tree read/write routing
- `common/tb/tb_axi_priority_mux_2_1.sv` (`run_axi_prio_mux`) — 2:1 AXI4 priority arbitration and mux modes across AW/W/B/AR/R
- `request_gen/tb/tb_histogram.sv` (`run_histogram`) — BRAM latency histogram init, accumulation, and bin/overflow/total readback
- `request_gen/tb/tb_single_zipf.sv` (`run_single_zipf`) — single-bank segmented Zipf keygen, `KEY_OFFSET` wraparound, and KS/TV accuracy (1K/16K/1M)
