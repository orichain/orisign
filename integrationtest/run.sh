#!/bin/sh
# Orisign isolated integration test harness.
#
# Every invocation creates a timestamped working copy under
# integrationtest/build/<run-id>/ and writes one log directory per run under
# integrationtest/logs/<run-id>/. The original checkout is never built in.
#
# GPU support is optional. --cpu-only hides nvcc from PATH and unsets
# CUDA_PATH to simulate a CUDA-less Linux host; it is not an OpenBSD test and
# does not replace one.
#
# Prerequisites: POSIX sh, tar, GNU make (gmake on BSD), a C compiler and GMP.
# No package installation is performed. ASan/UBSan is skipped on OpenBSD
# unless FORCE_ASAN=1 is set.

set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
REPO=$(CDPATH= cd -- "$ROOT/.." && pwd)
JOBS=${JOBS:-4}
host_os=$(uname -s 2>/dev/null || printf 'unknown')

CPU_ONLY=0
BUILD_DIR=
LOG_DIR=
SUMMARY=
INTERRUPTED=0
RUN_ID=${RUN_ID:-}
CMD=
nvcc_before=
nvcc_after=
commit=unknown
branch=unknown
dirty=unknown

usage() {
    cat <<'EOF'
Usage: integrationtest/run.sh [--cpu-only] <command>

Commands:
  make | build        isolated make
  bench               isolated make bench
  test-attacks        isolated make test-attacks
  test-forgery        isolated make test-forgery
  test-asan           isolated make test-asan (skipped on OpenBSD by default)
  quick               make + bench + test-attacks
  all | full          make + bench + test-attacks + test-forgery + test-asan
  logs [run-id]       show summary.log of a run (default: latest)
  clean [--logs]      delete integrationtest/build (and logs with --logs)

Options:
  --cpu-only          hide nvcc from PATH and unset CUDA_PATH. This simulates
                      a CUDA-less Linux host; it is not an OpenBSD test.

Environment:
  CC=...              compiler passed to make
  JOBS=N              parallel make jobs (default 4)
  MAKE=...            make binary (default: gmake if present, else make)
  RUN_ID=...          run identifier; sanitized to [A-Za-z0-9._-]
  FORCE_ASAN=1        try test-asan on OpenBSD instead of skipping it
  KEEP_BUILD=1        keep the build copy after an interrupted run

Long tests: test-forgery can run up to 1800 s and ASan is slower than the
normal harness. Use `quick` for a short check and `all` for the full suite.
EOF
}

die() {
    printf 'error: %s\n' "$*" >&2
    exit 1
}

cleanup() {
    rc=$?
    trap - 0
    if [ "$INTERRUPTED" -eq 1 ]; then
        if [ -n "$SUMMARY" ] && [ -f "$SUMMARY" ]; then
            printf '\nresult: INTERRUPTED\n' >> "$SUMMARY"
        fi
        if [ -n "$LOG_DIR" ] && [ -d "$LOG_DIR" ]; then
            rm -f "$LOG_DIR/source.tar"
        fi
        if [ "${KEEP_BUILD:-0}" != "1" ] && [ -n "$BUILD_DIR" ] && [ -d "$BUILD_DIR" ]; then
            rm -rf "$BUILD_DIR"
            printf 'interrupted: removed build copy %s\n' "$BUILD_DIR" >&2
        fi
    fi
    exit "$rc"
}

on_signal() {
    INTERRUPTED=1
    exit 130
}

trap cleanup 0
trap on_signal 1 2 15

make_command() {
    if [ -n "${MAKE:-}" ]; then
        printf '%s\n' "$MAKE"
    elif command -v gmake >/dev/null 2>&1; then
        printf '%s\n' gmake
    else
        printf '%s\n' make
    fi
}

sanitize_run_id() {
    raw=${RUN_ID:-$(date -u +%Y%m%dT%H%M%SZ)-$$}
    safe=$(printf '%s' "$raw" | tr -c 'A-Za-z0-9._-' '-' | cut -c1-64)
    case "$safe" in
        ''|'.'|'..')
            die "invalid RUN_ID after sanitizing: $raw"
            ;;
    esac
    printf '%s\n' "$safe"
}

hide_nvcc() {
    old_ifs=$IFS
    IFS=:
    new_path=
    for dir in $PATH; do
        if [ -x "$dir/nvcc" ]; then
            continue
        fi
        if [ -n "$new_path" ]; then
            new_path="$new_path:$dir"
        elif [ -n "$dir" ]; then
            new_path="$dir"
        fi
    done
    IFS=$old_ifs
    PATH=$new_path
    export PATH
    unset CUDA_PATH 2>/dev/null || true
    hash -r 2>/dev/null || true
    if command -v nvcc >/dev/null 2>&1; then
        die "failed to hide nvcc from PATH"
    fi
}

git_meta() {
    commit=unknown
    branch=unknown
    dirty=unknown
    if command -v git >/dev/null 2>&1; then
        commit=$(git -C "$REPO" rev-parse --short HEAD 2>/dev/null || printf 'unknown')
        branch=$(git -C "$REPO" rev-parse --abbrev-ref HEAD 2>/dev/null || printf 'unknown')
        if [ -n "$(git -C "$REPO" status --porcelain 2>/dev/null || true)" ]; then
            dirty=yes
        else
            dirty=no
        fi
    fi
}

archive_tree() (
    cd "$REPO" || exit 1
    tar -cf "$1" \
        --exclude='./.git' --exclude='.git' \
        --exclude='./draft' --exclude='draft' \
        --exclude='./integrationtest' --exclude='integrationtest' \
        --exclude='./.env*' --exclude='.env*' \
        --exclude='*.key' --exclude='*.pem' \
        --exclude='*.o' --exclude='*.a' --exclude='*.so' --exclude='*.dylib' \
        --exclude='*.core' --exclude='.cache' \
        --exclude='compile_commands.json' --exclude='clangd.core' \
        --exclude='fc-cache.core' \
        --exclude='./orisign' \
        --exclude='./bench_mlkem' --exclude='./bench_gpu_verify' \
        --exclude='./test_sig_attacks' --exclude='./test_sig_attacks_asan' \
        --exclude='./test_forgery' \
        --exclude='./test/test_orisign' --exclude='./test/test_attack' \
        .
)

copy_tree() {
    if (set -o pipefail) 2>/dev/null; then
        (
            set -o pipefail
            archive_tree - | tar -xf - -C "$BUILD_DIR"
        )
        return $?
    fi

    # Keep separate exit statuses on shells without pipefail.
    tarball="$LOG_DIR/source.tar"
    if ! archive_tree "$tarball"; then
        rm -f "$tarball"
        return 1
    fi
    if ! tar -xf "$tarball" -C "$BUILD_DIR"; then
        rm -f "$tarball"
        return 1
    fi
    rm -f "$tarball"
    return 0
}

write_meta() {
    git_meta
    {
        printf 'run_id: %s\n' "$RUN_ID"
        printf 'date: %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
        printf 'repo: %s\n' "$REPO"
        printf 'commit: %s\n' "$commit"
        printf 'branch: %s\n' "$branch"
        printf 'dirty: %s\n' "$dirty"
        printf 'host: %s\n' "$host_os"
        printf 'cpu_only_simulation: %s\n' "$CPU_ONLY"
        printf 'nvcc_before: %s\n' "$nvcc_before"
        printf 'nvcc_after: %s\n' "$nvcc_after"
        printf 'make: %s\n' "$MAKE_CMD"
        printf 'jobs: %s\n' "$JOBS"
        printf 'cc: %s\n' "${CC:-default}"
        printf 'uname: %s\n' "$(uname -a 2>/dev/null || printf 'unknown')"
    } > "$LOG_DIR/meta.txt"
}

run_step() {
    step=$1
    shift
    log="$LOG_DIR/$step.log"
    start=$(date +%s)
    printf '==> %s: %s\n' "$step" "$*"
    if "$@" >"$log" 2>&1; then
        rc=0
    else
        rc=$?
    fi
    end=$(date +%s)
    elapsed=$((end - start))
    if [ "$rc" -eq 0 ]; then
        printf 'PASS  %-14s %ss  %s\n' "$step" "$elapsed" "$log"
        printf 'PASS\t%s\t%ss\t%s\n' "$step" "$elapsed" "$*" >> "$SUMMARY"
    else
        printf 'FAIL  %-14s %ss  %s\n' "$step" "$elapsed" "$log"
        printf 'FAIL\t%s\t%ss\t%s\n' "$step" "$elapsed" "$*" >> "$SUMMARY"
        printf '\n--- last 40 lines: %s ---\n' "$log"
        tail -n 40 "$log" || true
    fi
    return "$rc"
}

skip_step() {
    step=$1
    reason=$2
    log="$LOG_DIR/$step.log"
    printf 'SKIP: %s\n' "$reason" > "$log"
    printf 'SKIP  %-14s %s\n' "$step" "$reason"
    printf 'SKIP\t%s\t-\t%s\n' "$step" "$reason" >> "$SUMMARY"
}

make_step() {
    step=$1
    target=$2
    set -- "$MAKE_CMD" -C "$BUILD_DIR" "$target" -j"$JOBS"
    if [ "$CPU_ONLY" -eq 1 ]; then
        set -- "$@" HAVE_CUDA=0
    fi
    if [ -n "${CC:-}" ]; then
        set -- "$@" "CC=$CC"
    fi
    run_step "$step" "$@"
}

run_asan() {
    if [ "$host_os" = "OpenBSD" ] && [ "${FORCE_ASAN:-0}" != "1" ]; then
        skip_step test-asan "OpenBSD sanitizer support is not assumed; set FORCE_ASAN=1 to try"
        return 0
    fi
    make_step test-asan test-asan
}

execute() {
    case "$1" in
        make|build)
            make_step build all || return 1
            ;;
        bench)
            make_step bench bench || return 1
            ;;
        test-attacks)
            make_step test-attacks test-attacks || return 1
            ;;
        test-forgery)
            make_step test-forgery test-forgery || return 1
            ;;
        test-asan)
            run_asan || return 1
            ;;
        quick)
            make_step build all || return 1
            make_step bench bench || return 1
            make_step test-attacks test-attacks || return 1
            ;;
        all|full)
            make_step build all || return 1
            make_step bench bench || return 1
            make_step test-attacks test-attacks || return 1
            make_step test-forgery test-forgery || return 1
            run_asan || return 1
            ;;
    esac
    return 0
}

fail_prepare() {
    printf '\nsetup_error: %s\n' "$1" >> "$SUMMARY"
    finalize FAIL
    rm -rf "$BUILD_DIR"
    die "$1"
}

prepare_run() {
    RUN_ID=$(sanitize_run_id)
    build_path="$ROOT/build/$RUN_ID"
    log_path="$ROOT/logs/$RUN_ID"
    [ ! -e "$build_path" ] || die "run already exists: $build_path"
    [ ! -e "$log_path" ] || die "run already exists: $log_path"
    mkdir -p "$ROOT/build" "$ROOT/logs"
    mkdir "$log_path" || die "cannot reserve run log directory: $log_path"
    LOG_DIR=$log_path
    if ! mkdir "$build_path"; then
        rmdir "$LOG_DIR" || true
        LOG_DIR=
        die "cannot reserve run build directory: $build_path"
    fi
    BUILD_DIR=$build_path
    SUMMARY="$LOG_DIR/summary.log"
    {
        printf 'run_id: %s\n' "$RUN_ID"
        printf 'started: %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
        printf 'command: %s\n\n' "$CMD"
    } > "$SUMMARY"
    write_meta
    if ! run_step snapshot copy_tree; then
        fail_prepare "failed to copy the working tree"
    fi
    if [ ! -f "$BUILD_DIR/Makefile" ]; then
        fail_prepare "copy is missing Makefile"
    fi
    if ! make_step clean clean; then
        fail_prepare "make clean failed in the isolated copy"
    fi
}

finalize() {
    result=$1
    {
        printf '\nresult: %s\n' "$result"
        printf 'log_dir: %s\n' "$LOG_DIR"
    } >> "$SUMMARY"
    printf '\n=== integration test summary (%s) ===\n' "$RUN_ID"
    cat "$SUMMARY"
    printf 'logs: %s\n' "$LOG_DIR"
}

show_logs() {
    [ "$#" -le 1 ] || die "usage: $0 logs [run-id]"
    summary=
    if [ "$#" -eq 1 ]; then
        case "$1" in
            ''|'.'|'..'|*[!A-Za-z0-9._-]*)
                die "invalid run id: $1"
                ;;
        esac
        summary="$ROOT/logs/$1/summary.log"
    else
        for candidate in "$ROOT"/logs/*/summary.log \
            "$ROOT"/logs/.[!.]*/summary.log "$ROOT"/logs/..?*/summary.log; do
            [ -f "$candidate" ] || continue
            if [ -z "$summary" ] || [ "$candidate" -nt "$summary" ]; then
                summary=$candidate
            fi
        done
    fi
    [ -f "$summary" ] || die "no run logs found"
    cat "$summary"
    printf 'log_dir: %s\n' "${summary%/summary.log}"
}

clean_runs() {
    remove_logs=0
    case "${1:-}" in
        "")
            ;;
        --logs)
            remove_logs=1
            ;;
        *)
            die "usage: $0 clean [--logs]"
            ;;
    esac
    [ "$#" -le 1 ] || die "usage: $0 clean [--logs]"
    rm -rf "$ROOT/build"
    printf 'removed build copies under %s\n' "$ROOT/build"
    if [ "$remove_logs" -eq 1 ]; then
        rm -rf "$ROOT/logs"
        printf 'removed logs under %s\n' "$ROOT/logs"
    fi
}

case "$JOBS" in
    ''|*[!0-9]*)
        die "JOBS must be a positive integer"
        ;;
esac
[ "$JOBS" -ge 1 ] || die "JOBS must be a positive integer"

while [ "$#" -gt 0 ]; do
    case "$1" in
        --cpu-only)
            CPU_ONLY=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        --)
            shift
            break
            ;;
        -*)
            die "unknown option: $1"
            ;;
        *)
            break
            ;;
    esac
done

if [ "$#" -eq 0 ]; then
    usage
    exit 1
fi

CMD=$1
shift

nvcc_before=$(command -v nvcc 2>/dev/null || true)
if [ "$CPU_ONLY" -eq 1 ]; then
    hide_nvcc
fi
nvcc_after=$(command -v nvcc 2>/dev/null || true)

case "$CMD" in
    logs)
        show_logs "$@"
        ;;
    clean)
        clean_runs "$@"
        ;;
    make|build|bench|test-attacks|test-forgery|test-asan|quick|all|full)
        [ "$#" -eq 0 ] || die "$CMD does not take arguments"
        command -v tar >/dev/null 2>&1 || die "tar is required"
        MAKE_CMD=$(make_command)
        command -v "$MAKE_CMD" >/dev/null 2>&1 || \
            die "GNU make is required; install gmake or set MAKE"
        if ! "$MAKE_CMD" --version 2>/dev/null | grep -q 'GNU Make'; then
            die "GNU make is required; install gmake or set MAKE"
        fi
        prepare_run
        if execute "$CMD"; then
            finalize PASS
        else
            finalize FAIL
            exit 1
        fi
        ;;
    *)
        usage
        exit 1
        ;;
esac
