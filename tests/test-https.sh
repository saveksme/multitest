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
t_finish
