encode_path() { printf '%s' "$1" | base64 | tr -d '\n'; }
decode_path() { printf '%s' "$1" | base64 -D; }
candidate_id() { printf 'C%s\n' "$(sha256_text "$1|$2|$3" | cut -c1-10 | tr '[:lower:]' '[:upper:]')"; }

CANDIDATE_ALLOWED_ROOT=""
candidate_root_component_is_literal() {
  local path physical
  path="$1"
  [ -d "$path" ] && [ ! -L "$path" ] || return 1
  physical="$(cd "$path" && pwd -P)" || return 1
  [ "$physical" = "$path" ]
}

candidate_allowed_root() {
  local category home_physical library application_support mobilesync root
  category="$1"
  [ -d "$HOME" ] || return 1
  home_physical="$(cd "$HOME" && pwd -P)" || return 1
  case "$category" in
    installer|large_download)
      root="$home_physical/Downloads"
      candidate_root_component_is_literal "$root" || return 1
      ;;
    app_cache)
      library="$home_physical/Library"
      root="$library/Caches"
      candidate_root_component_is_literal "$library" || return 1
      candidate_root_component_is_literal "$root" || return 1
      ;;
    device_backup)
      library="$home_physical/Library"
      application_support="$library/Application Support"
      mobilesync="$application_support/MobileSync"
      root="$mobilesync/Backup"
      candidate_root_component_is_literal "$library" || return 1
      candidate_root_component_is_literal "$application_support" || return 1
      candidate_root_component_is_literal "$mobilesync" || return 1
      candidate_root_component_is_literal "$root" || return 1
      ;;
    *) return 1;;
  esac
  CANDIDATE_ALLOWED_ROOT="$root"
}

allowed_candidate_path() {
  candidate_allowed_root "$1" || return 1
  case "$2" in "$CANDIDATE_ALLOWED_ROOT/"*) return 0;; *) return 1;; esac
}

allowed_canonical_candidate_path() {
  local path canonical
  path="$2"
  [ -e "$path" ] && [ ! -L "$path" ] || return 1
  allowed_candidate_path "$1" "$path" || return 1
  canonical="$(canonical_path "$path")" || return 1
  [ "$canonical" = "$path" ]
}

CANDIDATE_SIZE=""
CANDIDATE_MTIME=""
CANDIDATE_IDENTITY=""
candidate_metadata() {
  local path fields dev ino kind mtime size extra manifest node node_fields node_dev node_mtime latest du_result blocks rc
  path="$1"
  [ -e "$path" ] && [ ! -L "$path" ] || return 3
  fields="$(/usr/bin/stat -f $'%d\t%i\t%HT\t%m\t%z' "$path" 2>/dev/null)" || return 4
  IFS=$'\t' read -r dev ino kind mtime size extra <<EOF
$fields
EOF
  case "$dev:$ino:$mtime:$size" in *[!0-9:]*) return 4;; esac
  [ -z "${extra:-}" ] && [ -n "$kind" ] || return 4
  if [ -f "$path" ]; then
    CANDIDATE_SIZE="$size"
    CANDIDATE_MTIME="$mtime"
    CANDIDATE_IDENTITY="$dev:$ino:file"
    return 0
  fi
  [ -d "$path" ] || return 3
  manifest="$(/usr/bin/mktemp "$MEMORY_DIR/.candidate-tree.XXXXXX")" || return 4
  /bin/chmod 600 "$manifest" || { /bin/rm -f "$manifest"; return 4; }
  if ! /usr/bin/find -x "$path" -print0 > "$manifest" 2>/dev/null; then
    /bin/rm -f "$manifest"
    return 4
  fi
  latest=0
  rc=0
  while IFS= read -r -d '' node; do
    [ ! -L "$node" ] || { rc=3; break; }
    node_fields="$(/usr/bin/stat -f $'%d\t%m' "$node" 2>/dev/null)" || { rc=4; break; }
    IFS=$'\t' read -r node_dev node_mtime extra <<EOF
$node_fields
EOF
    case "$node_dev:$node_mtime" in *[!0-9:]*) rc=4; break;; esac
    [ -z "${extra:-}" ] && [ "$node_dev" = "$dev" ] || { rc=3; break; }
    [ "$node_mtime" -le "$latest" ] || latest="$node_mtime"
  done < "$manifest"
  /bin/rm -f "$manifest" || rc=4
  [ "$rc" -eq 0 ] || return "$rc"
  du_result="$(/usr/bin/du -skx "$path" 2>/dev/null)" || return 4
  blocks="${du_result%%[[:space:]]*}"
  case "$blocks" in ''|*[!0-9]*) return 4;; esac
  CANDIDATE_SIZE=$((blocks * 1024))
  CANDIDATE_MTIME="$latest"
  CANDIDATE_IDENTITY="$dev:$ino:directory"
}

safe_remove_file() {
  local category path expected_digest expected_size expected_mtime canonical actual_digest parent qdir qcanonical qfields qdev qino qmode extra source_identity rc held base
  category="$1"
  path="$2"
  expected_digest="$3"
  expected_size="$4"
  expected_mtime="$5"
  [ ! -L "$path" ] || return 3
  canonical="$(canonical_path "$path")" || return 3
  [ "$canonical" = "$path" ] || return 3
  allowed_canonical_candidate_path "$category" "$canonical" || return 3
  actual_digest="$(sha256_text "$canonical")" || return 4
  [ "$actual_digest" = "$expected_digest" ] || return 3
  candidate_metadata "$canonical" || return "$?"
  [ "$CANDIDATE_SIZE" = "$expected_size" ] && [ "$CANDIDATE_MTIME" = "$expected_mtime" ] || return 3
  source_identity="$CANDIDATE_IDENTITY"
  parent="$(/usr/bin/dirname "$canonical")" || return 4
  [ -d "$parent" ] && [ ! -L "$parent" ] || return 3
  qdir="$(/usr/bin/mktemp -d "$parent/.nba-cleanup-delete.XXXXXX")" || return 4
  /bin/chmod 700 "$qdir" || { /bin/rmdir "$qdir"; return 4; }
  qcanonical="$(canonical_path "$qdir")" || { /bin/rmdir "$qdir"; return 3; }
  case "$qcanonical" in "$parent/.nba-cleanup-delete."??????) :;; *) /bin/rmdir "$qdir"; return 3;; esac
  qfields="$(/usr/bin/stat -f $'%d\t%i\t%Lp' "$qdir" 2>/dev/null)" || { /bin/rmdir "$qdir"; return 4; }
  IFS=$'\t' read -r qdev qino qmode extra <<EOF
$qfields
EOF
  [ -z "${extra:-}" ] && [ "$qmode" = 700 ] || { /bin/rmdir "$qdir"; return 3; }
  case "$source_identity" in "$qdev:"*) :;; *) /bin/rmdir "$qdir"; return 3;; esac
  if ! /bin/mv "$canonical" "$qdir/item"; then /bin/rmdir "$qdir"; return 4; fi
  candidate_metadata "$qdir/item"
  rc="$?"
  if [ "$rc" -ne 0 ] || [ "$CANDIDATE_IDENTITY" != "$source_identity" ] || \
     [ "$CANDIDATE_SIZE" != "$expected_size" ] || [ "$CANDIDATE_MTIME" != "$expected_mtime" ]; then
    [ ! -e "$canonical" ] && /bin/mv "$qdir/item" "$canonical" >/dev/null 2>&1 || :
    /bin/rmdir "$qdir" >/dev/null 2>&1 || :
    [ "$rc" -eq 4 ] && return 4
    return 3
  fi
  held=""
  base="$(/usr/bin/basename "$canonical")" || return 4
  if [ "${SELECTED_TEST_GATE:-false}" = true ] && [ "${NBA_TEST_REPLACE_FINAL_BASENAME:-}" = "$base" ]; then
    held="$qdir/original"
    /bin/mv "$qdir/item" "$held" || return 4
    /bin/cp -p "$held" "$qdir/item" || { /bin/mv "$held" "$qdir/item" >/dev/null 2>&1 || :; return 4; }
  fi
  (
    cd "$qdir" || exit 3
    [ "$(pwd -P)" = "$qdir" ] || exit 3
    [ "$(/usr/bin/stat -f '%d:%i:%Lp' . 2>/dev/null)" = "$qdev:$qino:700" ] || exit 3
    [ -e ./item ] && [ ! -L ./item ] || exit 3
    candidate_metadata ./item
    boundary_status="$?"
    [ "$boundary_status" -eq 0 ] || { [ "$boundary_status" -eq 4 ] && exit 4 || exit 3; }
    [ "$CANDIDATE_IDENTITY" = "$source_identity" ] && [ "$CANDIDATE_SIZE" = "$expected_size" ] && [ "$CANDIDATE_MTIME" = "$expected_mtime" ] || exit 3
    if [ "${SELECTED_TEST_GATE:-false}" = true ] && [ "${NBA_TEST_FAIL_REMOVE_PARTIAL_BASENAME:-}" = "$base" ]; then
      partial="$(/usr/bin/find -x ./item -type f -print -quit 2>/dev/null)" || exit 4
      [ -n "$partial" ] && /bin/rm -f "$partial" || exit 4
      exit 4
    fi
    if [ "${SELECTED_TEST_GATE:-false}" = true ] && [ "${NBA_TEST_FAIL_REMOVE_BASENAME:-}" = "$base" ]; then exit 4; fi
    /bin/rm -rf ./item || exit 4
  )
  rc="$?"
  if [ "$rc" -ne 0 ]; then
    if [ -n "$held" ] && [ -e "$held" ]; then
      [ ! -e "$qdir/item" ] || /bin/rm -rf "$qdir/item" >/dev/null 2>&1 || return 4
      [ ! -e "$canonical" ] && /bin/mv "$held" "$canonical" >/dev/null 2>&1 || return 4
    elif [ ! -e "$canonical" ] && [ -e "$qdir/item" ]; then
      /bin/mv "$qdir/item" "$canonical" >/dev/null 2>&1 || return 4
    fi
    /bin/rmdir "$qdir" >/dev/null 2>&1 || return 4
    [ "$rc" -eq 3 ] && return 3
    return 4
  fi
  /bin/rmdir "$qdir" || return 4
  return 0
}

write_candidate() {
  local category path size mtime consequence confidence canonical digest id
  category="$1"; path="$2"; size="$3"; mtime="$4"; consequence="$5"; confidence="$6"
  [ ! -L "$path" ] || return 0
  canonical="$(canonical_path "$path")" || return 0
  allowed_canonical_candidate_path "$category" "$canonical" || return 0
  digest="$(sha256_text "$canonical")"
  id="$(candidate_id "$category" "$digest" "$mtime")"
  encoded="$(encode_path "$canonical")"
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$id" "$category" "$size" "$mtime" "$digest" "$encoded" "$consequence" "$confidence"
}
