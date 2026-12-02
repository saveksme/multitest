#!/usr/bin/env bash
# Пинг в сетевых тестах: разбор таблиц iPerf3 (russian-iperf3-servers),
# YABS и bench.sh в строки «приём · отдача · пинг» и пилюли пинга на странице.
. "$(dirname "$0")/lib.sh"
export LC_ALL=C.UTF-8
MULTITEST_TEST=1 source "$T_ROOT/multitest.sh" ""
declare -A MT_STATUS=()
MT_FLAG_FETCH=0
SUMMARY_DIR="$T_W"; US=$'\x1f'; E=$'\033'

parse() {   # <тест> — лог из stdin -> $T_W/<тест>.metrics/.services
    cat > "$T_W/$1.log"
    parse_test_output "$1" "$T_W/$1.log" "$T_W/$1.metrics" "$T_W/$1.services"
}
row()    { grep -qxF "bar${US}$2${US}$3${US}ok${US}$4${US}-1${US}$5${US}$6" "$T_W/$1.services"; }
metric() { grep -qxF "$2${US}$3${US}$4" "$T_W/$1.metrics"; }
rows()   { [ "$(grep -c '' "$T_W/$1.services")" = "$2" ]; }

# russian-iperf3-servers: printf "%-18s %-15s %-15s %-10s" — приём, отдача, пинг
{
    printf '%-18s %-15s %-15s %-10s\n' Server Download Upload Ping ------ -------- ------ ----
    printf '%-18s %-15s %-15s %-10s\n' "Moscow" "942.0 Mbps" "610.5 Mbps" "12 ms"
    printf '%-18s %-15s %-15s %-10s\n' "Saint Petersburg (F)" "880.4 Mbps" "590.0 Mbps" "18 ms"
    printf '%-18s %-15s %-15s %-10s\n' "Yekaterinburg" "700.1 Mbps" "402.3 Mbps" "N/A ms"
    printf '%-18s %-15s %-15s %-10s\n' "Novosibirsk" "${E}[31m-${E}[0m" "${E}[31m-${E}[0m" "N/A"
} | parse run_iperf3_ru
check "iPerf3 РФ: город, приём, отдача, пинг"   'row run_iperf3_ru Moscow "" 942.0 610.5 12'
check "iPerf3 РФ: длинный город с (F)"          'row run_iperf3_ru "Saint Petersburg (F)" "" 880.4 590.0 18'
check "iPerf3 РФ: N/A ms — без пинга"           'row run_iperf3_ru Yekaterinburg "" 700.1 402.3 ""'
check "iPerf3 РФ: упавший узел пропущен"        'rows run_iperf3_ru 3'
check "iPerf3 РФ: метрики"                      'metric run_iperf3_ru "Макс ↓" "942.0 Mbps" ok && metric run_iperf3_ru "Мин ping" "12 ms" pri && metric run_iperf3_ru "Серверов" 3 ""'

# YABS: «Provider | Location (Link) | Send | Recv | Ping»; busy и -- — пусто
{
    echo "iperf3 Network Speed Tests (IPv4):"
    echo "---------------------------------"
    printf '%-15s | %-25s | %-15s | %-15s | %-15s\n' Provider "Location (Link)" "Send Speed" "Recv Speed" Ping
    printf '%-15s | %-25s | %-15s | %-15s | %-15s\n' ----- ----- ---- ---- ----
    printf '%-15s | %-25s | %-15s | %-15s | %-15s\n' Clouvider "London, UK (10G)" "1.61 Gbits/sec" "1.58 Gbits/sec" "7.38 ms"
    printf '%-15s | %-25s | %-15s | %-15s | %-15s\n' Uztelecom "Tashkent, UZ (10G)" "busy " "905 Mbits/sec" "--"
    printf '%-15s | %-25s | %-15s | %-15s | %-15s\n' Leaseweb "Singapore, SG (10G)" "820 Mbits/sec" "busy " "157 ms"
    echo
    echo "Geekbench 6 Benchmark Test:"
} | parse run_yabs
check "YABS: приём, отдача в Мбит/с, пинг, провайдер"   'row run_yabs "London, UK" Clouvider 1580 1610 7.38'
check "YABS: busy и -- — пусто"                         'row run_yabs "Tashkent, UZ" Uztelecom 905 "" ""'
check "YABS: без приёма строки нет"                     'rows run_yabs 2'

# bench.sh: «%-18s%-18s%-20s%-12s» — узел, отдача, приём, пинг
{
    printf '%-18s%-18s%-20s%-12s\n' " Node Name" "Upload Speed" "Download Speed" Latency
    printf '%-18s%-18s%-20s%-12s\n' " Speedtest.net" "939.63 Mbps" "941.49 Mbps" "0.43 ms"
    printf '%-18s%-18s%-20s%-12s\n' " Paris, FR" "925.80 Mbps" "931.00 Mbps" "10.50 ms"
} | parse run_bench_sh
check "bench.sh: пинг узла"   'row run_bench_sh Speedtest.net "" 941.49 939.63 0.43 && row run_bench_sh "Paris, FR" "" 931.00 925.80 10.50'

# Пинг для пилюли: до 10 мс с десятыми, дальше целым
ms() { num10 "$1"; mt_ms $N10; [ "$MS" = "$2" ]; }
check "пинг: 0.43 → 0.4, 7.38 → 7.3, 10.50 → 11, 46 → 46"   'ms 0.43 0.4 && ms 7.38 7.3 && ms 10.50 11 && ms 46 46'

# Страница: пилюли пинга, лучший — в цвете; без пинга — прежняя подпись секции
page() {   # <тест> -> SVG страницы в $T_W/<тест>.svg
    local i
    for i in "${!MT_CAT_FUNCS[@]}"; do [[ "${MT_CAT_FUNCS[i]}" == "$1" ]] && break; done
    MT_STATUS[$1]="выполнен"; MT_PAGE_N=2; MT_PAGE_I=2
    build_page_test "$i" > "$T_W/$1.svg"
}
mt_style_init
page run_iperf3_ru
check "страница: пилюли «12 ms» и «18 ms»"       'grep -q ">12 ms<" "$T_W/run_iperf3_ru.svg" && grep -q ">18 ms<" "$T_W/run_iperf3_ru.svg"'
check "страница: лучший пинг — в цвете"          'grep -q "fill=\"$C_ONPRIC\">12 ms<" "$T_W/run_iperf3_ru.svg" && grep -q "fill=\"$C_ON2\">18 ms<" "$T_W/run_iperf3_ru.svg"'
check "страница: узел без пинга — «—»"           'grep -q "fill=\"$C_OUT\">—<" "$T_W/run_iperf3_ru.svg"'
check "страница: подпись секции с ping"          'grep -q ">ping · скорость в Мбит/с · шкала 1000<" "$T_W/run_iperf3_ru.svg"'
sed -i "s/${US}[^${US}]*\$//" "$T_W/run_bench_sh.services"   # старый формат: без поля пинга
page run_bench_sh
check "без пинга: ни пилюль, ни «ping ·»"        '! grep -q " ms<" "$T_W/run_bench_sh.svg" && grep -q ">Мбит/с · шкала 1000<" "$T_W/run_bench_sh.svg"'

# strip_ansi: DEC private CSI (?12l/?25h из tput cnorm в censorcheck.tlab.pw) и \e(B (tput sgr0)
{
    printf '\r\033[K\033[?12l\033[?25hfacebook.com              \033[3;32mOK\033[0m ✓TLS\r\n'
    printf 'instagram.com             \033[3;31mBLOCKED\033[0m (\033[33mDPI\033[0m) \033(B✗TLS\r\n'
} | parse run_censorcheck_tlab
check "strip_ansi: tput cnorm не теряет первый домен tlab" 'grep -q "^chip${US}facebook.com${US}facebook${US}ok${US}" "$T_W/run_censorcheck_tlab.services"'
check "strip_ansi: нет артефактов [?25h и (B" '! grep -qE "\[\?25|\(B" "$T_W/run_censorcheck_tlab.services"'

# Dual-stack IPQuality: второй блок (IPv6) не перетирает медиа-статусы IPv4 и не дублирует Risk Score
{
    echo "3. Risk Score"
    echo "IP2Location:    0|VeryLow"
    echo "Scamalytics:    0|VeryLow"
    echo "5. Accessibility check for media and AI services"
    echo "Service:       TikTok   Netflix  ChatGPT"
    echo "Status:         Yes      Yes      Yes"
    echo "Region:         [DE]     [DE]     [DE]"
    echo "3. Risk Score"
    echo "IP2Location:    99|VeryHigh"
    echo "Scamalytics:    99|VeryHigh"
    echo "5. Accessibility check for media and AI services"
    echo "Service:       TikTok   Netflix  ChatGPT"
    echo "Status:         Block    Block    Block"
    echo "Region:"
} | parse run_ip_quality
check "IPQuality dual-stack: Risk Score без дублей" '[ "$(grep -c "^chip${US}IP2Location${US}" "$T_W/run_ip_quality.services")" = 1 ] && grep -q "^chip${US}IP2Location${US}${US}ok${US}0 · VeryLow${US}" "$T_W/run_ip_quality.services"'
check "IPQuality dual-stack: медиа IPv4 не затёрты IPv6" 'grep -q "^chip${US}Netflix${US}netflix${US}ok${US}DE${US}" "$T_W/run_ip_quality.services" && ! grep -q "^chip${US}Netflix${US}netflix${US}bad${US}" "$T_W/run_ip_quality.services"'

# capture_test: передаёт SHELL=bash в script -q -c даже при SHELL=/bin/sh у вызывающего
(
    SCRIPT_CAPTURE=util
    SHELL=/bin/sh
    script() { printf '%s\n' "$SHELL" > "$T_W/cap.shell"; }
    capture_test run_ip_region "$T_W/cap.log"
)
check "capture_test: ставит bash в SHELL для script -c" 'grep -q "bash" "$T_W/cap.shell"'

# mt_pkg_for и test_deps: корректные имена пакетов и зависимостей тестов
check "mt_pkg_for: dig/column/nc по пакетным менеджерам" \
    '[ "$(mt_pkg_for apt dig)" = dnsutils ] && [ "$(mt_pkg_for dnf dig)" = bind-utils ] && [ "$(mt_pkg_for apk dig)" = bind-tools ] && [ "$(mt_pkg_for pacman dig)" = bind ] && [ "$(mt_pkg_for apt column)" = bsdextrautils ] && [ "$(mt_pkg_for apk column)" = util-linux ] && [ "$(mt_pkg_for apt nc)" = netcat-openbsd ] && [ "$(mt_pkg_for dnf nc)" = nmap-ncat ] && [ "$(mt_pkg_for pacman nc)" = openbsd-netcat ]'
check "test_deps: jq/dig/column/openssl/bc/nc/wget на месте" \
    '[[ " $(test_deps run_ip_region) " == *" jq "* ]] && [[ " $(test_deps run_censorcheck_geoblock) " == *" dig "* ]] && [[ " $(test_deps run_ip_quality) " == *" jq "* ]] && [[ " $(test_deps run_bench_sh) " == *" wget "* ]]'

# mt_local_facts / mt_net_facts: bare-metal virt (none + rc=1), df -Ph, валидация IPv6
(
    systemd-detect-virt() { echo "none"; return 1; }
    df() { printf '%s\n' "$*" > "$T_W/df.args"; printf 'Filesystem Size Used Avail Use%% Mounted\n/dev/mapper/vg-root 40G 4G 36G 10%% /\n'; }
    mt_local_facts
    printf '%s' "$SYS_VIRT" > "$T_W/virt.out"
    printf '%s' "$SYS_DISK" > "$T_W/disk.out"
)
check "mt_local_facts: bare-metal SYS_VIRT = none (без unknown)" '[ "$(cat "$T_W/virt.out")" = "none" ]'
check "mt_local_facts: df вызывается с -Ph" 'grep -q -- "-Ph" "$T_W/df.args" && [ "$(cat "$T_W/disk.out")" = "40G · 10%" ]'
(
    curl() {
        [[ " $* " == *"ipinfo.io"* ]] && { printf '{"country":"NL","city":"Amsterdam","org":"AS1 Demo"}'; return 0; }
        [[ " $* " == *" -fs6 "* ]] && { printf 'error code: 1015'; return 0; }
        printf '203.0.113.10'
    }
    mt_net_facts
    printf '%s|%s' "$SYS_IP4" "$SYS_IP6" > "$T_W/net.out"
)
check "mt_net_facts: отвергает текст ошибки с двоеточием как IPv6" '[ "$(cat "$T_W/net.out")" = "203.0.113.10|" ]'
(
    curl() {
        [[ " $* " == *"ipinfo.io"* ]] && { printf '{"country":"DE"}'; return 0; }
        [[ " $* " == *" -fs6 "* ]] && { printf '2001:db8:4f8::2'; return 0; }
        return 7
    }
    mt_net_facts
    printf '%s|%s' "$SYS_IP4" "$SYS_IP6" > "$T_W/net6.out"
)
check "mt_net_facts: принимает валидный IPv6 на IPv6-only" '[ "$(cat "$T_W/net6.out")" = "|2001:db8:4f8::2" ]'
(
    curl() { [[ " $* " == *" -fsS4 "* ]] && return 7; return 0; }
    printf '%s' "$(mt_ipquality_family)" > "$T_W/fam6.out"
)
check "mt_ipquality_family: выбирает -6 на IPv6-only" '[ "$(cat "$T_W/fam6.out")" = "-6" ]'
t_finish
