#!/bin/bash
# ProtoDUNE-SP: Pandora reco (Prod4a reco1) -> larcv -> SPINE -> merged CAF,
# as ONE multi-stage justIN workflow:
#   stage 1: reco *.root -> cluster3d + supera -> <base>_larcv_<TS>.root  [larcv.jobscript]
#   stage 2: larcv -> SPINE 1.4 full_chain_260906 (+data) -> *_spine.h5   [spine14.jobscript]
#   stage 3: h5 + reco (re-fetched by name) -> CAFMaker + merge -> CAF    [merge.jobscript]
#
# Usage:
#   ./submit_pdsp_chain.sh                    # create + submit
#   NFILES=2 ./submit_pdsp_chain.sh           # small test
#   DRY_RUN=1 ./submit_pdsp_chain.sh          # build/upload tars, print the plan, submit nothing
#   SUBMIT=0 ./submit_pdsp_chain.sh           # create the workflow but leave it unsubmitted
#                                             # (then: justin submit-workflow --workflow-id N)
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOP="$(dirname "$HERE")"                      # repo top
DEPS=${DEPS_DIR:-$TOP/deps}                   # filled by ../setup_deps.sh

source /cvmfs/dune.opensciencegrid.org/products/dune/setup_dune.sh >/dev/null 2>&1
setup justin >/dev/null 2>&1
set -euo pipefail   # after the UPS setup scripts, which are not -u clean

# ---- configuration ---------------------------------------------------------
SCOPE=${SCOPE:-usertests}
LIFETIME_DAYS=${LIFETIME_DAYS:-365}
NSKIP=${NSKIP:-0} ; NFILES=${NFILES:-100}
DATASET=${DATASET:-"pdsp_mc_reco:PDSPProd4a_MC_1GeV_reco1_sce_datadriven_v1_01"}
MQL_QUERY=${MQL_OVERRIDE:-"files from ${DATASET} skip ${NSKIP} limit ${NFILES} ordered"}
OUTPUT_RSE=${OUTPUT_RSE:-DUNE_US_FNAL_DISK_STAGE}
MAX_DISTANCE=${MAX_DISTANCE:-30}
GPU_MAX_DISTANCE=${GPU_MAX_DISTANCE:-100}

# stage 1: supera. dunesw v10_20_03d00 = the release of Nived's PDSP training chain
# (spine_workshop/setup.sh). cluster3d config and detector services were checked
# identical to his reco step (fcl dump diff).
SUPERA_FCLS="$TOP/fcl/run_supera_pdsp_data.fcl $TOP/fcl/supera_pdsp_data.fcl"
SUPERA_DUNE_VERSION=${SUPERA_DUNE_VERSION:-v10_20_03d00}
# Measured: ~32 s/event on a gpvm, peak RSS 4.9 GB locally but 6.4 GB on the grid
# (wf 22206), so request 7000 (HTCondor rounds to a 7.5 GB slot anyway).
SUPERA_RSS_MIB=${SUPERA_RSS_MIB:-7000}

# stage 2: SPINE. CPU by default: ~25 s/event with 1 thread on PDSP (10-event
# file ~5 min), so GPUs are not needed. SPINE_DEVICE=gpu switches to --gpu.
SPINE_DEVICE=${SPINE_DEVICE:-cpu}
SPINE_CPU_PROCS=${SPINE_CPU_PROCS:-1}
SPINE_CPU_RSS_MIB=${SPINE_CPU_RSS_MIB:-6000}
SPINE_CFG="full_chain_260906_data_composite.yaml"
SPINE14_SRC=${SPINE14_SRC:-$DEPS/spine}          # git tag v1.4.0
SPINEPROD_SRC=${SPINEPROD_SRC:-$DEPS/spine-prod}  # main 844e972
# protodune-sp_snapshot_260906.ckpt, named sha256(url)[:16].ckpt (SPINE cache name)
WEIGHTS_CKPT=${WEIGHTS_CKPT:-$DEPS/weights/34f9e97a42a59d62.ckpt}

# stage 3: CAF + merge. standard_cafmaker_PDSP.fcl is in duneana v10_26_00d04.
# The merge tool is built against that release's duneanaobj (v03_16_00).
CAF_FCL="standard_cafmaker_PDSP.fcl"
CAF_DUNE_VERSION=${CAF_DUNE_VERSION:-v10_26_00d04}
MERGE_SRC=${MERGE_SRC:-$DEPS/dune_ml_cafmaker}  # branch pdsp-duneanaobj-v03_16, built
MERGE_BIN=${MERGE_BIN:-merge_sources_data}
CAF_RSS_MIB=${CAF_RSS_MIB:-5000}

# ---- build tars ------------------------------------------------------------
for d in "$SPINE14_SRC/src" "$SPINEPROD_SRC/config" "$WEIGHTS_CKPT" "$MERGE_SRC/build/merge_sources_data"; do
  [ -e "$d" ] || { echo "missing $d: run $TOP/setup_deps.sh first"; exit 1; }
done
TARS=${TARS_DIR:-$TOP/tars}; mkdir -p "$TARS"
echo "== building tars in $TARS"
tar cf "$TARS/pdsp_cfg.tar" --transform 's/.*\///g' $SUPERA_FCLS

# SPINE 1.4 source + spine-prod configs + the pre-composed config
# (= submit.py --config infer/protodune-sp/full_chain_260906.yaml --apply-mods data)
STG=$(mktemp -d); mkdir -p "$STG/spine14/spine-prod"
cp -r "$SPINE14_SRC/src" "$STG/spine14/src"
cp -r "$SPINEPROD_SRC/config" "$SPINEPROD_SRC/DEFAULT_SPINE_VERSION" "$STG/spine14/spine-prod/"
cp "$TOP/fcl/$SPINE_CFG" "$STG/spine14/"
( cd "$SPINE14_SRC" && git describe --tags ) > "$STG/spine14/SPINE_VERSION"
( cd "$SPINEPROD_SRC" && git log -1 --format='%H %ci' ) > "$STG/spine14/SPINE_PROD_COMMIT"
find "$STG" -name __pycache__ -prune -exec rm -rf {} +
tar cf "$TARS/spine14.tar" -C "$STG" spine14; rm -rf "$STG"

tar cf "$TARS/weights_260906.tar" -C "$(dirname "$WEIGHTS_CKPT")" "$(basename "$WEIGHTS_CKPT")"

tar cf "$TARS/mergecode.tar" -C "$(dirname "$MERGE_SRC")" \
    "$(basename "$MERGE_SRC")/build/merge_sources_data" \
    "$(basename "$MERGE_SRC")/build/merge_sources_simulation" \
    "$(basename "$MERGE_SRC")/build/libdlp_data.so" \
    "$(basename "$MERGE_SRC")/build/libdlp_simulation.so" \
    "$(basename "$MERGE_SRC")/hdf5_lib/hdf5_install/lib"
ls -lh "$TARS"

# ---- upload to RCDS (dedup'd by content, so re-running is cheap) -----------
echo "== uploading to RCDS"
CFG_DIR=$(justin-cvmfs-upload "$TARS/pdsp_cfg.tar")
SPINE14_DIR=$(justin-cvmfs-upload "$TARS/spine14.tar")
WEIGHTS_DIR=$(justin-cvmfs-upload "$TARS/weights_260906.tar")
CODE_DIR=$(justin-cvmfs-upload "$TARS/mergecode.tar")
for d in "$CFG_DIR" "$SPINE14_DIR" "$WEIGHTS_DIR" "$CODE_DIR"; do
  a=2; until stat "$d" >/dev/null 2>&1; do echo "waiting for $d ..."; sleep $a; a=$((a<60?a*2:60)); done
done
echo "CFG_DIR=$CFG_DIR"; echo "SPINE14_DIR=$SPINE14_DIR"
echo "WEIGHTS_DIR=$WEIGHTS_DIR"; echo "CODE_DIR=$CODE_DIR"

echo "== MQL: $MQL_QUERY"
if [ "${DRY_RUN:-0}" = 1 ]; then echo "DRY_RUN=1: not creating a workflow"; exit 0; fi

# ---- create the workflow ---------------------------------------------------
WFFILE=$(mktemp)
justin create-workflow --description "PDSP reco -> larcv -> SPINE 260906 -> merged CAF" \
    --mql "$MQL_QUERY" --scope "$SCOPE" --workflow-id-file "$WFFILE"
WF=$(tail -1 "$WFFILE"); echo "workflow id = $WF"

justin create-stage --workflow-id "$WF" --stage-id 1 \
  --jobscript "$HERE/larcv.jobscript" \
  --env FCL_FILE="$CFG_DIR/run_supera_pdsp_data.fcl" \
  --env DUNE_VERSION="$SUPERA_DUNE_VERSION" --env DUNE_QUALIFIER="e26:prof" \
  --env NUM_EVENTS=-1 \
  --rss-mib "$SUPERA_RSS_MIB" --wall-seconds 28800 --max-distance "$MAX_DISTANCE" \
  --lifetime-days "$LIFETIME_DAYS" --output-rse "$OUTPUT_RSE" \
  --output-pattern-next-stage "*_larcv_*.root:larcv"

if [ "$SPINE_DEVICE" = "gpu" ]; then
  SPINE_STAGE_ARGS=( --gpu --rss-mib 8000 --wall-seconds 7200 --max-distance "$GPU_MAX_DISTANCE"
                     --classad HAS_CVMFS_dune_osgstorage_org=true )
else
  SPINE_STAGE_ARGS=( --processors "$SPINE_CPU_PROCS" --rss-mib "$SPINE_CPU_RSS_MIB"
                     --wall-seconds 28800 --max-distance "$MAX_DISTANCE" )
fi
justin create-stage --workflow-id "$WF" --stage-id 2 \
  --jobscript "$HERE/spine14.jobscript" \
  --env SPINE14_DIR="$SPINE14_DIR" --env SPINE_CFG="$SPINE_CFG" \
  --env WEIGHTS_DIR="$WEIGHTS_DIR" --env SPINE_DEVICE="$SPINE_DEVICE" \
  "${SPINE_STAGE_ARGS[@]}" \
  --lifetime-days "$LIFETIME_DAYS" --output-rse "$OUTPUT_RSE" \
  --output-pattern-next-stage "*_spine.h5:spine"

justin create-stage --workflow-id "$WF" --stage-id 3 \
  --jobscript "$HERE/merge.jobscript" \
  --env CAF_MODE="make" --env PANDORA_DATASET="$DATASET" \
  --env CAF_FCL="$CAF_FCL" \
  --env DUNE_VERSION="$CAF_DUNE_VERSION" --env DUNE_QUALIFIER="e26:prof" \
  --env CODE_TAR_DIR_LOCAL="$CODE_DIR" --env MERGE_BIN="$MERGE_BIN" \
  --rss-mib "$CAF_RSS_MIB" --wall-seconds 28800 --max-distance "$MAX_DISTANCE" \
  --lifetime-days "$LIFETIME_DAYS" --output-rse "$OUTPUT_RSE" \
  --output-pattern "*_merged_*.caf.root:merged-caf"

if [ "${SUBMIT:-1}" = 1 ]; then
  justin submit-workflow --workflow-id "$WF"
  echo "submitted workflow $WF"
else
  echo "workflow $WF created but NOT submitted: justin submit-workflow --workflow-id $WF"
fi
echo "outputs: justin show-stage-outputs --workflow-id $WF --stage-id N"
