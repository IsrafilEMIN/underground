# shellcheck shell=bash

ug_pin_checked() {
  local file=$1 key=$2 re=$3 tool=$4 value
  value=$(ug_pin "$file" "$key") || true
  [[ $value =~ $re ]] || ug_die "$tool" "bad pin for $key in $file"
  printf '%s\n' "$value"
}

ug_checksum() {
  local bits=$1 file=$2 out
  out=$(shasum -a "$bits" "$file") || return 1
  printf '%s\n' "${out%% *}"
}

ug_fetch_pinned() {
  local url=$1 want=$2 dest=$3 tool=$4
  local name=${dest##*/} dir=${dest%/*} tmp have bits curl_bin
  local attempt=0 tries=5 rc=0 resumed=0 restarted=0 range_reset=0
  case ${#want} in
    64) bits=256 ;;
    128) bits=512 ;;
    *) ug_err "$tool" "bad checksum length for $url"; return 1 ;;
  esac
  if [[ -f $dest && ! -L $dest ]] && [[ $(ug_checksum "$bits" "$dest") == "$want" ]]; then
    ug_say same "$name" "in place"
    return 0
  fi
  [[ -d $dir ]] || install -d "$dir" ||
    { ug_err "$tool" "cannot create $dir to hold $dest"; return 1; }
  tmp=$(mktemp "$dir/.$name.XXXXXX") ||
    { ug_err "$tool" "cannot make a temp file in $dir to receive $url"; return 1; }
  declare -p cleanup >/dev/null 2>&1 && cleanup+=("$tmp")
  curl_bin=$(command -v curl) || curl_bin=curl
  [[ $curl_bin != /usr/bin/curl || ! -x /opt/homebrew/opt/curl/bin/curl ]] ||
    curl_bin=/opt/homebrew/opt/curl/bin/curl
  while ((attempt < tries)); do
    attempt=$((attempt + 1))
    rc=0
    resumed=0
    if ((attempt > 1)) && [[ -s $tmp ]]; then
      resumed=1
      "$curl_bin" -fsSL --proto '=https' --connect-timeout 10 --speed-limit 1024 --speed-time 60 -C - -o "$tmp" "$url" ||
        rc=$?
    else
      "$curl_bin" -fsSL --proto '=https' --connect-timeout 10 --speed-limit 1024 --speed-time 60 -o "$tmp" "$url" ||
        rc=$?
    fi
    if ((rc == 0)); then
      if ! have=$(ug_checksum "$bits" "$tmp"); then
        rm -f "$tmp"
        ug_err "$tool" "cannot checksum the download of $url"
        return 1
      fi
      if [[ $have == "$want" ]]; then
        if ! mv -f "$tmp" "$dest"; then
          rm -f "$tmp"
          ug_err "$tool" "cannot move the checked download into $dest; nothing changed"
          return 1
        fi
        ug_say changed "$name" "downloaded and checked"
        return 0
      fi
      if ((resumed)) && ((!restarted)); then
        restarted=1
        attempt=0
        : >"$tmp"
        ug_err "$tool" "resumed download of $url does not match its pin; fetching it from zero"
        continue
      fi
      rm -f "$tmp"
      ug_err "$tool" "$url has SHA-$bits $have, want $want; nothing changed"
      return 1
    fi
    if ((rc == 33)) && ((!range_reset)); then
      range_reset=1
      attempt=0
      : >"$tmp"
      ug_err "$tool" "$url cannot resume; fetching it from zero"
      continue
    fi
    if ((attempt < tries)); then
      if ((rc == 28)); then
        ug_err "$tool" "download of $url stalled; resuming ($((attempt + 1))/$tries)"
      else
        ug_err "$tool" "download of $url failed; resuming ($((attempt + 1))/$tries)"
      fi
    fi
  done
  rm -f "$tmp"
  ug_err "$tool" "download of $url failed"
  return 1
}
