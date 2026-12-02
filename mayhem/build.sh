#!/usr/bin/env bash
#
# mayhem/build.sh — build this repo's fuzz harness(es). EDIT per repo.
#
# Runs inside the commit image (mayhem/Dockerfile) as `mayhem` in /mayhem. The base image
# (ghcr.io/savantenvs/base) already exports the build contract — use these, don't redefine:
#   CC, CXX             stock clang / clang++
#   LIB_FUZZING_ENGINE  -fsanitize=fuzzer   (link into each harness that has a LLVMFuzzer entry)
#   SANITIZER_FLAGS     -fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer
#                       (ASan + UBSan, both set to HALT — so Mayhem catches memory AND UB defects)
#   DEBUG_FLAGS         -g -gdwarf-3   (DWARF debug info — always on for fuzz/standalone builds,
#                       independent of the sanitizer off-switch; DWARF version must be < 4)
#   RUST_DEBUG_FLAGS    -C debuginfo=2 -C force-frame-pointers=yes -C llvm-args=-gdwarf-3
#                       (thread through RUSTFLAGS on every cargo-fuzz build)
#   GO_DEBUG_FLAGS      -gcflags=all=-N -l
#                       (thread through go build / go-fuzz-build so the linked ELF keeps symbols)
#   SRC                 /mayhem (the repo source)
#
# Contract: build EVERYTHING here — one runnable binary per fuzz harness, AND the project's test
# suite (so mayhem/test.sh only has to RUN it, never compile). Keep it ADDITIVE (build upstream as
# upstream documents; don't edit upstream files). IMPORTANT: build the PROJECT ITSELF with
# $SANITIZER_FLAGS and $DEBUG_FLAGS (not just the harness) so the fuzzed code is instrumented
# AND carries DWARF < 4 symbols — otherwise ASan/UBSan only see the harness, not the library
# you're trying to find bugs in, and backtraces won't resolve project source lines. Build the TEST
# suite with the project's NORMAL flags (a clean, independent build) so test.sh stays an honest
# functional oracle and won't false-fail on benign UB. Leave the test binary/runner where test.sh
# expects it.
set -euo pipefail

# clang rejects SOURCE_DATE_EPOCH='' (empty) — it must be unset or a valid integer.
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH

# Build knobs come from the ENVIRONMENT (overridable), with sane defaults — no if-statements,
# just parameter-expansion fallbacks. Default sanitizers are the base's ASan+UBSan (halting); override
# per build via the Dockerfile's `--build-arg SANITIZER_FLAGS="..."`.
# NB: SANITIZER_FLAGS uses `=` (no colon) on purpose — `=` only fills when the var is UNSET, so an
# explicit EMPTY value (`--build-arg SANITIZER_FLAGS=`) is honored and builds with NO sanitizers
# (useful when you want the program's natural crash / full backtrace, not an ASan report). The other
# knobs use `:=` (default on empty too). MAYHEM_JOBS sets build parallelism (falls back to nproc).
: "${SANITIZER_FLAGS=-fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer}"
# DEBUG_FLAGS carries DWARF debug info INDEPENDENTLY of the sanitizer off-switch (so an empty
# SANITIZER_FLAGS still yields DWARF symbols). DWARF MUST be < 4 (Mayhem triage can't read >=4); clang-19's
# plain `-g` emits DWARF-5, so `-gdwarf-3` is explicit. Apply $DEBUG_FLAGS to the fuzz/harness/standalone
# builds (NOT the test/oracle build). Rust/Go carry the same intent via their language flags below.
: "${DEBUG_FLAGS:=-g -gdwarf-3}"
: "${RUST_DEBUG_FLAGS:=-C debuginfo=2 -C force-frame-pointers=yes -C llvm-args=-gdwarf-3}"
: "${GO_DEBUG_FLAGS:=-gcflags=all=-N -l}"
: "${CC:=clang}" ; : "${CXX:=clang++}" ; : "${LIB_FUZZING_ENGINE:=-fsanitize=fuzzer}"
: "${MAYHEM_JOBS:=$(nproc)}"
# COVERAGE_FLAGS: empty by default → no effect on the normal oracle build. Set it via the Dockerfile's
# `--build-arg COVERAGE_FLAGS="-fprofile-instr-generate -fcoverage-mapping"` to instrument the TEST
# build for source-coverage measurement (how much of the project the test suite actually exercises —
# a quality signal for the oracle; complements the anti-reward-hack sabotage check). APPEND it to the
# test build's compile+link flags in step 3 (NOT the fuzz build); after `test.sh` runs, merge with
# `llvm-profdata` and report with `llvm-cov`. Empty value is honored (`=`, not `:=`).
: "${COVERAGE_FLAGS=}"
export SANITIZER_FLAGS DEBUG_FLAGS RUST_DEBUG_FLAGS GO_DEBUG_FLAGS CC CXX LIB_FUZZING_ENGINE MAYHEM_JOBS COVERAGE_FLAGS

cd "$SRC"

MOC=/usr/lib/qt6/libexec/moc
[ -x "$MOC" ] || MOC="$(command -v moc-qt6 || command -v moc)"
QT_FUZZ_CFLAGS="$(pkg-config --cflags Qt6Widgets Qt6Gui Qt6Core) -fPIC -std=c++17"
QT_FUZZ_LIBS="$(pkg-config --libs Qt6Widgets Qt6Gui Qt6Core)"

# 1) The project code the harnesses reach: label_img.cpp (+ its moc), with the sanitizer and DWARF-3
#    flags. Build dirs are named build-* so upstream's .gitignore (*build-*) covers them.
F="$SRC/mayhem/build-fuzz"
mkdir -p "$F"
"$MOC" "$SRC/label_img.h" -o "$F/moc_label_img.cpp"
$CXX $SANITIZER_FLAGS $DEBUG_FLAGS -c "$SRC/mayhem/lsan_off.cc" -o "$F/lsan_off.o"
$CC $SANITIZER_FLAGS $DEBUG_FLAGS -c "$STANDALONE_FUZZ_MAIN" -o "$F/standalone_main.o"
# Objects twice: with SanitizerCoverage for the libFuzzer binaries (-fsanitize=fuzzer-no-link), and
# without it for the standalone reproducers (which must also link with SANITIZER_FLAGS empty).
for v in fuzz standalone; do
  cov=""; [ "$v" = fuzz ] && cov="-fsanitize=fuzzer-no-link"
  for src in "$SRC/label_img.cpp" "$F/moc_label_img.cpp" "$SRC/mayhem/harnesses/fuzz_label_file.cpp" \
             "$SRC/mayhem/harnesses/fuzz_image_file.cpp"; do
    $CXX $SANITIZER_FLAGS $DEBUG_FLAGS $cov -O1 $QT_FUZZ_CFLAGS -I"$SRC" -I"$SRC/mayhem/harnesses" \
        -c "$src" -o "$F/$(basename "${src%.cpp}").$v.o"
  done
done

# 2) Each harness twice: libFuzzer binary and run-once standalone reproducer.
for h in label_file image_file; do
  $CXX $SANITIZER_FLAGS $DEBUG_FLAGS $LIB_FUZZING_ENGINE "$F/fuzz_$h.fuzz.o" "$F/label_img.fuzz.o" \
      "$F/moc_label_img.fuzz.o" "$F/lsan_off.o" $QT_FUZZ_LIBS -o "/mayhem/fuzz_$h"
  $CXX $SANITIZER_FLAGS $DEBUG_FLAGS "$F/standalone_main.o" "$F/fuzz_$h.standalone.o" "$F/label_img.standalone.o" \
      "$F/moc_label_img.standalone.o" "$F/lsan_off.o" $QT_FUZZ_LIBS -o "/mayhem/fuzz_$h-standalone"
done

# 3) Upstream's own QtTest suites, with NORMAL flags (no sanitizers): tests/test_label_img.pro and
#    tests/test_cloud_labeler.pro (UNIT_TEST, no network use). test_yolo_detector/test_inference need
#    ONNX Runtime, which this image does not ship.
T="$SRC/mayhem/build-tests"
mkdir -p "$T"
"$MOC" "$SRC/tests/test_label_img.cpp" -o "$T/test_label_img.moc"
"$MOC" "$SRC/label_img.h" -o "$T/moc_label_img.cpp"
$CXX -O1 $COVERAGE_FLAGS $(pkg-config --cflags Qt6Widgets Qt6Gui Qt6Test Qt6Core) -fPIC -std=c++17 \
    -I"$SRC" -I"$T" "$SRC/tests/test_label_img.cpp" "$SRC/label_img.cpp" "$T/moc_label_img.cpp" \
    $(pkg-config --libs Qt6Widgets Qt6Gui Qt6Test Qt6Core) -o "$T/test_label_img"
"$MOC" -DUNIT_TEST "$SRC/tests/test_cloud_labeler.cpp" -o "$T/test_cloud_labeler.moc"
"$MOC" -DUNIT_TEST "$SRC/cloud_labeler.h" -o "$T/moc_cloud_labeler.cpp"
$CXX -O1 $COVERAGE_FLAGS -DUNIT_TEST $(pkg-config --cflags Qt6Network Qt6Test Qt6Core) -fPIC -std=c++17 \
    -I"$SRC" -I"$T" "$SRC/tests/test_cloud_labeler.cpp" "$SRC/cloud_labeler.cpp" "$T/moc_cloud_labeler.cpp" \
    $(pkg-config --libs Qt6Network Qt6Test Qt6Core) -o "$T/test_cloud_labeler"
