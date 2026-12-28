#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/launchd-driver.sh"

pd_serve_result() {
  case $1 in
    C11.01) expected=routes_added_exact_https_removed_serve_restored ;;
    C11.02) expected=exact_paths_200_other_paths_404 ;;
    C11.15) expected=cached_certificate_not_counted_as_route ;;
    C11.16) expected=withdrawal_stopped_job_restored_serve_before_teardown ;;
    *) exit 64 ;;
  esac
}

pd_driver serve "$@"
