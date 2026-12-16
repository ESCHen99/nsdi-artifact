CXX      ?= g++
CXXFLAGS ?= -DHOST -O2 -g3 -pthread

CAM_HEADERS = kv-e2e.hpp cli.hpp error.h
CAM_GEN_HEADERS = e2e.hpp cli.hpp dma/fpga_buf.h

.PHONY: all clean

all: cam cam_gen cam_bench

cam: cam.cpp $(CAM_HEADERS)
	$(CXX) $(CXXFLAGS) -I. $< -o $@

cam_gen: cam_gen.cpp $(CAM_GEN_HEADERS)
	$(CXX) $(CXXFLAGS) -I. $< -o $@

cam_bench: cam_bench.cpp $(CAM_HEADERS)
	$(CXX) $(CXXFLAGS) -I. $< -o $@

clean:
	rm -f cam cam_gen cam_bench
