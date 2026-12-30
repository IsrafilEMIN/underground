# shellcheck shell=bash

proof_work_owned() {
  local dir=$1 real=$2 token=$3 pattern=$4 marker=$5
  [[ -n $dir && -n $real && -n $token ]] || return 1
  [[ $dir == "$real" && -d $real && ! -L $real ]] || return 1
  case $real in
    $pattern) ;;
    *) return 1 ;;
  esac
  [[ -f $real/$marker && ! -L $real/$marker ]] || return 1
  [[ $(<"$real/$marker") == "$token" ]] || return 1
  return 0
}

proof_remove_work() {
  local dir=$1 real_in=$2 token=$3 pattern=$4 marker=$5
  shift 5
  local allowed_dirs=$1 allowed_named=$2 allowed_sockets=$3
  local real name me p
  local -a dirs=() files=()
  if [[ -z $dir || -z $real_in || -z $token ]]; then return 0; fi
  if [[ ! -e $dir && ! -L $dir ]]; then return 0; fi
  if [[ -L $dir || ! -d $dir ]]; then
    printf 'cleanup: refusing to remove non-folder %s\n' "$dir" >&2
    return 1
  fi
  case $dir in
    $pattern) ;;
    *) printf 'cleanup: refusing unexpected path %s\n' "$dir" >&2; return 1 ;;
  esac
  real=$(cd "$dir" 2>/dev/null && pwd -P) || { printf 'cleanup: cannot resolve %s\n' "$dir" >&2; return 1; }
  [[ $real == "$real_in" ]] || { printf 'cleanup: path changed %s\n' "$dir" >&2; return 1; }
  me=$(/usr/bin/id -u)
  [[ $(/usr/bin/stat -f '%u' "$real") == "$me" ]] ||
    { printf 'cleanup: owner changed on %s\n' "$real" >&2; return 1; }
  if [[ ! -f $real/$marker || -L $real/$marker ]] ||
     [[ $(<"$real/$marker") != "$token" ]]; then
    printf 'cleanup: ownership marker is missing or different in %s\n' "$real" >&2
    return 1
  fi
  for p in "$real"/* "$real"/.[!.]* "$real"/..?*; do
    [[ -e $p || -L $p ]] || continue
    name=${p##*/}
    if [[ -L $p || $(/usr/bin/stat -f '%u' "$p") != "$me" ]]; then
      printf 'cleanup: unsafe entry %q; left in place\n' "$p" >&2
      return 1
    fi
    if [[ $name == "$marker" ]]; then continue; fi
    case " $allowed_dirs " in
      *" $name "*) [[ -d $p ]] || { printf 'cleanup: expected a folder at %q\n' "$p" >&2; return 1; }
        dirs+=("$p"); continue ;;
    esac
    case " $allowed_sockets " in
      *" $name "*) [[ -S $p ]] || { printf 'cleanup: expected a socket at %q\n' "$p" >&2; return 1; }
        files+=("$p"); continue ;;
    esac
    case " $allowed_named " in
      *" $name "*) [[ -f $p ]] || { printf 'cleanup: expected a file at %q\n' "$p" >&2; return 1; } ;;
      *) printf 'cleanup: unexpected entry %q; left in place\n' "$p" >&2; return 1 ;;
    esac
    files+=("$p")
  done
  for p in ${dirs[@]+"${dirs[@]}"}; do /bin/rm -rf -- "$p" || return 1; done
  for p in ${files[@]+"${files[@]}"}; do /bin/rm -f -- "$p" || return 1; done
  /bin/rm -f -- "$real/$marker" || return 1
  /bin/rmdir -- "$real" || return 1
  return 0
}
