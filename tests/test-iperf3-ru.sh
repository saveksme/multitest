#!/usr/bin/env bash
# Встроенный раннер run_iperf3_ru: построчный вывод, разбор parse_iperf3,
# переход на fallback, бюджет MT_IPERF_HOST_BUDGET, сохранение частичного вывода
# при killed=timeout в mt_run_selected, экспорт всех хелперов в capture_test.
. "$(dirname "$0")/lib.sh"
export LC_ALL=C.UTF-8
t_need timeout awk

REAL_JQ=$(command -v jq 2>/dev/null || true)

MULTITEST_TEST=1 source "$T_ROOT/multitest.sh" ""
US=$'\x1f'

# 1. Базовые дефолты, зависимости и отсутствие внешнего speedtest.sh
check "дефолты: MT_IPERF_HOST_BUDGET=20 и PROBE_TIMEOUT=5" \
    '[ "$MT_IPERF_HOST_BUDGET" = 20 ] && [ "$MT_IPERF_PROBE_TIMEOUT" = 5 ]'
check "test_deps: run_iperf3_ru требует iperf3 jq" \
    '[ "$(test_deps run_iperf3_ru)" = "iperf3 jq" ]'
check "нет вызова внешнего russian-iperf3-servers/speedtest.sh" \
    '! grep -qE "russian-iperf3-servers.*speedtest\.sh" "$T_ROOT/multitest.sh"'

# Поддельные бинарники в $T_W/bin (работают и через timeout, и в дочернем bash -c capture_test)
mkdir -p "$T_W/bin"

cat > "$T_W/bin/jq" <<'EOF'
#!/usr/bin/env bash
input=$(cat)
[[ "$input" == *'"error"'* ]] && exit 0
printf '%s\n' "$input" | LC_ALL=C awk '
    { s = s " " $0 }
    END {
        r = ""; u = ""
        if (match(s, /"sum_received"[^{]*\{[^}]*"bits_per_second"[ \t]*:[ \t]*[0-9.eE+-]+/)) {
            t = substr(s, RSTART, RLENGTH)
            sub(/^.*"bits_per_second"[ \t]*:[ \t]*/, "", t)
            r = t
        }
        if (match(s, /"sum_sent"[^{]*\{[^}]*"bits_per_second"[ \t]*:[ \t]*[0-9.eE+-]+/)) {
            t = substr(s, RSTART, RLENGTH)
            sub(/^.*"bits_per_second"[ \t]*:[ \t]*/, "", t)
            u = t
        }
        if (r != "" && u != "") printf "%s %s\n", r, u
    }'
EOF
chmod +x "$T_W/bin/jq"

cat > "$T_W/bin/ping" <<'EOF'
#!/usr/bin/env bash
host="${@: -1}"
case "${T_PING_MODE:-iputils}" in
    busybox)
        echo "PING $host (198.51.100.1): 56 data bytes"
        echo "64 bytes from 198.51.100.1: seq=0 ttl=56 time=21.400 ms"
        echo "--- $host ping statistics ---"
        echo "4 packets transmitted, 4 packets received, 0% packet loss"
        echo "round-trip min/avg/max = 18.000/21.400/25.000 ms"
        exit 0 ;;
    fail)
        echo "PING $host (198.51.100.1) 56(84) bytes of data."
        echo "4 packets transmitted, 0 received, 100% packet loss"
        exit 1 ;;
    *)
        avg="15.0"
        case "$host" in
            spd-rudp.hostkey.ru)            avg="12.3" ;;
            mskst.st.mtsws.net)             avg="14.5" ;;
            st.spb.ertelecom.ru)            avg="18.7" ;;
            speed-vld.vtt.net)              avg="24.6" ;;
            speed-nn.vtt.net)               avg="22.1" ;;
            speed-sar.vtt.net)              avg="29.4" ;;
            kazst.st.mtsws.net)             avg="31.0" ;;
            speed.vtt.net)                  avg="35.8" ;;
            tumst.st.mtsws.net)             avg="48.2" ;;
            voronezh-speedtest.corbina.net) avg="27.3" ;;
        esac
        echo "PING $host (198.51.100.1) 56(84) bytes of data."
        echo "64 bytes from 198.51.100.1: icmp_seq=1 ttl=56 time=${avg} ms"
        echo "--- $host ping statistics ---"
        echo "4 packets transmitted, 4 received, 0% packet loss, time 3000ms"
        echo "rtt min/avg/max/mdev = 10.000/${avg}00/50.000/1.000 ms"
        exit 0 ;;
esac
EOF
chmod +x "$T_W/bin/ping"

cat > "$T_W/bin/iperf3" <<'EOF'
#!/usr/bin/env bash
host="" port="" streams="1" json=0
while (( $# > 0 )); do
    case "$1" in
        -c) host="$2"; shift 2 ;;
        -p) port="$2"; shift 2 ;;
        -P) streams="$2"; shift 2 ;;
        -J) json=1; shift ;;
        *)  shift ;;
    esac
done

mode="probe"
(( json == 1 )) && mode="run"
[[ -n "${T_IPERF_LOG:-}" ]] && printf '%s %s %s %s\n' "$mode" "$host" "$port" "$streams" >> "$T_IPERF_LOG"

emit_json() {
    printf '{"end":{"sum_received":{"bits_per_second":%s},"sum_sent":{"bits_per_second":%s}}}\n' "$1" "$2"
}

case "${T_IPERF_SCENARIO:-happy}" in
    happy)
        # При старте второго города проверяем, что шапка и Москва уже выведены построчно
        if [[ "$mode" == probe && "$host" == "st.spb.ertelecom.ru" && -n "${T_STREAM_OUT:-}" ]]; then
            if grep -q '^Server ' "$T_STREAM_OUT" 2>/dev/null && grep -q '^Moscow ' "$T_STREAM_OUT" 2>/dev/null; then
                echo "OK" > "${T_STREAM_MARK:?}"
            fi
        fi
        # Москва: 5201 занят (busy), 5202 свободен
        if [[ "$host" == "spd-rudp.hostkey.ru" && "$port" == "5201" ]]; then
            echo "iperf3: error - the server is busy running a test. try again later" >&2
            exit 1
        fi
        if (( json == 0 )); then
            exit 0
        fi
        # СПб: -P 8 падает, -P 4 проходит; Нижний: -P 8 и -P 4 падают, -P 1 проходит
        if [[ "$host" == "st.spb.ertelecom.ru" && "$streams" == "8" ]]; then
            exit 1
        fi
        if [[ "$host" == "speed-nn.vtt.net" && "$streams" != "1" ]]; then
            exit 1
        fi
        case "$host" in
            spd-rudp.hostkey.ru) emit_json 942000000 610500000 ;;
            st.spb.ertelecom.ru) emit_json 880400000 590000000 ;;
            speed-nn.vtt.net)    emit_json 715200000 502800000 ;;
            kazst.st.mtsws.net)  emit_json 640000000 480000000 ;;
            tumst.st.mtsws.net)  emit_json 510500000 410000000 ;;
            *)                   emit_json 300000000 250000000 ;;
        esac
        exit 0 ;;

    fallback)
        case "$host" in
            spd-rudp.hostkey.ru)
                echo "iperf3: error - the server is busy running a test. try again later" >&2
                exit 1 ;;
            st.spb.ertelecom.ru)
                sleep 10
                exit 1 ;;
            speed-nn.vtt.net)
                echo "iperf3: error - unable to connect to server: Name or service not known" >&2
                exit 1 ;;
            kazst.st.mtsws.net)
                if (( json == 0 )); then exit 0; fi
                printf '{"error":"the server is busy running a test. try again later"}\n'
                exit 0 ;;
            tumst.st.mtsws.net|voronezh-speedtest.corbina.net)
                echo "iperf3: error - unable to connect to server: Connection refused" >&2
                exit 1 ;;
            mskst.st.mtsws.net)
                (( json == 0 )) && exit 0
                emit_json 820000000 790000000; exit 0 ;;
            speed-vld.vtt.net)
                (( json == 0 )) && exit 0
                emit_json 630500000 605000000; exit 0 ;;
            speed-sar.vtt.net)
                (( json == 0 )) && exit 0
                emit_json 540200000 512000000; exit 0 ;;
            speed.vtt.net)
                (( json == 0 )) && exit 0
                emit_json 495000000 470000000; exit 0 ;;
        esac
        exit 1 ;;

    hang)
        sleep 10
        exit 1 ;;

    dns_fail)
        echo "iperf3: error - unable to connect to server: Name or service not known" >&2
        exit 1 ;;

    all_fail)
        echo "iperf3: error - unable to connect to server: Connection refused" >&2
        exit 1 ;;
esac
EOF
chmod +x "$T_W/bin/iperf3"

export PATH="$T_W/bin:$PATH"

# 2. Основной прогон: busy → следующий порт, -P 8→4→1, построчный вывод, разбор parse_iperf3
export T_IPERF_SCENARIO="happy"
export T_IPERF_LOG="$T_W/happy.calls"
export T_STREAM_OUT="$T_W/happy.out"
export T_STREAM_MARK="$T_W/stream.ok"
export T_PING_MODE="iputils"
: > "$T_IPERF_LOG"
MT_IPERF_HOST_BUDGET=4 MT_IPERF_PROBE_TIMEOUT=2 MT_IPERF_TEST_TIME=1 MT_IPERF_RUN_TIMEOUT=5 \
    run_iperf3_ru > "$T_STREAM_OUT" 2>&1
rc=$?

check "run_iperf3_ru: успешный код выхода" '[ $rc = 0 ]'
check "шапка в точном порядке Download / Upload / Ping" \
    'grep -qx "Server             Download        Upload          Ping" "$T_STREAM_OUT"'
check "построчный вывод: шапка и Moscow выведены до старта 2-го города" \
    '[ "$(cat "$T_STREAM_MARK" 2>/dev/null)" = "OK" ]'
check "busy на 5201 → переход на 5202" \
    'grep -qx "probe spd-rudp.hostkey.ru 5201 1" "$T_IPERF_LOG" && grep -qx "run spd-rudp.hostkey.ru 5202 8" "$T_IPERF_LOG"'
check "отказ -P 8 → fallback на -P 4 (СПб)" \
    'grep -qx "run st.spb.ertelecom.ru 5201 8" "$T_IPERF_LOG" && grep -qx "run st.spb.ertelecom.ru 5201 4" "$T_IPERF_LOG"'
check "отказ -P 8 и -P 4 → fallback на -P 1 (Нижний)" \
    'grep -qx "run speed-nn.vtt.net 5201 1" "$T_IPERF_LOG"'

parse_test_output run_iperf3_ru "$T_STREAM_OUT" "$T_W/happy.m" "$T_W/happy.s"
check "parse_iperf3: разобраны все 5 городов" '[ "$(grep -c "" "$T_W/happy.s")" = 5 ]'
check "parse_iperf3: Moscow Download/Upload/Ping" \
    'grep -qxF "bar${US}Moscow${US}${US}ok${US}942.0${US}-1${US}610.5${US}12.3" "$T_W/happy.s"'
check "parse_iperf3: Saint Petersburg Download/Upload/Ping" \
    'grep -qxF "bar${US}Saint Petersburg${US}${US}ok${US}880.4${US}-1${US}590.0${US}18.7" "$T_W/happy.s"'
check "parse_iperf3: метрики Макс ↓, Мин ping, Серверов" \
    'grep -qxF "Макс ↓${US}942.0 Mbps${US}ok" "$T_W/happy.m" && grep -qxF "Мин ping${US}12.3 ms${US}pri" "$T_W/happy.m" && grep -qxF "Серверов${US}5${US}" "$T_W/happy.m"'

# 3. Переход на fallback-серверы при busy / зависании / DNS / JSON error и пропуск мёртвого города
unset T_STREAM_OUT T_STREAM_MARK
export T_IPERF_SCENARIO="fallback"
export T_IPERF_LOG="$T_W/fallback.calls"
: > "$T_IPERF_LOG"
MT_IPERF_HOST_BUDGET=1 MT_IPERF_PROBE_TIMEOUT=1 MT_IPERF_TEST_TIME=1 MT_IPERF_RUN_TIMEOUT=5 \
    run_iperf3_ru > "$T_W/fallback.out" 2>&1
rc=$?

parse_test_output run_iperf3_ru "$T_W/fallback.out" "$T_W/fallback.m" "$T_W/fallback.s"
check "fallback: код 0 при 4 живых и 1 мёртвом городе" '[ $rc = 0 ]'
check "fallback: 4 живых города в .services (Tyumen пропущен)" '[ "$(grep -c "" "$T_W/fallback.s")" = 4 ]'
check "fallback: Moscow → mskst.st.mtsws.net (3333)" \
    'grep -qxF "bar${US}Moscow${US}${US}ok${US}820.0${US}-1${US}790.0${US}14.5" "$T_W/fallback.s"'
check "fallback: Saint Petersburg (hang) → Vladimir" \
    'grep -qxF "bar${US}Vladimir${US}${US}ok${US}630.5${US}-1${US}605.0${US}24.6" "$T_W/fallback.s"'
check "fallback: Nizhny Novgorod (DNS) → Saransk" \
    'grep -qxF "bar${US}Saransk${US}${US}ok${US}540.2${US}-1${US}512.0${US}29.4" "$T_W/fallback.s"'
check "fallback: Kazan (JSON error) → Saratov" \
    'grep -qxF "bar${US}Saratov${US}${US}ok${US}495.0${US}-1${US}470.0${US}35.8" "$T_W/fallback.s"'
check "fallback: мёртвый Tyumen выведен с прочерками" \
    'grep -qE "^Tyumen[[:space:]]+-[[:space:]]+-[[:space:]]+N/A$" "$T_W/fallback.out"'

# 4. Бюджет MT_IPERF_HOST_BUDGET=2 при 9 висящих портах и быстрый отказ на DNS-ошибке
export T_IPERF_SCENARIO="hang"
export T_IPERF_LOG="$T_W/hang.calls"
: > "$T_IPERF_LOG"
printf -v t0 '%(%s)T' -1
MT_IPERF_HOST_BUDGET=2 MT_IPERF_PROBE_TIMEOUT=1 \
    mt_iperf3_find_port "spd-rudp.hostkey.ru" "5201 5202 5203 5204 5205 5206 5207 5208 5209" > "$T_W/hang.port"
rc=$?
printf -v t1 '%(%s)T' -1
dt=$(( t1 - t0 ))
probed=$(wc -l < "$T_IPERF_LOG")
check "бюджет хоста: 9 висящих портов оборваны по бюджету 2 с (за ${dt}с, портов: ${probed})" \
    '[ $rc -ne 0 ] && [ ! -s "$T_W/hang.port" ] && [ "$dt" -le 4 ] && [ "$probed" -le 3 ] && [ "$probed" -ge 1 ]'

export T_IPERF_SCENARIO="dns_fail"
export T_IPERF_LOG="$T_W/dns.calls"
: > "$T_IPERF_LOG"
MT_IPERF_HOST_BUDGET=20 MT_IPERF_PROBE_TIMEOUT=5 \
    mt_iperf3_find_port "bad.invalid" "5201 5202 5203 5204 5205 5206 5207 5208 5209" >/dev/null
rc=$?
check "ошибка DNS: выход после 1-го порта, не перебирает 9" \
    '[ $rc -ne 0 ] && [ "$(wc -l < "$T_IPERF_LOG")" -eq 1 ]'

# 5. Пинг: BusyBox-формат, отказ ping и отсутствие бинарника ping → N/A без падения
bb_ms=$(T_PING_MODE=busybox mt_iperf3_ping "example.test")
check "mt_iperf3_ping: формат BusyBox (round-trip min/avg/max)" '[ "$bb_ms" = "21.4" ]'
T_PING_MODE=fail mt_iperf3_ping "example.test" >/dev/null 2>&1; rc=$?
check "mt_iperf3_ping: 100% потерь → rc!=0" '[ $rc -ne 0 ]'
nop_out=$(T_IPERF_SCENARIO=happy T_PING_MODE=fail mt_iperf3_city "Moscow" "spd-rudp.hostkey.ru" "5202" "" "" "")
check "отказ ping → N/A в строке без падения города" \
    'printf "%s\n" "$nop_out" | grep -qE "^Moscow[[:space:]]+942\.0 Mbps[[:space:]]+610\.5 Mbps[[:space:]]+N/A$"'
# Проверка отсутствия команды ping (переопределяем command -v локально в подоболочке)
noping_rc=$( ( command() { [[ "$1" == -v && "$2" == ping ]] && return 1; builtin command "$@"; }; mt_iperf3_ping "example.test" >/dev/null 2>&1; echo $? ) )
check "отсутствие бинарника ping → безопасный возврат 1 (N/A)" '[ "$noping_rc" -ne 0 ]'

# 6. Все хосты недоступны → rc=1 и 0 строк в парсере
export T_IPERF_SCENARIO="all_fail"
run_iperf3_ru > "$T_W/allfail.out" 2>&1; rc=$?
parse_test_output run_iperf3_ru "$T_W/allfail.out" "$T_W/allfail.m" "$T_W/allfail.s"
check "все серверы мертвы → rc=1 и пустые метрики/сервисы" \
    '[ $rc -ne 0 ] && [ ! -s "$T_W/allfail.m" ] && [ ! -s "$T_W/allfail.s" ]'

# 7. Реальный jq (если установлен в системе) — проверка самого jq-фильтра из mt_iperf3_run_host
if [[ -n "$REAL_JQ" ]]; then
    mkdir -p "$T_W/realjq"
    cp "$T_W/bin/iperf3" "$T_W/bin/ping" "$T_W/realjq/"
    ln -sf "$REAL_JQ" "$T_W/realjq/jq"
    real_pair=$(PATH="$T_W/realjq:${PATH#"$T_W/bin:"}" T_IPERF_SCENARIO=happy mt_iperf3_run_host "spd-rudp.hostkey.ru" "5202")
    real_err=$(PATH="$T_W/realjq:${PATH#"$T_W/bin:"}" T_IPERF_SCENARIO=fallback mt_iperf3_run_host "kazst.st.mtsws.net" "3333")
    check "реальный jq: валидный JSON разбирается в 942.0 610.5" '[ "$real_pair" = "942.0 610.5" ]'
    check "реальный jq: JSON с полем error отвергается" '[ -z "$real_err" ]'
fi

# 8. capture_test: все новые хелперы экспортированы и run_iperf3_ru работает в дочернем bash -c
export T_IPERF_SCENARIO="happy"
export T_PING_MODE="iputils"
export T_IPERF_LOG="$T_W/cap.calls"
: > "$T_IPERF_LOG"
SCRIPT_CAPTURE="pipe" \
MT_IPERF_HOST_BUDGET=4 MT_IPERF_PROBE_TIMEOUT=2 MT_IPERF_TEST_TIME=1 MT_IPERF_RUN_TIMEOUT=5 \
    capture_test run_iperf3_ru "$T_W/cap.log" >/dev/null 2>&1
rc=$?
parse_test_output run_iperf3_ru "$T_W/cap.log" "$T_W/cap.m" "$T_W/cap.s"
check "capture_test: run_iperf3_ru отработал в подоболочке без command not found" \
    '[ $rc = 0 ] && ! grep -qi "command not found" "$T_W/cap.log"'
check "capture_test: лог разобран в 5 городов" '[ "$(grep -c "" "$T_W/cap.s")" = 5 ]'
cap_src=$(declare -f capture_test)
for fn in mt_iperf3_timeout mt_iperf3_ping mt_iperf3_find_port mt_iperf3_run_host mt_iperf3_city; do
    check "capture_test экспортирует $fn" '[[ "$cap_src" == *"$fn"* ]]'
done

# 9. mt_run_selected: при killed=timeout частичный лог сохраняется как выполнен, пустой/без данных → ошибка
(
    MULTITEST_TEST=1 source "$T_ROOT/multitest.sh" ""
    mt_headless_init
    install_deps_for()          { :; }
    render_and_upload_summary() { :; }
    MT_SUMMARY_ROOT="$T_W/sel"; mkdir -p "$MT_SUMMARY_ROOT"
    MT_LOCK_FILE="$T_W/sel.lock"
    MT_JOB_DIR="$T_W/job1"; mkdir -p "$MT_JOB_DIR"

    # 9а. Частичный вывод (2 города успели напечататься до таймаута)
    capture_test() {
        {
            printf '%-18s %-15s %-15s %s\n' "Server" "Download" "Upload" "Ping"
            printf '%-18s %-15s %-15s %s\n' "------" "--------" "------" "----"
            printf '%-18s %-15s %-15s %s\n' "Moscow" "942.0 Mbps" "610.5 Mbps" "12.3 ms"
            printf '%-18s %-15s %-15s %s\n' "Vladimir" "630.5 Mbps" "605.0 Mbps" "24.6 ms"
        } > "$2"
        printf 'timeout\n' > "$MT_JOB_DIR/killed.$MT_TEST_NUM"
    }
    mt_sel_from_spec "iperf3_ru"
    mt_run_selected > "$T_W/sel1.out" 2>&1
    printf '%s\n' "${MT_STATUS[run_iperf3_ru]}" > "$T_W/sel1.st"
    cp "$SUMMARY_DIR/run_iperf3_ru.metrics" "$T_W/sel1.m" 2>/dev/null || : > "$T_W/sel1.m"
    cp "$SUMMARY_DIR/run_iperf3_ru.services" "$T_W/sel1.s" 2>/dev/null || : > "$T_W/sel1.s"

    # 9б. Пустой лог при таймауте → ошибка
    MT_JOB_DIR="$T_W/job2"; mkdir -p "$MT_JOB_DIR"
    capture_test() {
        : > "$2"
        printf 'timeout\n' > "$MT_JOB_DIR/killed.$MT_TEST_NUM"
    }
    mt_sel_from_spec "iperf3_ru"
    mt_run_selected > "$T_W/sel2.out" 2>&1
    printf '%s\n' "${MT_STATUS[run_iperf3_ru]}" > "$T_W/sel2.st"

    # 9в. Только шапка (0 измеренных городов) при таймауте → ошибка
    MT_JOB_DIR="$T_W/job3"; mkdir -p "$MT_JOB_DIR"
    capture_test() {
        {
            printf '%-18s %-15s %-15s %s\n' "Server" "Download" "Upload" "Ping"
            printf '%-18s %-15s %-15s %s\n' "------" "--------" "------" "----"
        } > "$2"
        printf 'timeout\n' > "$MT_JOB_DIR/killed.$MT_TEST_NUM"
    }
    mt_sel_from_spec "iperf3_ru"
    mt_run_selected > "$T_W/sel3.out" 2>&1
    printf '%s\n' "${MT_STATUS[run_iperf3_ru]}" > "$T_W/sel3.st"
)

check "mt_run_selected timeout + частичный лог → выполнен" \
    '[ "$(cat "$T_W/sel1.st")" = "выполнен" ]'
check "mt_run_selected timeout + частичный лог → сохранены 2 города и метрики" \
    '[ "$(grep -c "" "$T_W/sel1.s")" = 2 ] && grep -qxF "Серверов${US}2${US}" "$T_W/sel1.m"'
check "mt_run_selected timeout + пустой лог → ошибка" \
    '[ "$(cat "$T_W/sel2.st")" = "ошибка" ]'
check "mt_run_selected timeout + только шапка (0 данных) → ошибка" \
    '[ "$(cat "$T_W/sel3.st")" = "ошибка" ]'

t_finish
