# shellcheck shell=bash

die() {
  local msg=$1 code=${2:-1}
  printf 'FAIL: %s\n' "$msg" >&2
  exit "$code"
}

step() {
  printf '\n== %s ==\n' "$1"
}

ok() {
  printf 'ok: %s\n' "$1"
}

mode_of() {
  /usr/bin/stat -f '%Lp' "$1"
}

uid_of() {
  /usr/bin/stat -f '%u' "$1"
}

file_hash() {
  /usr/bin/shasum -a 256 "$1" | /usr/bin/awk '{ print $1 }'
}

short() {
  local s=$1
  printf '%s' "${s:0:12}"
}

shq() {
  local s=$1 msg=${2:-'a path for ssh is not safe to quote'}
  case $s in
    *"'"*|*$'\n'*|*$'\r'*) die "$msg" 77 ;;
  esac
  printf "'%s'" "$s"
}

g() {
  local git_bin=${GIT:-${PS_GIT:-/usr/bin/git}}
  GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0 \
    "$git_bin" -c core.hooksPath=/dev/null -c core.fsmonitor=false -c core.autocrlf=false \
    -c commit.gpgsign=false -c user.name=proof -c user.email=proof@example.invalid "$@"
}

current_target() {
  "$RUBY" -e 'puts File.readlink(ARGV[0])' "$folder/config/current"
}

runtime_exists() {
  local plist=${DAEMON_PLIST:-/Library/LaunchDaemons/underground.tools.plist}
  local label=${DAEMON_LABEL:-underground.tools}
  if [[ -e $plist || -L $plist ]] || /bin/launchctl print "system/$label" >/dev/null 2>&1; then return 0; fi
  if [[ -n ${installed_host:-} && ( -e $installed_host || -L $installed_host ) ]]; then return 0; fi
  if [[ -n ${folder:-} ]]; then
    [[ -e $folder/bin || -L $folder/bin || -e $folder/lib || -L $folder/lib ]] && return 0
  fi
  if [[ -n ${owner_home:-} ]]; then
    [[ -e $owner_home/Library/LaunchAgents/underground.sources.plist ||
       -L $owner_home/Library/LaunchAgents/underground.sources.plist ]] && return 0
  fi
  if [[ -n ${owner_uid:-} ]] && /bin/launchctl print "gui/$owner_uid/underground.sources" >/dev/null 2>&1; then return 0; fi
  return 1
}

proof_cleanup_tmp() {
  local dir=$1 pattern=${2:-} out='' rc=0
  if [[ -n ${dir:-} && -d $dir && ( -z $pattern || $dir == $pattern ) ]]; then
    /bin/chmod -R -- u+rwx "$dir" 2>/dev/null || true
    out=$(/bin/rm -rf -- "$dir" 2>&1) || rc=$?
    if (( rc != 0 )); then
      printf 'cleanup: cannot remove %s (exit %s): %s\n' \
        "$dir" "$rc" "$(printf '%s\n' "$out" | /usr/bin/tail -n 20)" >&2
    fi
  fi
}

cleanup() {
  proof_cleanup_tmp "${work:-}"
}

json_field() {
  local file=$1 expr=$2 ruby=${JSON_RUBY:-${RUBY:-${PS_RUBY:-${PR_RUBY:-/usr/bin/ruby}}}}
  "$ruby" -rjson -e '
begin
  file = ARGV.shift
  expr = ARGV.shift
  d = JSON.parse(File.read(file))
  v = eval(expr)
  if v.is_a?(Array)
    print v.map(&:to_s).join(",")
  elsif v.is_a?(Hash)
    print v.keys.sort.join(",")
  elsif v.nil?
    print ""
  elsif v == true
    print "true"
  elsif v == false
    print "false"
  else
    print v.is_a?(String) ? v : v.to_s
  end
rescue StandardError
  print ""
end
' "$file" "$expr" "${@:3}"
}

record_has_kind() {
  local kind=$1 rc=0
  /usr/bin/grep -Eq "^$kind " "$record" 2>/dev/null || rc=$?
  if (( rc == 0 )); then return 0; fi
  if (( rc == 1 )); then return 1; fi
  die "cannot search the account record; refusing to continue" 77
}

js_quote() {
  local s=$1
  s=${s//\\/\\\\}
  s=${s//\"/\\\"}
  s=${s//$'\n'/\\n}
  printf '"%s"' "$s"
}

json_text_field() {
  local text=$1 expr=$2 ruby=${JSON_RUBY:-${RUBY:-${PS_RUBY:-${PR_RUBY:-/usr/bin/ruby}}}}
  printf '%s\n' "$text" | "$ruby" -rjson -e '
d = JSON.parse(STDIN.read)
v = eval(ARGV[0])
print v.is_a?(String) ? v : v.to_s
' "$expr" "${@:3}"
}
