CXX      = g++
CXXFLAGS = -DHOST -O2 -g3 -I.. -I../../utils -I../.. -pthread

ifdef NUM_BUCKETS_POWER
CXXFLAGS += -DNUM_BUCKETS_POWER=$(NUM_BUCKETS_POWER)
endif
ifdef SLOTS_PER_BUCKET_POW
CXXFLAGS += -DSLOTS_PER_BUCKET_POW=$(SLOTS_PER_BUCKET_POW)
endif
ifdef REPLACE_POLICY
CXXFLAGS += -DREPLACE_POLICY=$(REPLACE_POLICY)
endif
ifdef MAX_INFLIGHT
CXXFLAGS += -DMAX_INFLIGHT=$(MAX_INFLIGHT)
endif

BINARIES = e2e_policy
HEADERS  = ../kv-e2e.hpp ../e2e.hpp ../big_zipf.hpp ../cust_log_entry.hpp

all: $(BINARIES)

e2e_policy: e2e_policy.cpp $(HEADERS)
	$(CXX) $(CXXFLAGS) $< -o $@

clean:
	rm -f $(BINARIES)
