# ProtoDUNE-SP: Pandora reco → larcv → SPINE 260906 → merged CAF (justIN)

One 3-stage justIN workflow over `pdsp_mc_reco:PDSPProd4a_MC_1GeV_reco1_sce_datadriven_v1_01`
(7710 files × 10 events, reco1 from v09_17_01).

| Stage | Jobscript | Software | What it does |
|---|---|---|---|
| 1 | `justin/larcv.jobscript` | dunesw v10_20_03d00 | `fcl/run_supera_pdsp_data.fcl`: cluster3d (`Cluster3DDUNE` module with standard_cluster3d params on `gaushit`, snippet Hit3D builder) + supera with `fcl/supera_pdsp_data.fcl` (data mode, no truth) → `<base>_larcv_<TS>.root` |
| 2 | `justin/spine14.jobscript` | SPINE 1.4.0 source on the CVMFS `spine-latest` (1.3.0) image, CPU | `full_chain_260906` + `data` modifier (pre-composed `fcl/full_chain_260906_data_composite.yaml`), weights from RCDS → `*_spine.h5` |
| 3 | `justin/merge.jobscript` | dunesw v10_26_00d04 (duneanaobj v03_16_00) | re-streams the reco file by name, `standard_cafmaker_PDSP.fcl` → CAF, `merge_sources_data` → `*_merged_*.caf.root` |

Private for now: the SPINE inference setup is still in test mode, please don't redistribute.

## Setup (once)

```bash
git clone git@github.com:pgranger23/pdsp_spine_chain.git
cd pdsp_spine_chain
# inside the SL7 container (see the header of setup_deps.sh for the apptainer command):
./setup_deps.sh     # ~15 min: SPINE v1.4.0 + spine-prod 844e972 + weights (sha256-checked)
                    # + dune_ml_cafmaker branch pdsp-duneanaobj-v03_16 with its HDF5 1.10.5 build
```
Everything lands in `deps/` (git-ignored); `DEPS_DIR=/elsewhere` puts it somewhere else.

## Submit

```bash
cd justin
htgettoken -a htvaultprod.fnal.gov -i dune
justin get-token
NFILES=2   ./submit_pdsp_chain.sh       # small test
NFILES=100 ./submit_pdsp_chain.sh       # default slice
NSKIP=100 NFILES=1000 ./submit_pdsp_chain.sh
DRY_RUN=1 ./submit_pdsp_chain.sh        # build + upload tars only
SUBMIT=0  ./submit_pdsp_chain.sh        # create the workflow, submit later by hand
SPINE_DEVICE=gpu ./submit_pdsp_chain.sh # GPU stage 2 (not needed, see timing)
```
Needs a valid `htgettoken` bearer token (RCDS upload) and `justin get-token` session.
The tars are written to `tars/` (`TARS_DIR=...` to change) and uploaded to RCDS; identical
content is deduplicated, so re-running is cheap. Outputs go to the submitter's `usertests` scope
with a 365-day lifetime (`LIFETIME_DAYS`).

## Production status
| Workflow | Files (`NSKIP`, `NFILES`) | Status |
|---|---|---|
| 22206, 22223, 22226 | 0–7 (tests) | 22226 = final config on files 6–7 (earlier ones used larreco Cluster3D) |
| 22227 | 8–107 (`NSKIP=8 NFILES=100`) | final config, 0 failures |

The dataset has 7710 files, so the next slice starts at `NSKIP=108`. Chunks of ~1000 files
are convenient. Full-dataset storage: ~1.8 TB larcv, ~100 GB h5, ~60 GB merged CAFs.

## Measured (Prod4a file `..._18803601_67_...`, 10 events, dunegpvm)

| Stage | Time | Peak RSS | Output |
|---|---|---|---|
| 1 supera | 32 s/event (cluster3d 24 s) → ~6 min/file | 4.9 GB | 236 MB larcv/file |
| 2 SPINE (CPU, 1 thread, num_workers 0) | 25 s/event (~30 s with Cluster3DDUNE) → ~5 min/file | 3.8 GB (5.5 GB with 1 worker) | ~13 MB h5/file (1.2 MB with larreco Cluster3D) |
| 3 CAFMaker + merge | 16 s/event → ~3 min/file | 3.2 GB | 7.8 MB CAF/file |

SPINE's log column "CPU memory" is `psutil.virtual_memory().used`, i.e. memory used by the
**whole node**, not the job. Ignore it; the RSS numbers above were sampled per process.

## Grid tests
- **wf 22206** (2 files): all 3 stages OK. File 67 merged CAF identical (SPINE interactions per
  event) to the local run. Stage-1 peak RSS 6.4 GB on the grid, hence the 7000 MiB request.
- **wf 22223** (4 files, `NSKIP=2`): stage 1 took ~12 min/file at Manchester/RAL (~70 s/event) but
  ~85 min/file at SURFsara (4-CPU slot, node load ~90, cluster3d 500 s/event). Slow but well inside
  the 8 h wall. SPINE and CAF+merge jobs ran at FNAL and took ~5 min/file each.
- Outputs land in Rucio datasets `usertests:{larcv,spine,merged-caf}-fnal-w<WF>s<N>p1`.

## Cluster3D vs Cluster3DDUNE (important)
Nived's two reference files differ only in the cluster3d module class (same parameters):
`pdsp_mpvmpr_reco.root` (Feb 2026, local test) uses larreco `Cluster3D`;
`/pnfs/dune/persistent/users/nivedpm/pdsp_mpvmpr_tune_reco.root` (Mar 2026, 50 events) uses
dunereco `Cluster3DDUNE`. On 3 Prod4a events the larcv is identical except `sparse3d_reco_chi2`:
`Cluster3D` writes chi2 = -1000 for ~63% of points (74% in Nived's Feb larcv), `Cluster3DDUNE`
gives real values (median 0.8). chi2 is the 2nd deghosting input (`num_input: 2`), and:

| cluster3d class | SPINE points kept / event | deposited sum | reco interactions |
|---|---|---|---|
| Cluster3D | 1.4k–3.1k | 2–4k | 13–32 |
| Cluster3DDUNE | 23k–31k | 19–24k | 60–72 |

(Pandora finds ~90 PFParticles/event.) The chain now uses **Cluster3DDUNE**, matching the tune
file exactly (cluster3d block + detector services diffed identical). `fcl/run_supera_pdsp_data_larrecoC3D.fcl`
keeps the other variant for reference. Grid tests 22206/22223 above were run *before* this switch
(Cluster3D); 22226 is the first with Cluster3DDUNE. To confirm with Nived.

The tune file's gaushit has an extra `fNextADCThreshold: 0`, but CandHitStandard reads
`NextADCThreshold` (default 0), so it is ignored: hit finding is identical.

## Validation done
- cluster3d block and Detector{Clocks,Properties}/LArProperties services: identical
  (fcl dump diff) to Nived's reco step in `pdsp_mpvmpr_tune_reco.root`.
- gaushit in Prod4a reco1 identical to Nived's (earlier check).
- Merge pairs events by (run, subrun, event) from `meta.pd_hd`, which the PDSP CAFMaker fills:
  10/10 events matched, 13–58 SPINE interactions per event.

## Known caveats
- SCE: Prod4a was simulated with SCE on; Nived's training chain had SCE off everywhere.
- Signal processing differs (Prod4a `wcls-sp` vs Nived `wcls-nf-sp`); gaushit itself is identical.
- Merge tool (existing behaviour): `SRRecoParticle.E` gets SPINE `ke` in **MeV**
  (the duneanaobj comment says GeV); interaction `Enu` is not filled.
- FNAL replicas of the input are on `tape_backed` dCache; stage 3 re-reads the reco file
  shortly after stage 1 did, so it should still be on disk.

## Layout
- `fcl/` supera driver + data config + composite SPINE config
- `justin/` the three jobscripts and `submit_pdsp_chain.sh`
- `setup_deps.sh` fetches/builds `deps/` (pinned versions at the top of the script)
- `tools/run_spine_local.sh` runs stage 2 interactively; `tools/memwatch.sh` samples per-process RSS
- `deps/`, `tars/` are generated and git-ignored
