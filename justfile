default:
    @just --list --unsorted

fmt:
    gleam format

check: test
    gleam format --check

test:
    gleam test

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
