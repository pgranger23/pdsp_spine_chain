#!/bin/bash
# Fetch and build everything justin/submit_pdsp_chain.sh packs into its RCDS tars:
#   deps/spine            SPINE source, tag v1.4.0 (run on top of the 1.3.0 cvmfs image)
#   deps/spine-prod       spine-prod configs, pinned commit
#   deps/weights/<hash>.ckpt  full_chain_260906 weights, named as SPINE's download cache
#   deps/dune_ml_cafmaker merge tool (pdsp branch) + its private HDF5 1.10.5 build
#
# Run once, inside the SL7 container (UPS e26 products), from a fresh shell:
#   /cvmfs/oasis.opensciencegrid.org/mis/apptainer/current/bin/apptainer shell --shell=/bin/bash \
#     -B /cvmfs,/exp,/nashome,/pnfs/dune,/opt,/run/user,/etc/hostname,/etc/hosts,/etc/krb5.conf --ipc --pid \
#     /cvmfs/singularity.opensciencegrid.org/fermilab/fnal-dev-sl7:latest
#   ./setup_deps.sh            # ~15 min, mostly the HDF5 build
# Re-running skips the parts that are already there.
set -eo pipefail
TOP="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEPS=${DEPS_DIR:-$TOP/deps}

SPINE_REPO=https://github.com/DeepLearnPhysics/spine.git
SPINE_TAG=v1.4.0                                        # 4726e068f17e
SPINEPROD_REPO=https://github.com/DeepLearnPhysics/spine-prod.git
SPINEPROD_COMMIT=844e97287414f0bf83b6245e75aee4a6ca9b4927
WEIGHTS_URL=https://s3df.slac.stanford.edu/data/neutrino/spine/weights/protodune-sp/protodune-sp_snapshot_260906.ckpt
WEIGHTS_SHA256=754b45de7d03e868153fde1fc260d2be65d181e82ab232c64e302c83e4850c66
MERGE_REPO=https://github.com/pgranger23/dune_ml_cafmaker.git
MERGE_COMMIT=475bdca                                    # branch pdsp-duneanaobj-v03_16
HDF5_TAG=hdf5-1_10_5

mkdir -p "$DEPS"

# ---- SPINE + spine-prod (pure python, nothing to build) ---------------------
if [ ! -d "$DEPS/spine" ]; then
  git clone -q --branch "$SPINE_TAG" "$SPINE_REPO" "$DEPS/spine"
fi
if [ ! -d "$DEPS/spine-prod" ]; then
  git clone -q "$SPINEPROD_REPO" "$DEPS/spine-prod"
  git -C "$DEPS/spine-prod" checkout -q "$SPINEPROD_COMMIT"
fi

# ---- weights, cached under SPINE's own name: sha256(url)[:16].ckpt ----------
CKPT="$DEPS/weights/$(printf %s "$WEIGHTS_URL" | sha256sum | cut -c1-16).ckpt"
if [ ! -s "$CKPT" ]; then
  mkdir -p "$DEPS/weights"
  curl -fsSL --retry 3 -o "$CKPT.part" "$WEIGHTS_URL"
  mv "$CKPT.part" "$CKPT"
fi
echo "$WEIGHTS_SHA256  $CKPT" | sha256sum -c -

# ---- merge tool: HDF5 C++ (not usable from UPS for e26), then cmake --------
M="$DEPS/dune_ml_cafmaker"
if [ ! -d "$M" ]; then
  git clone -q "$MERGE_REPO" "$M"
  git -C "$M" checkout -q "$MERGE_COMMIT"
fi
set +e   # the UPS setup scripts are not -e clean
source /cvmfs/dune.opensciencegrid.org/products/dune/setup_dune.sh >/dev/null 2>&1
source "$M/setup.sh"                                  # cmake + duneanaobj v03_16_00 (gcc 12)
set -e
command -v cmake >/dev/null && [ -n "$DUNEANAOBJ_DIR" ] || { echo "UPS setup of cmake/duneanaobj failed"; exit 1; }
H="$M/hdf5_lib"
if [ ! -f "$H/hdf5_install/lib/libhdf5_cpp.so" ]; then
  [ -d "$H/hdf5_src" ] || git clone -q --branch "$HDF5_TAG" https://github.com/HDFGroup/hdf5.git "$H/hdf5_src"
  cmake -S "$H/hdf5_src" -B "$H/hdf5_build" -DCMAKE_CXX_COMPILER=g++ -DCMAKE_CXX_STANDARD=17 \
        -DCMAKE_INSTALL_PREFIX="$H/hdf5_install" -DBUILD_TESTING=OFF -DHDF5_BUILD_EXAMPLES=OFF > "$H/cmake.log"
  make -C "$H/hdf5_build" -j"$(nproc)" install > "$H/make.log"
fi
if [ ! -x "$M/build/merge_sources_data" ]; then
  cmake -S "$M" -B "$M/build" -DHDF5_DIR="$H/hdf5_install/share/cmake/hdf5" > "$M/cmake.log"
  make -C "$M/build" -j"$(nproc)" > "$M/make.log"
fi
ls -l "$M/build/merge_sources_data" "$M/build/libdlp_data.so"
echo "deps ready in $DEPS"
