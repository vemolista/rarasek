default:
    @just --list --unsorted

fmt:
    gleam format

check: test
    gleam format --check

test:
    gleam test

lint: 
    zizmor \
        --persona pedantic \
        --offline \
        --strict-collection \
        --no-progress .

# Run checks against all Gleam and OTP combinations
test-matrix:
    #!/bin/sh
    set -eu

    status=0
    for gleam in 1.18 1.19; do
        for otp in 28 29; do
            printf '\n=== Gleam %s / OTP %s ===\n' "$gleam" "$otp"
            if ! devenv --no-tui \
                --profile "gleam-$gleam" \
                --profile "otp-$otp" \
                shell -- sh -c 'gleam clean && just check'; then
                status=1
            fi
        done
    done

    exit "$status"

# Check the development environment is ready
doctor:
    @expected="$(git rev-parse --show-toplevel)"; \
    if [ "${DEVENV_ROOT:-}" = "$expected" ]; then \
        printf "✅ Devenv environment active\n"; \
    else \
        printf "❌ Devenv environment: wrong or inactive\n"; \
        echo   "       expected project: $expected"; \
        echo   "       active project: ${DEVENV_ROOT:-none}"; \
        exit 1; \
    fi
