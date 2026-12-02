#!/usr/bin/env bash
# Агент: задания из Telegram, лимиты, revoked, backoff, служба — на поддельном curl.
. "$(dirname "$0")/lib.sh"
MULTITEST_TEST=1 source "$T_ROOT/multitest.sh" ""
t_fake_curl
MT_STATE_DIR="$T_W/state"; MT_CONF="$MT_STATE_DIR/agent.conf"
MT_AGENT_DIR="$T_W/agent"; MT_AGENT_UNIT="$T_W/unit/multitest-agent.service"; MT_SYSTEMD="$T_W/systemd"
MT_LOCK_FILE="$T_W/lock"
MT_CONTAINER=0
# команда и копия службы — во временном каталоге: отвязка и revoked их удаляют
MT_CLI_BIN="$T_W/usr/bin/multitest"; MT_AGENT_BIN="$T_W/usr/lib/multitest/multitest"
mkdir -p "$MT_AGENT_DIR" "$T_W/unit" "$MT_SYSTEMD"
sleep() { :; }
systemctl() { echo "systemctl $*" >> "$T_W/systemctl"; [[ "$1" != is-active ]]; }
capture_test()      { echo "CAPTURE $1" >> "$T_W/calls"; echo "вывод" > "$2"; }
enable_bbr_cake()   { echo "BBR" >> "$T_W/calls"; }
sysctl() {
    case "$2" in
        net.ipv4.tcp_congestion_control) echo "${STUB_CC:-bbr}" ;;
        net.core.default_qdisc)          echo "${STUB_QD:-cake}" ;;
    esac
}
parse_test_output() { :; }
install_deps_for()  { :; }
render_and_upload_summary() { echo "RENDER job=$MT_JOB_ID imgdb=$MT_IMGDB" >> "$T_W/calls"; : > "$SUMMARY_DIR/tg.ok"; }
mt_agent_reexec() { echo "REEXEC" >> "$T_W/calls"; }
fresh() { rm -rf "$T_W/curl" "$T_W/calls" "$T_W/systemctl"; mkdir -p "$T_W/curl"; }
pair()  { MT_SRV_ID=AbCdEf123456; MT_SRV_TOKEN="mtk_$(printf 'f%.0s' {1..64})"; MT_API=https://bot.test; MT_BOT=test_bot; mt_conf_save; }
JID=Jx7Kp2Lm9Qr4St6Uv8Wz
pair; mt_headless_init

# 1. Задание целиком: start, progress по тесту, сводка с job_id, без imgdb
fresh; rm -f "$MT_AGENT_DIR/agent.runs"
t_respond 200 "ok"; t_respond 200 "ok"; t_respond 200 "ok"
mt_agent_job "job $JID ip_region,sysbench_cpu" > "$T_W/out" 2>&1
check "оба теста прогнаны"               'grep -c "^CAPTURE" "$T_W/calls" | grep -qx 2'
check "сводка с job_id и без imgdb"      'grep -qx "RENDER job=$JID imgdb=0" "$T_W/calls"'
check "события: start, progress ×2"      '[ "$(grep -hx "type=start\|type=progress" "$T_W"/curl/argv.* | sort | uniq -c | tr -s " " | sed "s/^ //")" = "1 type=progress
1 type=start" ] || [ "$(grep -hx "type=progress" "$T_W"/curl/argv.* | wc -l)" = 2 ]'
check "адрес события — своё задание"     'grep -qx "https://bot.test/v1/agent/jobs/$JID/event" "$T_W/curl/argv.1"'
check "запуск записан в лимиты"          '[ "$(wc -l < "$MT_AGENT_DIR/agent.runs")" = 1 ]'

# 2. То же задание второй раз — игнор
fresh
mt_agent_job "job $JID ip_region" > "$T_W/out" 2>&1
check "повтор задания игнорируется"      '[ ! -e "$T_W/calls" ] && [ "$(t_calls)" = 0 ]'

# 3. Кривые строки и инъекции — ничего не запускаем
for bad in "job short ip_region" "job ${JID}X0000000000000 ip_region" "job $JID ip_region;rm" \
           "job $JID run_ip_region" "job $JID ip_region extra" 'job '"$JID"' $(id)'; do
    fresh
    mt_agent_job "$bad" > "$T_W/out" 2>&1
    check "отказ: $bad" '[ ! -e "$T_W/calls" ]'
done

# 4. Незнакомый тест — failed bad_tests
fresh; t_respond 200 "ok"
mt_agent_job "job Jaaaaaaaaaaaaaaaaaaa nope_test" > "$T_W/out" 2>&1
check "незнакомый тест → bad_tests"      '[ ! -e "$T_W/calls" ] && grep -qx "reason=bad_tests" "$T_W/curl/argv.1"'

# 5. Лимиты: раньше 30 с — отказ с ожиданием, точный расчёт суток/тяжёлых и история tail -n 199
fresh; t_respond 200 "ok"
mt_agent_job "job Jbbbbbbbbbbbbbbbbbbb ip_region" > "$T_W/out" 2>&1
check "лимит частоты → local_limit (≤30 с)" '[ ! -e "$T_W/calls" ] && grep -qx "reason=local_limit" "$T_W/curl/argv.1" && grep -qE "^wait=([1-9]|[12][0-9]|30)$" "$T_W/curl/argv.1"'
printf -v now '%(%s)T' -1
: > "$MT_AGENT_DIR/agent.runs"
printf '%s 1\n' $(( now - 90000 )) >> "$MT_AGENT_DIR/agent.runs"
for (( k = 0; k < MT_LIM_HEAVY; k++ )); do printf '%s 1\n' $(( now - 7200 + k * 120 )) >> "$MT_AGENT_DIR/agent.runs"; done
w=$(mt_agent_limits "yabs"); rc=$?
check "тяжёлых сверх лимита в сутки — точный wait" '[ $rc = 1 ] && [ "$w" -ge 79190 ] && [ "$w" -le 79205 ]'
w=$(mt_agent_limits "ip_region"); rc=$?
check "лёгкий тест при этом можно"       '[ $rc = 0 ]'
: > "$MT_AGENT_DIR/agent.runs"
printf '%s 1\n' $(( now - 86385 )) >> "$MT_AGENT_DIR/agent.runs"
for (( k = 1; k < MT_LIM_HEAVY; k++ )); do printf '%s 1\n' $(( now - 3600 + k * 60 )) >> "$MT_AGENT_DIR/agent.runs"; done
w=$(mt_agent_limits "yabs"); rc=$?
check "тяжёлый лимит у границы окна → мин. 60 с" '[ $rc = 1 ] && [ "$w" = 60 ]'
: > "$MT_AGENT_DIR/agent.runs"
printf '%s 0\n' $(( now - 90000 )) >> "$MT_AGENT_DIR/agent.runs"
for (( k = 0; k < MT_LIM_DAY; k++ )); do printf '%s 0\n' $(( now - 10000 + k * 120 )) >> "$MT_AGENT_DIR/agent.runs"; done
w=$(mt_agent_limits "ip_region"); rc=$?
check "дневной лимит → точный wait, не 3600" '[ $rc = 1 ] && [ "$w" -ge 76390 ] && [ "$w" -le 76405 ]'
: > "$MT_AGENT_DIR/agent.runs"
printf '%s 0\n' $(( now - 86390 )) >> "$MT_AGENT_DIR/agent.runs"
for (( k = 1; k < MT_LIM_DAY; k++ )); do printf '%s 0\n' $(( now - 5000 + k * 60 )) >> "$MT_AGENT_DIR/agent.runs"; done
w=$(mt_agent_limits "ip_region"); rc=$?
check "дневной лимит у границы окна → мин. 60 с" '[ $rc = 1 ] && [ "$w" = 60 ]'
printf '%s 0\n' $(( now + 99999 )) > "$MT_AGENT_DIR/agent.runs"
w=$(mt_agent_limits "ip_region"); rc=$?
check "время из будущего не ломает лимит" '[ $rc = 1 ] && [ "$w" -le 30 ]'
: > "$MT_AGENT_DIR/agent.runs"
for (( k = 0; k < 60; k++ )); do printf '%s 0\n' $(( now - 5000 + k )) >> "$MT_AGENT_DIR/agent.runs"; done
mt_agent_record "ip_region"
check "record хранит >50 записей (tail -n 199)" '[ "$(wc -l < "$MT_AGENT_DIR/agent.runs")" = 61 ]'
for (( k = 0; k < 160; k++ )); do printf '%s 0\n' $(( now - 4000 + k )) >> "$MT_AGENT_DIR/agent.runs"; done
mt_agent_record "yabs"
check "record ограничивает историю 200 записями" '[ "$(wc -l < "$MT_AGENT_DIR/agent.runs")" = 200 ]'
terms_out=$(mt_agent_terms)
check "mt_agent_terms: 30 с, 40, 15 (без 0 мин)" 'printf "%s" "$terms_out" | grep -q "30 с" && printf "%s" "$terms_out" | grep -q "40" && printf "%s" "$terms_out" | grep -q "15" && ! printf "%s" "$terms_out" | grep -q "0 мин"'
rm -f "$MT_AGENT_DIR/agent.runs"

# 6. «Остановить» между тестами: ответ cancel на progress — дальше не идём
fresh
t_respond 200 "ok"; t_respond 200 "cancel"; t_respond 200 "ok"
mt_agent_job "job Jccccccccccccccccccc ip_region,sysbench_cpu,ping_map" > "$T_W/out" 2>&1
check "после cancel тест не начат"       '[ "$(grep -c "^CAPTURE" "$T_W/calls")" = 1 ]'
check "сводка из готового всё равно ушла" 'grep -q "^RENDER" "$T_W/calls"'
rm -f "$MT_AGENT_DIR/agent.runs"

# 7. Главный цикл: голый 401 ключ не трогает
fresh; t_respond 200 "ok"; t_respond 401 "err auth"; t_respond 401 "err auth"
MT_AGENT_POLLS=2 mt_agent_main > "$T_W/out" 2>&1; rc=$?
check "401 → ключ цел, служба на месте"  '[ -e "$MT_CONF" ] && [ ! -e "$T_W/systemctl" ]'
check "hello с agent=1 и лимитами"       'grep -qx "agent=1" "$T_W/curl/argv.1" && grep -qx "lim=30,40,15" "$T_W/curl/argv.1"'
check "опрос — GET с wait"               'grep -qx -- "-G" "$T_W/curl/argv.2" && grep -qx "wait=25" "$T_W/curl/argv.2"'

# 8. revoked → ключ и служба прочь, выход 78
fresh; : > "$MT_AGENT_UNIT"; t_respond 200 "ok"; t_respond 200 "revoked"
MT_AGENT_POLLS=5 mt_agent_main > "$T_W/out" 2>&1; rc=$?
check "revoked → 78, ключа и unit нет"   '[ $rc = 78 ] && [ ! -e "$MT_CONF" ] && [ ! -e "$MT_AGENT_UNIT" ] && grep -q "disable multitest-agent" "$T_W/systemctl"'
check "disable без --now (не убить себя)" '! grep -q -- "--now" "$T_W/systemctl"'

# 9. Нет конфига → 78, без запросов
fresh
mt_agent_main > "$T_W/out" 2>&1; rc=$?
check "без ключа → 78"                   '[ $rc = 78 ] && [ "$(t_calls)" = 0 ]'

# 10. Установка службы: unit с нужными строками
pair; fresh
MT_SELF="$T_ROOT/multitest.sh"
mt_agent_install > "$T_W/out" 2>&1; rc=$?
MT_SELF="$0"
check "служба установлена"               '[ $rc = 0 ] && [ -f "$MT_AGENT_UNIT" ] && grep -q "enable --now multitest-agent" "$T_W/systemctl"'
check "unit: --agent, 78 без рестарта"   'grep -qx "ExecStart=$MT_AGENT_BIN --agent" "$MT_AGENT_UNIT" && grep -q "^RestartPreventExitStatus=78$" "$MT_AGENT_UNIT"'
check "unit: SHELL и рабочий каталог"    'grep -q "^Environment=SHELL=/bin/bash HOME=$MT_AGENT_DIR/work " "$MT_AGENT_UNIT" && grep -q "^WorkingDirectory=$MT_AGENT_DIR/work$" "$MT_AGENT_UNIT"'
check "unit: systemd-изоляция (KVM)"     'grep -qx "ProtectHome=yes" "$MT_AGENT_UNIT" && grep -qx "PrivateTmp=yes" "$MT_AGENT_UNIT" && grep -qx "TasksMax=1024" "$MT_AGENT_UNIT" && ! grep -q "^MemoryMax=" "$MT_AGENT_UNIT"'
check "unit: без Nice/ProtectSystem"     '! grep -qE "^(Nice|IOSchedulingClass|ProtectSystem|UMask|MemoryMax)=" "$MT_AGENT_UNIT"'
u_ct=$(MT_CONTAINER=1 mt_agent_unit)
check "unit: контейнер без mount-ns"     'printf "%s\n" "$u_ct" | grep -qx "RestrictRealtime=yes" && printf "%s\n" "$u_ct" | grep -qx "TasksMax=1024" && ! printf "%s\n" "$u_ct" | grep -qE "^(ProtectHome|PrivateTmp|ProtectKernelLogs|ProtectControlGroups|RestrictNamespaces|MemoryMax)="'
u_ct2=$(MT_CONTAINER=auto; systemd-detect-virt() { return 0; }; mt_agent_unit)
check "unit: автодетект контейнера"      '! printf "%s\n" "$u_ct2" | grep -qE "^(ProtectHome|PrivateTmp|RestrictNamespaces)="'

# 11. Без MT_UPDATE_KEYS upgrade не качает (fail-closed) и шлёт failed/disabled; фоновый таймер выключен
pair; fresh
t_respond 200 "ok"                                   # hello
t_respond 200 "upgrade"                              # poll
t_respond 200 "ok"                                   # /v1/agent/upgrade failed disabled
MT_UPDATE_KEYS="" MT_AGENT_POLLS=1 mt_agent_main > "$T_W/out" 2>&1
check "upgrade без ключа: ничего не качает" '! grep -q "REEXEC" "$T_W/calls" 2>/dev/null && ! grep -qF "$REPO_URL" "$T_W"/curl/argv.* && [ "$(t_calls)" = 3 ] && grep -q "вручную" "$T_W/out"'
check "upgrade без ключа: событие failed disabled" 'grep -qx "https://bot.test/v1/agent/upgrade" "$T_W/curl/argv.3" && grep -qx "status=failed" "$T_W/curl/argv.3" && grep -qx "reason=disabled" "$T_W/curl/argv.3" && grep -qx "v=$SCRIPT_VERSION" "$T_W/curl/argv.3" && grep -qx "10" "$T_W/curl/argv.3"'

pair; fresh
t_respond 200 "ok"                                   # hello
t_respond 200 "idle"                                 # poll
MT_REPO_CHECK_EVERY=0 MT_AGENT_POLLS=1 mt_agent_main > "$T_W/out" 2>&1
check "фоновый таймер по умолчанию выключен" '[ "$(t_calls)" = 2 ] && ! grep -qF "$REPO_URL" "$T_W"/curl/argv.*'

# 11б. Подписанный upgrade по кнопке из бота работает даже при MT_AUTO_UPDATE=0 + события /v1/agent/upgrade
if command -v openssl >/dev/null 2>&1; then
    openssl ecparam -name prime256v1 -genkey -noout -out "$T_W/upd.key" 2>/dev/null
    UPUB=$(openssl ec -in "$T_W/upd.key" -pubout -outform DER 2>/dev/null | openssl base64 -A)
    cp "$T_ROOT/multitest.sh" "$T_W/upd.sh"
    echo "# signed-release" >> "$T_W/upd.sh"
    USIG="r1 $(openssl dgst -sha256 -sign "$T_W/upd.key" "$T_W/upd.sh" | openssl base64 -A)"

    # Поддельный скрипт с вредоносным телом НЕ должен выполниться в mt_agent_ok; уходят start и failed bad_sig
    printf '#!/bin/bash\ntouch %s/pwn_upd\necho agent-ok\n' "$T_W" > "$T_W/evil_upd.sh"
    pair; fresh
    t_respond 200 "ok"                               # 1: hello
    t_respond 200 "upgrade"                          # 2: poll
    t_respond 200 "ok"                               # 3: /v1/agent/upgrade start
    t_respond 200 "$(cat "$T_W/evil_upd.sh")"        # 4: подменённый скрипт
    t_respond 200 "$USIG"                            # 5: подпись от другого файла
    t_respond 200 "ok"                               # 6: /v1/agent/upgrade failed bad_sig
    MT_UPDATE_KEYS="r1 $UPUB" MT_AGENT_POLLS=1 mt_agent_main > "$T_W/out" 2>&1
    check "подпись: битая подпись отклонена до запуска" '! [ -e "$T_W/pwn_upd" ] && ! [ -e "$T_W/calls" ] && grep -q "подпись обновления не прошла" "$T_W/out"'
    check "upgrade события: start + failed bad_sig" 'grep -qx "https://bot.test/v1/agent/upgrade" "$T_W/curl/argv.3" && grep -qx "status=start" "$T_W/curl/argv.3" && grep -qx "https://bot.test/v1/agent/upgrade" "$T_W/curl/argv.6" && grep -qx "status=failed" "$T_W/curl/argv.6" && grep -qx "reason=bad_sig" "$T_W/curl/argv.6"'

    pair; fresh
    mkdir -p "${MT_CLI_BIN%/*}"; cp "$T_ROOT/multitest.sh" "$MT_CLI_BIN"
    t_respond 200 "ok"                               # 1: hello
    t_respond 200 "upgrade"                          # 2: poll
    t_respond 200 "ok"                               # 3: /v1/agent/upgrade start
    # Пишем тело напрямую (t_respond добавил бы лишний \n и сломал подпись)
    cp "$T_W/upd.sh" "$T_W/curl/resp.4.body"; printf '200' > "$T_W/curl/resp.4.code"
    t_respond 200 "$USIG"                            # 5: .sig
    MT_UPDATE_KEYS="r1 $UPUB" MT_AGENT_POLLS=1 mt_agent_main > "$T_W/out" 2>&1
    check "upgrade из бота: reexec вызван"      'grep -qx "REEXEC" "$T_W/calls"'
    check "upgrade из бота: копия заменена"     'grep -q "signed-release" "$MT_AGENT_BIN"'
    check "upgrade из бота: CLI тоже обновлён"  'grep -q "signed-release" "$MT_CLI_BIN"'
    check "upgrade из бота: start, REPO_URL и .sig" 'grep -qx "status=start" "$T_W/curl/argv.3" && grep -qxF "$REPO_URL" "$T_W/curl/argv.4" && grep -qxF "${REPO_URL}.sig" "$T_W/curl/argv.5" && [ "$(t_calls)" = 5 ]'

    # 11в. Репозиторий совпадает с текущим файлом → start + same (без скачивания .sig и reexec)
    pair; fresh
    t_respond 200 "ok"                               # 1: hello
    t_respond 200 "upgrade"                          # 2: poll
    t_respond 200 "ok"                               # 3: /v1/agent/upgrade start
    cp "$T_W/upd.sh" "$T_W/curl/resp.4.body"; printf '200' > "$T_W/curl/resp.4.code"
    t_respond 200 "ok"                               # 5: /v1/agent/upgrade same
    MT_SELF="$T_W/upd.sh" MT_UPDATE_KEYS="r1 $UPUB" MT_AGENT_POLLS=1 mt_agent_main > "$T_W/out" 2>&1
    check "upgrade same: start + same без reexec" '! [ -e "$T_W/calls" ] && [ "$(t_calls)" = 5 ] && grep -qx "status=start" "$T_W/curl/argv.3" && grep -qx "https://bot.test/v1/agent/upgrade" "$T_W/curl/argv.5" && grep -qx "status=same" "$T_W/curl/argv.5" && ! grep -q "^reason=" "$T_W/curl/argv.5"'

    # 11г. Нет файла .sig → start + failed no_sig
    pair; fresh
    t_respond 200 "ok"                               # 1: hello
    t_respond 200 "upgrade"                          # 2: poll
    t_respond 200 "ok"                               # 3: /v1/agent/upgrade start
    cp "$T_W/upd.sh" "$T_W/curl/resp.4.body"; printf '200' > "$T_W/curl/resp.4.code"
    # 5: .sig отсутствует → ошибка curl
    printf '200' > "$T_W/curl/resp.6.code"; printf 'ok\n' > "$T_W/curl/resp.6.body"
    MT_UPDATE_KEYS="r1 $UPUB" MT_AGENT_POLLS=1 mt_agent_main > "$T_W/out" 2>&1
    check "upgrade no_sig: событие failed no_sig" '! [ -e "$T_W/calls" ] && grep -qx "https://bot.test/v1/agent/upgrade" "$T_W/curl/argv.6" && grep -qx "status=failed" "$T_W/curl/argv.6" && grep -qx "reason=no_sig" "$T_W/curl/argv.6"'

    # 11д. Причины selftest и write в mt_agent_selfupdate
    printf '#!/bin/bash\necho nope\n' > "$T_W/noselftest.sh"
    NSIG="r1 $(openssl dgst -sha256 -sign "$T_W/upd.key" "$T_W/noselftest.sh" | openssl base64 -A)"
    pair; fresh
    cp "$T_W/noselftest.sh" "$T_W/curl/resp.1.body"; printf '200' > "$T_W/curl/resp.1.code"
    t_respond 200 "$NSIG"
    MT_UPDATE_KEYS="r1 $UPUB" mt_agent_selfupdate > "$T_W/out" 2>&1; rc=$?
    check "selfupdate selftest → rc 2 и reason=selftest" '[ $rc = 2 ] && [ "$MT_UPG_REASON" = selftest ]'

    pair; fresh
    cp "$T_W/upd.sh" "$T_W/curl/resp.1.body"; printf '200' > "$T_W/curl/resp.1.code"
    t_respond 200 "$USIG"
    (
        mt_agent_refresh() { return 1; }
        MT_UPDATE_KEYS="r1 $UPUB" mt_agent_selfupdate; r=$?
        printf '%s' "$MT_UPG_REASON" > "$T_W/upg_reason"
        exit "$r"
    ) > "$T_W/out" 2>&1; rc=$?
    check "selfupdate write → rc 2 и reason=write" '[ $rc = 2 ] && [ "$(cat "$T_W/upg_reason")" = write ]'

    # 11е. Автоустановка openssl при его отсутствии: check_and_install openssl → успешное обновление
    pair; fresh; rm -f "$T_W/ossl_installed"
    cp "$T_W/upd.sh" "$T_W/curl/resp.1.body"; printf '200' > "$T_W/curl/resp.1.code"
    t_respond 200 "$USIG"
    (
        command() {
            if [[ "$1" == -v && "$2" == openssl && ! -e "$T_W/ossl_installed" ]]; then return 1; fi
            builtin command "$@"
        }
        check_and_install() {
            echo "INSTALL $*" >> "$T_W/calls"
            [[ "$1" == openssl ]] && : > "$T_W/ossl_installed"
            return 0
        }
        MT_UPDATE_KEYS="r1 $UPUB" mt_agent_selfupdate
    ) > "$T_W/out" 2>&1; rc=$?
    check "selfupdate: автоустановка openssl и успех" '[ $rc = 0 ] && grep -qx "INSTALL openssl" "$T_W/calls" && grep -qx "REEXEC" "$T_W/calls"'

    # 11ж. Кулдаун повтора upgrade — 60 с (блокирует через 30 с, пропускает через 61 с, не 3600 с!)
    pair; fresh
    t_respond 200 "ok"                               # 1: hello
    t_respond 200 "upgrade"                          # 2: poll 1
    t_respond 200 "ok"                               # 3: start
    # 4: REPO_URL отсутствует → failed download
    printf '200' > "$T_W/curl/resp.5.code"; printf 'ok\n' > "$T_W/curl/resp.5.body"
    printf '200' > "$T_W/curl/resp.6.code"; printf 'upgrade\n' > "$T_W/curl/resp.6.body"
    (
        _rcalls=0
        eval "_orig_$(declare -f mt_resp)"
        mt_resp() { _rcalls=$(( _rcalls + 1 )); (( _rcalls == 3 )) && SECONDS=$(( SECONDS + 30 )); _orig_mt_resp "$@"; }
        MT_UPDATE_KEYS="r1 $UPUB" MT_AGENT_POLLS=2 mt_agent_main
    ) > "$T_W/out" 2>&1
    check "upgrade кулдаун 60 с: повтор через 30 с пропущен" '[ "$(t_calls)" = 6 ] && grep -qx "reason=download" "$T_W/curl/argv.5"'

    pair; fresh
    t_respond 200 "ok"                               # 1: hello
    t_respond 200 "upgrade"                          # 2: poll 1
    t_respond 200 "ok"                               # 3: start
    # 4: REPO_URL отсутствует → failed download
    printf '200' > "$T_W/curl/resp.5.code"; printf 'ok\n' > "$T_W/curl/resp.5.body"
    printf '200' > "$T_W/curl/resp.6.code"; printf 'upgrade\n' > "$T_W/curl/resp.6.body"
    printf '200' > "$T_W/curl/resp.7.code"; printf 'ok\n' > "$T_W/curl/resp.7.body"
    cp "$T_W/upd.sh" "$T_W/curl/resp.8.body"; printf '200' > "$T_W/curl/resp.8.code"
    printf '200' > "$T_W/curl/resp.9.code"; printf '%s\n' "$USIG" > "$T_W/curl/resp.9.body"
    (
        _rcalls=0
        eval "_orig_$(declare -f mt_resp)"
        mt_resp() { _rcalls=$(( _rcalls + 1 )); (( _rcalls == 3 )) && SECONDS=$(( SECONDS + 61 )); _orig_mt_resp "$@"; }
        MT_UPDATE_KEYS="r1 $UPUB" MT_AGENT_POLLS=2 mt_agent_main
    ) > "$T_W/out" 2>&1
    check "upgrade кулдаун 60 с: повтор через 61 с сработал" '[ "$(t_calls)" = 9 ] && grep -qx "status=start" "$T_W/curl/argv.7" && grep -qx "REEXEC" "$T_W/calls"'

    # 12. Слежение за репозиторием при MT_AUTO_UPDATE=1: таймер — самообновление между опросами
    pair; fresh
    t_respond 200 "ok"                               # hello
    cp "$T_W/upd.sh" "$T_W/curl/resp.2.body"; printf '200' > "$T_W/curl/resp.2.code"
    t_respond 200 "$USIG"                            # .sig (итерация 1)
    t_respond 200 "idle"                             # poll 1
    cp "$T_W/upd.sh" "$T_W/curl/resp.5.body"; printf '200' > "$T_W/curl/resp.5.code"
    t_respond 200 "$USIG"                            # .sig (итерация 2)
    t_respond 200 "idle"                             # poll 2
    MT_AUTO_UPDATE=1 MT_UPDATE_KEYS="r1 $UPUB" MT_REPO_CHECK_EVERY=0 MT_AGENT_POLLS=2 mt_agent_main > "$T_W/out" 2>&1
    check "таймер: два скачивания из REPO_URL" '[ "$(grep -lxF "$REPO_URL" "$T_W"/curl/argv.* | wc -l)" = 2 ]'
    check "таймер: reexec по каждому обновлению" '[ "$(grep -c REEXEC "$T_W/calls")" = 2 ]'
    check "таймер: опросы продолжались"        '[ "$(grep -lx "wait=25" "$T_W"/curl/argv.* | wc -l)" = 2 ]'

    # 13. Репозиторий недоступен — строка в журнал, reexec нет, опрос продолжается
    pair; fresh
    t_respond 200 "ok"                               # hello (resp.1)
    # ответа №2 нет: скачивание падает (поддельный curl отвечает кодом 7)
    printf '200' > "$T_W/curl/resp.3.code"; printf 'idle\n' > "$T_W/curl/resp.3.body"
    MT_AUTO_UPDATE=1 MT_UPDATE_KEYS="r1 $UPUB" MT_REPO_CHECK_EVERY=0 MT_AGENT_POLLS=1 mt_agent_main > "$T_W/out" 2>&1
    check "репозиторий упал: reexec не было"   '[ ! -e "$T_W/calls" ]'
    check "репозиторий упал: строка в журнал"  'grep -q "проверка обновления не удалась" "$T_W/out"'
    check "репозиторий упал: опрос был"        'grep -qx "wait=25" "$T_W/curl/argv.3"'
fi

# 14. BBR + Cake: отдельное действие, без запуска тестов и без сводки
pair; fresh; rm -f "$MT_AGENT_DIR/bbr.last"
t_respond 200 "ok"                                   # start
t_respond 200 "ok"                                   # done
mt_agent_job "job Jbbr1111111111111111 bbr_cake" > "$T_W/out" 2>&1
check "BBR: enable_bbr_cake вызван"        'grep -qx "BBR" "$T_W/calls"'
check "BBR: type=done отправлен"           'grep -qx "type=done" "$T_W/curl/argv.2"'
check "BBR: тесты не запускались"          '! grep -q "^CAPTURE" "$T_W/calls"'

# 14б. Повторный BBR сразу подряд — блокируется отдельным bbr.last (пауза MT_LIM_GAP=30 с)
fresh; t_respond 200 "ok"
mt_agent_job "job Jbbr4444444444444444 bbr_cake" > "$T_W/out" 2>&1
check "BBR: повтор сразу → local_limit (≤30 с)" '! [ -e "$T_W/calls" ] && grep -qx "reason=local_limit" "$T_W/curl/argv.1" && grep -qE "^wait=([1-9]|[12][0-9]|30)$" "$T_W/curl/argv.1"'

# 16. Сразу после BBR идёт обычный тест: BBR не пишет agent.runs и не вызывает лимит
fresh
check "BBR: прогона в лимитах нет"          '[ ! -e "$MT_AGENT_DIR/agent.runs" ]'
t_respond 200 "ok"                                   # start ip_region
t_respond 200 "ok"                                   # done/render
mt_agent_job "job Jbbr3333333333333333 ip_region" > "$T_W/out" 2>&1
check "BBR: следующий тест запустился"      'grep -q "^CAPTURE run_ip_region" "$T_W/calls"'
check "BBR: local_limit не сработал"        '! grep -q "reason=local_limit" "$T_W"/curl/argv.*'

# 15. Ядро не применило BBR/Cake — failed, а не done
pair; fresh; rm -f "$MT_AGENT_DIR/agent.runs" "$MT_AGENT_DIR/bbr.last"
STUB_CC=cubic STUB_QD=fq_codel
t_respond 200 "ok"                                   # start
t_respond 200 "ok"                                   # failed
mt_agent_job "job Jbbr2222222222222222 bbr_cake" > "$T_W/out" 2>&1
check "BBR: причина bbr_cake"              'grep -qx "reason=bbr_cake" "$T_W/curl/argv.2"'
STUB_CC=bbr; STUB_QD=cake

# 17. [MA-8] Отзыв (revoked) внутри задания (step_tg_deliver стёр конфиг) → selfremove и 78, без 401-цикла
pair; fresh; : > "$MT_AGENT_UNIT"; mkdir -p "${MT_AGENT_BIN%/*}"; : > "$MT_AGENT_BIN"
rm -f "$MT_AGENT_DIR/agent.runs"
t_respond 200 "ok"                                   # hello
t_respond 200 "job Jrev1111111111111111 ip_region"   # poll 1
t_respond 200 "ok"                                   # start
t_respond 200 "ok"                                   # progress
t_respond 200 "ok"                                   # failed no_deliver (не важно)
(
    render_and_upload_summary() { mt_conf_wipe; : > "$SUMMARY_DIR/tg.revoked"; }
    MT_AGENT_POLLS=5 mt_agent_main
) > "$T_W/out" 2>&1; rc=$?
check "revoked в задании → 78, selfremove, без повторного poll" \
    '[ $rc = 78 ] && [ ! -e "$MT_CONF" ] && [ ! -e "$MT_AGENT_UNIT" ] && grep -q "disable multitest-agent" "$T_W/systemctl" && [ "$(grep -lx "wait=25" "$T_W"/curl/argv.* | wc -l)" = 1 ]'

# 18. [MA-9] 200:upgrade не блокирует цикл сна, переживает 404 от /v1/agent/upgrade, и ставит/логирует openssl
pair; fresh; rm -f "$MT_AGENT_DIR/agent.runs" "$T_W/sleeps"
t_respond 200 "ok"                                   # 1: hello
t_respond 200 "upgrade"                              # 2: poll 1
t_respond 404 "not found"                            # 3: /v1/agent/upgrade start (старый бэкенд 404 — не роняет)
# 4: REPO_URL отсутствует (код 7 → urc=2, reason=download)
printf '404' > "$T_W/curl/resp.5.code"; printf 'not found\n' > "$T_W/curl/resp.5.body"
printf '200' > "$T_W/curl/resp.6.code"; printf 'job Jupg1111111111111111 ip_region\n' > "$T_W/curl/resp.6.body"
printf '200' > "$T_W/curl/resp.7.code"; printf 'ok\n' > "$T_W/curl/resp.7.body"
printf '200' > "$T_W/curl/resp.8.code"; printf 'ok\n' > "$T_W/curl/resp.8.body"
(
    sleep() { echo "$1" >> "$T_W/sleeps"; }
    MT_UPDATE_KEYS="r1 AAAA" MT_AGENT_POLLS=2 mt_agent_main
) > "$T_W/out" 2>&1
check "upgrade сбой: нет sleep 60/300/3600" '! grep -qE "^(60|300|3600)$" "$T_W/sleeps" 2>/dev/null'
check "upgrade сбой: 404 на upgrade-event, но reason=download ушёл" 'grep -qx "status=start" "$T_W/curl/argv.3" && grep -qx "status=failed" "$T_W/curl/argv.5" && grep -qx "reason=download" "$T_W/curl/argv.5"'
check "upgrade сбой: следующее задание выполнено" 'grep -q "^CAPTURE run_ip_region" "$T_W/calls"'

pair; fresh
t_respond 200 "#!/bin/bash"                          # REPO_URL (другой хэш, чем MT_SELF)
(
    command() { [[ "$1" == -v && "$2" == openssl ]] && return 1; builtin command "$@"; }
    check_and_install() { echo "INSTALL $*" >> "$T_W/calls"; return 1; }
    MT_UPDATE_KEYS="r1 AAAA" mt_agent_selfupdate; r=$?
    printf '%s' "$MT_UPG_REASON" > "$T_W/upg_reason"
    exit "$r"
) > "$T_W/out" 2>&1; rc=$?
check "selfupdate без openssl: пробует поставить, затем rc 2 и reason=openssl" '[ $rc = 2 ] && grep -qx "INSTALL openssl" "$T_W/calls" && [ "$(cat "$T_W/upg_reason")" = openssl ] && grep -qF "нет openssl" "$T_W/out"'

# 19. [MA-5] Сторож BBR не наследует fd 9 (flock) и убирает временный файл при SIGTERM
pair; fresh; rm -f "$MT_AGENT_DIR/bbr.last" "$T_W/wd_fd9"
t_respond 200 "ok"; t_respond 200 "ok"
(
    mt_agent_watchdog() {
        if : >&9; then echo "OPEN" > "$T_W/wd_fd9"; else echo "CLOSED" > "$T_W/wd_fd9"; fi 2>/dev/null
    }
    mt_agent_job "job Jbbr5555555555555555 bbr_cake"
) > "$T_W/out" 2>&1
check "BBR watchdog: fd 9 закрыт"          '[ "$(cat "$T_W/wd_fd9" 2>/dev/null)" = CLOSED ]'

wdir="$T_W/wdtmp"; mkdir -p "$wdir"
MT_JOB_DIR="$T_W/wdjob"; mkdir -p "$MT_JOB_DIR"
(
    TMPDIR="$wdir"
    sleep() { command sleep 30; }
    mt_agent_watchdog $(( $(date +%s) + 600 )) &
    wp=$!
    command sleep 0.3
    kill "$wp" 2>/dev/null
    wait "$wp" 2>/dev/null
)
check "watchdog SIGTERM: временный файл удалён" '[ -z "$(ls -A "$wdir" 2>/dev/null)" ]'

# 20. [MA-6] mt_agent_refresh отслеживает изменение unit → mt_agent_reexec делает systemctl restart --no-block
fresh; MT_SELF="$T_ROOT/multitest.sh"
printf '[Service]\nExecStart=%s --agent\nMemoryMax=1G\n' "$MT_AGENT_BIN" > "$MT_AGENT_UNIT"
mt_agent_refresh "$T_ROOT/multitest.sh"
check "refresh при смене unit: MT_UNIT_CHANGED=1" '[ "$MT_UNIT_CHANGED" = 1 ]'
mt_agent_refresh "$T_ROOT/multitest.sh"
check "refresh без смены unit: MT_UNIT_CHANGED=0" '[ "$MT_UNIT_CHANGED" = 0 ]'
rm -f "$T_W/systemctl"
(
    MULTITEST_TEST=1 source "$T_ROOT/multitest.sh" ""
    MT_SYSTEMD="$T_W/systemd"; MT_AGENT_UNIT="$T_W/unit/multitest-agent.service"
    systemctl() { echo "systemctl $*" >> "$T_W/systemctl"; return 0; }
    MT_UNIT_CHANGED=1 mt_agent_reexec
)
rc=$?
check "reexec при смене unit: systemctl restart --no-block" '[ $rc = 0 ] && grep -qx "systemctl restart --no-block multitest-agent" "$T_W/systemctl"'
t_finish
