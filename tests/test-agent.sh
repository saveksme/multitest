#!/usr/bin/env bash
# Агент: задания из Telegram, лимиты, revoked, backoff, служба — на поддельном curl.
. "$(dirname "$0")/lib.sh"
MULTITEST_TEST=1 source "$T_ROOT/multitest.sh" ""
t_fake_curl
MT_STATE_DIR="$T_W/state"; MT_CONF="$MT_STATE_DIR/agent.conf"
MT_AGENT_DIR="$T_W/agent"; MT_AGENT_UNIT="$T_W/unit/multitest-agent.service"; MT_SYSTEMD="$T_W/systemd"
MT_LOCK_FILE="$T_W/lock"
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

# 5. Лимиты: раньше 5 минут — отказ с ожиданием
fresh; t_respond 200 "ok"
mt_agent_job "job Jbbbbbbbbbbbbbbbbbbb ip_region" > "$T_W/out" 2>&1
check "лимит частоты → local_limit"      '[ ! -e "$T_W/calls" ] && grep -qx "reason=local_limit" "$T_W/curl/argv.1" && grep -qE "^wait=[0-9]+$" "$T_W/curl/argv.1"'
printf -v now '%(%s)T' -1
: > "$MT_AGENT_DIR/agent.runs"
for (( k = 0; k < MT_LIM_HEAVY; k++ )); do printf '%s 1\n' $(( now - 7200 + k * 600 )) >> "$MT_AGENT_DIR/agent.runs"; done
w=$(mt_agent_limits "yabs"); rc=$?
check "тяжёлых сверх лимита в сутки — нельзя" '[ $rc = 1 ] && [ "$w" = 3600 ]'
w=$(mt_agent_limits "ip_region"); rc=$?
check "лёгкий тест при этом можно"       '[ $rc = 0 ]'
printf '%s 0\n' $(( now + 99999 )) > "$MT_AGENT_DIR/agent.runs"
w=$(mt_agent_limits "ip_region"); rc=$?
check "время из будущего не ломает лимит" '[ $rc = 1 ] && [ "$w" -le 300 ]'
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
check "hello с agent=1 и лимитами"       'grep -qx "agent=1" "$T_W/curl/argv.1" && grep -qx "lim=300,12,4" "$T_W/curl/argv.1"'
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
check "unit: systemd-изоляция"           'grep -qx "ProtectHome=yes" "$MT_AGENT_UNIT" && grep -qx "PrivateTmp=yes" "$MT_AGENT_UNIT" && grep -qx "MemoryMax=1G" "$MT_AGENT_UNIT"'
check "unit: без Nice/ProtectSystem"     '! grep -qE "^(Nice|IOSchedulingClass|ProtectSystem|UMask)=" "$MT_AGENT_UNIT"'

# 11. Без MT_UPDATE_KEYS upgrade не качает (fail-closed), а фоновый таймер выключен по умолчанию
pair; fresh
t_respond 200 "ok"                                   # hello
t_respond 200 "upgrade"                              # poll
MT_UPDATE_KEYS="" MT_AGENT_POLLS=1 mt_agent_main > "$T_W/out" 2>&1
check "upgrade без ключа: ничего не качает" '! grep -q "REEXEC" "$T_W/calls" 2>/dev/null && [ "$(t_calls)" = 2 ] && grep -q "вручную" "$T_W/out"'

pair; fresh
t_respond 200 "ok"                                   # hello
t_respond 200 "idle"                                 # poll
MT_REPO_CHECK_EVERY=0 MT_AGENT_POLLS=1 mt_agent_main > "$T_W/out" 2>&1
check "фоновый таймер по умолчанию выключен" '[ "$(t_calls)" = 2 ] && ! grep -qF "$REPO_URL" "$T_W"/curl/argv.*'

# 11б. Подписанный upgrade по кнопке из бота работает даже при MT_AUTO_UPDATE=0
if command -v openssl >/dev/null 2>&1; then
    openssl ecparam -name prime256v1 -genkey -noout -out "$T_W/upd.key" 2>/dev/null
    UPUB=$(openssl ec -in "$T_W/upd.key" -pubout -outform DER 2>/dev/null | openssl base64 -A)
    cp "$T_ROOT/multitest.sh" "$T_W/upd.sh"
    echo "# signed-release" >> "$T_W/upd.sh"
    USIG="r1 $(openssl dgst -sha256 -sign "$T_W/upd.key" "$T_W/upd.sh" | openssl base64 -A)"

    # Поддельный скрипт с вредоносным телом НЕ должен выполниться в mt_agent_ok
    printf '#!/bin/bash\ntouch %s/pwn_upd\necho agent-ok\n' "$T_W" > "$T_W/evil_upd.sh"
    pair; fresh
    t_respond 200 "ok"                               # hello
    t_respond 200 "upgrade"                          # poll
    t_respond 200 "$(cat "$T_W/evil_upd.sh")"        # подменённый скрипт
    t_respond 200 "$USIG"                            # подпись от другого файла
    MT_UPDATE_KEYS="r1 $UPUB" MT_AGENT_POLLS=1 mt_agent_main > "$T_W/out" 2>&1
    check "подпись: битая подпись отклонена до запуска" '! [ -e "$T_W/pwn_upd" ] && ! [ -e "$T_W/calls" ] && grep -q "подпись обновления не прошла" "$T_W/out"'

    pair; fresh
    t_respond 200 "ok"                               # hello
    t_respond 200 "upgrade"                          # poll
    # Пишем тело напрямую (t_respond добавил бы лишний \n и сломал подпись)
    cp "$T_W/upd.sh" "$T_W/curl/resp.3.body"; printf '200' > "$T_W/curl/resp.3.code"
    t_respond 200 "$USIG"                            # .sig
    MT_UPDATE_KEYS="r1 $UPUB" MT_AGENT_POLLS=1 mt_agent_main > "$T_W/out" 2>&1
    check "upgrade из бота: reexec вызван"      'grep -qx "REEXEC" "$T_W/calls"'
    check "upgrade из бота: копия заменена"     'grep -q "signed-release" "$MT_AGENT_BIN"'
    check "upgrade из бота: тянул REPO_URL и .sig" 'grep -qxF "$REPO_URL" "$T_W/curl/argv.3" && grep -qxF "${REPO_URL}.sig" "$T_W/curl/argv.4"'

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

# 14б. Повторный BBR сразу подряд — блокируется отдельным bbr.last
fresh; t_respond 200 "ok"
mt_agent_job "job Jbbr4444444444444444 bbr_cake" > "$T_W/out" 2>&1
check "BBR: повтор сразу → local_limit"     '! [ -e "$T_W/calls" ] && grep -qx "reason=local_limit" "$T_W/curl/argv.1"'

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
t_finish
