#!/bin/bash
set -euo pipefail

root=@ROOT@
exec env BUN_BE_BUN=1 "$root/code/bin/omp" "$root/code/agy-plugins/underground/hooks/guard.mjs"
