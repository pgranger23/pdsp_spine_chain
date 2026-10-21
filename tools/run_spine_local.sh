#!/bin/bash
# run_spine_local.sh <larcv.root> <out.h5>: run stage 2 interactively (CPU), exactly as
# justin/spine14.jobscript does, from the deps/ fetched by ../setup_deps.sh.
#   OMP=<threads> (default 1), NW=<num_workers> (default 0)
IN=$(realpath "$1"); OUT=$(realpath -m "$2")
TOP="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEPS=${DEPS_DIR:-$TOP/deps}
IMG=/cvmfs/singularity.opensciencegrid.org/dunescience/machinelearning:spine-latest
env -u APPTAINER_BIND -u SINGULARITY_BIND apptainer exec -B /cvmfs,/exp $IMG bash -c "
set -e
source /opt/spine/setup.sh
export PYTHONPATH=$DEPS/spine/src:\$PYTHONPATH
export SPINE_CONFIG_PATH=$DEPS/spine-prod/config SPINE_CACHE_DIR=$DEPS/weights
export OMP_NUM_THREADS=${OMP:-1} MKL_NUM_THREADS=${OMP:-1} NUMBA_NUM_THREADS=${OMP:-1}
cd $(dirname "$OUT")
python3 -m spine.bin.cli -c $TOP/fcl/full_chain_260906_data_composite.yaml -s $IN --output $OUT \
    --world-size 0 --batch-size 1 --num-workers ${NW:-0}"
