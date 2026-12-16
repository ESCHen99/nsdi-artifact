#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(dirname "${SCRIPT_DIR}")"
DATA_DIR="${SCRIPT_DIR}/data"

make -C "${ROOT_DIR}" e2e_policy
mkdir -p "${DATA_DIR}"

# --- shared parameters (identical for all runs) ---
CPUS=1,2
BIN="${ROOT_DIR}/e2e_policy"
ALPHA=1.5
KEY_RANGE=1048576
WR_RATIO=13
RUN_MS=20000
DELAY=425
OPEN_LOOP=1
GET_LOCK_USER_AW=1
GET_LOCK_USER_AR=0
PUT_POINTER_USER=0
PUT_BUFFER_USER=0
GET_DATA_USER=0
NUM_OFFSET_STEPS=5
OFFSET_STEP=512
TIMELINE_PERIOD_US=5000
ZOOM_START_MS=15000
ZOOM_END_MS=18000

# --- run-specific parameters ---
POLICY_PERIOD_US=100000
POLICY_EXIT_MS=1500

common=(
  -alpha "$ALPHA"
  -key-range "$KEY_RANGE"
  -wr-ratio "$WR_RATIO"
  -run-ms "$RUN_MS"
  -delay "$DELAY"
  -open-loop "$OPEN_LOOP"
  -get-lock-user-aw "$GET_LOCK_USER_AW"
  -get-lock-user-ar "$GET_LOCK_USER_AR"
  -put-pointer-user "$PUT_POINTER_USER"
  -put-buffer-user "$PUT_BUFFER_USER"
  -get-data-user "$GET_DATA_USER"
  -num-offset-steps "$NUM_OFFSET_STEPS"
  -offset-step "$OFFSET_STEP"
  -timeline-period-us "$TIMELINE_PERIOD_US"
)

# Each run names its own timeline file (-timeline-out), so no post-hoc mv and no
# clobbering between runs. Names match timeline.py's series list.
# e2e_policy clears CAM by default. These runs intentionally start with a clean
# CAM, so -preserve-cam is not used.

# 1. Baseline: no policy thread, clean CAM.
taskset -c "$CPUS" "$BIN" "${common[@]}" \
  -policy-period-us 0 \
  -policy-period 0 \
  -timeline-out "${DATA_DIR}/log_base.txt"

# 2. Policy steering for the whole run.
taskset -c "$CPUS" "$BIN" "${common[@]}" \
  -cust-log-axi0 \
  -timeline-out "${DATA_DIR}/log_pol.txt" \
  -policy-period-us "$POLICY_PERIOD_US"

# 3. Policy frozen after POLICY_EXIT_MS: the CAM holds its last programming and
#    the workload keeps running, so the tail measures the frozen CAM.
taskset -c "$CPUS" "$BIN" "${common[@]}" \
  -cust-log-axi0 \
  -timeline-out "${DATA_DIR}/log.txt" \
  -policy-period-us "$POLICY_PERIOD_US" \
  -policy-exit "$POLICY_EXIT_MS"

python3 "${SCRIPT_DIR}/timeline.py" "${DATA_DIR}" "${DATA_DIR}/timeline.png" \
  --zoom-start-ms "$ZOOM_START_MS" \
  --zoom-end-ms "$ZOOM_END_MS"
