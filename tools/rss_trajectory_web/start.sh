#!/usr/bin/env bash
set -e

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
python_bin=python3
if [[ "$OSTYPE" == msys* ]] && command -v python >/dev/null 2>&1; then
    python_bin=python
fi
if ! command -v "$python_bin" >/dev/null 2>&1; then
    printf '%s\n' 'Python 3 is required to start the RSS trajectory viewer.' >&2
    exit 127
fi

exec "$python_bin" -B "$script_dir/app.py" "$@"
