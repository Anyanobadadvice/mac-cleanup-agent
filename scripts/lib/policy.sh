POLICY_KEYS="POLICY_VERSION TRASH_AUTO_CLEAN TRASH_RETENTION_DAYS WEEKDAY HOUR MINUTE NOTIFICATIONS MAX_CANDIDATES MAX_REPORTS DOWNLOADS_MIN_BYTES DOWNLOADS_MIN_AGE_DAYS INSTALLER_MIN_AGE_DAYS CACHE_MIN_BYTES DEVICE_BACKUP_MIN_AGE_DAYS"

policy_allowed_key() {
  case " $POLICY_KEYS " in *" $1 "*) return 0;; *) return 1;; esac
}

load_policy() {
  POLICY_DATA=""
  while IFS='=' read -r key value; do
    case "$key" in ''|'#'*) continue;; esac
    policy_allowed_key "$key" || return 1
    case "$value" in *[!A-Za-z0-9._-]*) return 1;; esac
    POLICY_DATA="${POLICY_DATA}${key}=${value}
"
  done < "$1"
}

policy_get() { printf '%s' "$POLICY_DATA" | awk -F= -v k="$1" '$1==k {print substr($0,index($0,"=")+1); exit}'; }
is_uint() { case "$1" in ''|*[!0-9]*) return 1;; *) return 0;; esac; }
in_range() { is_uint "$1" && [ "$1" -ge "$2" ] && [ "$1" -le "$3" ]; }

validate_policy() {
  [ "$(policy_get POLICY_VERSION)" = "1" ] || return 1
  case "$(policy_get TRASH_AUTO_CLEAN)" in true|false) :;; *) return 1;; esac
  case "$(policy_get NOTIFICATIONS)" in true|false) :;; *) return 1;; esac
  in_range "$(policy_get TRASH_RETENTION_DAYS)" 1 365 || return 1
  in_range "$(policy_get WEEKDAY)" 0 6 || return 1
  in_range "$(policy_get HOUR)" 0 23 || return 1
  in_range "$(policy_get MINUTE)" 0 59 || return 1
  in_range "$(policy_get MAX_CANDIDATES)" 1 1000 || return 1
  in_range "$(policy_get MAX_REPORTS)" 1 100 || return 1
  is_uint "$(policy_get DOWNLOADS_MIN_BYTES)" || return 1
  in_range "$(policy_get DOWNLOADS_MIN_AGE_DAYS)" 1 3650 || return 1
  in_range "$(policy_get INSTALLER_MIN_AGE_DAYS)" 1 3650 || return 1
  is_uint "$(policy_get CACHE_MIN_BYTES)" || return 1
  in_range "$(policy_get DEVICE_BACKUP_MIN_AGE_DAYS)" 1 3650 || return 1
}
