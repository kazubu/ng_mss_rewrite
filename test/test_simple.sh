#!/bin/sh
# Simple test to verify topology and configuration

if [ "$(id -u)" != "0" ]; then
    echo "Must run as root"
    exit 1
fi

# Determine script directory and change to it
SCRIPT_DIR=$(dirname "$(readlink -f "$0")")
cd "$SCRIPT_DIR" || {
    echo "ERROR: Failed to change to script directory: $SCRIPT_DIR"
    exit 1
}

# Source test helper functions
. "${SCRIPT_DIR}/test_helpers.sh"

FAILED=0
BUILDER_PID=""

cleanup() {
    echo ""
    echo "Cleaning up..."
    if [ -n "$BUILDER_PID" ]; then
        kill $BUILDER_PID 2>/dev/null || true
        wait $BUILDER_PID 2>/dev/null || true
    fi
    ngctl shutdown mss_bench_source: 2>/dev/null || true
    ngctl shutdown mss_bench_mss: 2>/dev/null || true
    ngctl shutdown mss_bench_hole: 2>/dev/null || true
}
trap cleanup EXIT INT TERM

echo "Cleaning up leftovers..."
pkill -f ng_builder_generic 2>/dev/null
ngctl shutdown mss_bench_source: 2>/dev/null
ngctl shutdown mss_bench_mss: 2>/dev/null
ngctl shutdown mss_bench_hole: 2>/dev/null

# Force reload module to test latest binary
echo "Reloading ng_mss_rewrite module..."
if kldstat | grep -q ng_mss_rewrite; then
    echo "Unloading existing ng_mss_rewrite module..."
    kldunload ng_mss_rewrite || {
        echo "ERROR: Failed to unload ng_mss_rewrite (may be in use)"
        exit 1
    }
    wait_for_module_unload ng_mss_rewrite 2 || true
fi

echo "Loading ng_mss_rewrite module..."
if [ -f "../ng_mss_rewrite.ko" ]; then
    echo "Loading local module: ../ng_mss_rewrite.ko"
    kldload ../ng_mss_rewrite.ko || {
        echo "ERROR: Failed to load ng_mss_rewrite.ko"
        exit 1
    }
else
    echo "Loading system module: ng_mss_rewrite"
    kldload ng_mss_rewrite || {
        echo "ERROR: Failed to load ng_mss_rewrite"
        exit 1
    }
fi

# Verify module is loaded
if ! kldstat | grep -q ng_mss_rewrite; then
    echo "ERROR: ng_mss_rewrite not loaded after kldload"
    exit 1
fi

echo "Module loaded successfully"

# Ensure dependencies are loaded
kldload ng_source 2>/dev/null || true
kldload ng_hole 2>/dev/null || true

# Build ng_builder_generic if needed
if [ ! -f ./ng_builder_generic ]; then
    echo "Building ng_builder_generic..."
    make ng_builder_generic || {
        echo "ERROR: Failed to build ng_builder_generic"
        exit 1
    }
fi

echo "Starting ng_builder_generic..."
./ng_builder_generic mss_bench > /tmp/ng_builder_mss_bench.log 2>&1 &
BUILDER_PID=$!

# Wait for topology nodes instead of a fixed sleep
if ! wait_for_nodes 5 mss_bench_source: mss_bench_mss: mss_bench_hole:; then
    echo "ERROR: Timeout waiting for mss_bench topology nodes"
    cat /tmp/ng_builder_mss_bench.log
    exit 1
fi

echo ""
echo "Listing nodes:"
ngctl list | grep mss_bench

echo ""
echo "Showing mss_bench_mss topology:"
ngctl show mss_bench_mss:

echo ""
echo "Testing setmss command:"
# Retry a few times: ngctl can transiently fail right after node creation
SETMSS_OK=0
for i in 1 2 3 4 5; do
    if ngctl msg mss_bench_mss: setmss "{ mss_ipv4=1400 mss_ipv6=1380 }"; then
        SETMSS_OK=1
        break
    fi
    sleep 0.2
done

if [ $SETMSS_OK -eq 1 ]; then
    echo "SUCCESS: setmss command worked!"
    echo ""
    echo "Getting MSS values:"
    ngctl msg mss_bench_mss: getmss || FAILED=1
else
    echo "FAILED: setmss command failed"
    FAILED=1
fi

echo "Done"
exit $FAILED
