# shellcheck shell=bash

cleanup() {
  local rc=$? rm_rc=0 rm_err=''
  if [[ -n ${scratch:-} && ( -e $scratch || -L $scratch ) ]]; then
    rm_err=$(/bin/rm -rf -- "$scratch" 2>&1) || rm_rc=$?
    if (( rm_rc != 0 )); then
      printf 'cleanup: cannot remove scratch root %s (exit %s): %s\n' \
        "$scratch" "$rm_rc" "$(printf '%s\n' "$rm_err" | /usr/bin/tail -n 20)" >&2
      if (( rc == 0 )); then rc=1; fi
    fi
  fi
  exit "$rc"
}

c06_parse_stage_args() {
  while [[ $# -gt 0 ]]; do
    case $1 in
      --scratch-root)
        [[ $# -ge 2 ]] || { usage; exit 64; }
        scratch=$2
        shift 2
        ;;
      -h|--help) usage; exit 0 ;;
      *) usage; exit 64 ;;
    esac
  done
}

c06_require_scratch() {
  [[ -n $scratch && $scratch =~ ^/private/tmp/[A-Za-z0-9._-]+$ ]] ||
    skip '--scratch-root must name a new direct child of /private/tmp with a plain name'
  [[ ${scratch##*/} != . && ${scratch##*/} != .. ]] ||
    skip '--scratch-root must name a new direct child of /private/tmp with a plain name'
  [[ -d /private/tmp && ! -L /private/tmp ]] || skip '/private/tmp is not an existing directory'
  [[ ! -e $scratch && ! -L $scratch ]] || skip "scratch root $scratch must not already exist"
}

c06_find_repo() {
  local script=$1
  [[ $script == */* ]] || script=./$script
  repo=$(cd -P "${script%/*}/../.." && pwd -P) || skip 'cannot find the source tree'
  lib=$repo/core/lib/install-tool.bash
  [[ -f $lib && ! -L $lib && -f $repo/core/lib/base.bash && -f $repo/core/lib/exit-codes ]] ||
    skip "the production install library is missing under $repo/core/lib"
}

c06_require_stage_uid() {
  stage_uid=$(id -u _ugstage 2>/dev/null || true)
  [[ $stage_uid =~ ^[1-9][0-9]*$ ]] || skip 'the _ugstage account must exist with a nonzero uid'
  [[ $stage_uid != 0 ]] || skip '_ugstage must not be root'
}

c06_require_stage_group() {
  stage_gid=$(id -g _ugstage 2>/dev/null || true)
  [[ $stage_gid =~ ^[0-9]+$ ]] || skip 'cannot resolve the _ugstage group'
  stage_check=$(sudo -n -u _ugstage -- /usr/bin/id -u 2>&1 || true)
  [[ $stage_check == "$stage_uid" ]] ||
    skip "sudo -n -u _ugstage must work without a password and return uid $stage_uid (got '${stage_check:-none}')"
}

c06_require_sandbox_timeout() {
  sandbox_bin=$(command -v sandbox-exec 2>/dev/null || true)
  [[ -n $sandbox_bin && $sandbox_bin == /* && -x $sandbox_bin ]] ||
    skip 'sandbox-exec is missing; the production network isolation cannot run'
  unset -f timeout 2>/dev/null || true
  timeout_bin=$(command -v timeout 2>/dev/null || true)
  [[ -n $timeout_bin && $timeout_bin == /* && -x $timeout_bin ]] ||
    skip 'timeout is missing from the fixed PATH; the production start test has no limit'
}

c06_init_scratch() {
  # shellcheck source=core/lib/install-tool.bash disable=SC1091
  source "$lib"
  mkdir -- "$scratch" || die "cannot create scratch root $scratch"
  trap cleanup EXIT
  chown root:wheel "$scratch" || die 'cannot set scratch root owner'
  chmod 755 "$scratch" || die 'cannot set scratch root mode 755'
}
