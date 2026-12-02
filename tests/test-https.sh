#!/usr/bin/env bash
# Тесты качают чужие скрипты и исполняют их от root — только по https.
. "$(dirname "$0")/lib.sh"
bad=$(grep -nE '(wget[[:space:]]+-qO-|curl[[:space:]]+-(sL|Ls))[[:space:]]+[^[:space:]]' "$T_ROOT/multitest.sh" \
    | grep -vE '^[0-9]+:[[:space:]]*#' \
    | grep -vE '(wget[[:space:]]+-qO-|curl[[:space:]]+-(sL|Ls))[[:space:]]+("?\$|https://)')
check "все загрузки скриптов — по https" '[ -z "$bad" ]'
[ -n "$bad" ] && printf '      %s\n' "$bad"

pipe_bad=$(grep -nE 'bash[[:space:]]+<\((curl|wget)|\|[[:space:]]*bash([[:space:]]|$)' "$T_ROOT/multitest.sh" \
    | grep -vE '^[0-9]+:[[:space:]]*#|^[0-9]+:[[:space:]]*echo[[:space:]]')
check "нет выполнения чужих скриптов через pipe-to-bash" '[ -z "$pipe_bad" ]'
[ -n "$pipe_bad" ] && printf '      %s\n' "$pipe_bad"

# Проверка BusyBox-совместимой обёртки wget и загрузчиков (tmpfiles https + IPv6 fallback)
MULTITEST_TEST=1 source "$T_ROOT/multitest.sh" ""
wget() {
    if [[ "$1" == "--help" ]]; then
        [[ "${STUB_WGET_GNU:-1}" == 1 ]] && echo "  --https-only  only follow HTTPS" || echo "BusyBox wget"
        return 0
    fi
    printf '%s\n' "$*" > "$T_W/wget.args"
    return 0
}
mt_wget_https "http://example.com/a.sh" "$T_W/out" 2>/dev/null; rc=$?
check "mt_wget_https: отвергает http://" '[ $rc -ne 0 ]'
STUB_WGET_GNU=1 mt_wget_https "https://example.com/a.sh" "$T_W/out"; rc=$?
check "mt_wget_https: GNU wget получает --https-only" '[ $rc = 0 ] && grep -q -- "--https-only" "$T_W/wget.args"'
STUB_WGET_GNU=0 mt_wget_https "https://example.com/a.sh" "$T_W/out"; rc=$?
check "mt_wget_https: BusyBox wget без --https-only" '[ $rc = 0 ] && ! grep -q -- "--https-only" "$T_W/wget.args"'
mt_run_remote_script "t" "http://example.com/a.sh" "deadbeef" >/dev/null 2>&1; rc=$?
check "mt_run_remote_script: отвергает http://" '[ $rc -ne 0 ]'

# up_tmpfiles: http:// → https:// для upload_report; mt_up_curl: фолбэк -4 (rc=7) → -6, без фолбэка на HTTP 412 (rc=22)
curl() {
    printf '%s\n' "$*" >> "$T_W/up.calls"
    case "${STUB_CURL_MODE:-tmpfiles}" in
        tmpfiles) printf '{"status":"success","data":{"url":"http://tmpfiles.org/12345/summary.png"}}'; return 0 ;;
        v6only)   [[ " $* " == *" -4 "* ]] && return 7; printf 'https://x0.at/ok.png'; return 0 ;;
        http412)  return 22 ;;
    esac
}
u=$(STUB_CURL_MODE=tmpfiles up_tmpfiles /dev/null)
check "up_tmpfiles: переписывает http:// в https://dl/" '[ "$u" = "https://tmpfiles.org/dl/12345/summary.png" ]'
: > "$T_W/up.calls"
u=$(STUB_CURL_MODE=v6only up_x0 /dev/null)
check "mt_up_curl: фолбэк -4 (rc=7) → -6 на IPv6-only" '[ "$u" = "https://x0.at/ok.png" ] && grep -q -- " -6 " "$T_W/up.calls"'
: > "$T_W/up.calls"
STUB_CURL_MODE=http412 up_catbox /dev/null >/dev/null 2>&1; rc=$?
check "mt_up_curl: на HTTP-ошибке (rc=22) не ждёт -6" '[ $rc -ne 0 ] && ! grep -q -- " -6 " "$T_W/up.calls"'
t_finish
