#!/usr/bin/env bash
# Установка и агент: служба живёт в своей копии скрипта, которую обычная установка не трогает;
# ставится только сборка с агентом. Сюда из прода: /usr/local/bin/multitest переписали версией
# 2.0 без агента, служба (--agent, stdin=/dev/null) ушла в меню и залила диск журналом.
. "$(dirname "$0")/lib.sh"
t_need timeout cksum
MULTITEST_TEST=1 source "$T_ROOT/multitest.sh" ""
t_fake_curl
MT_STATE_DIR="$T_W/state"; MT_CONF="$MT_STATE_DIR/agent.conf"
MT_AGENT_DIR="$T_W/agent"; MT_SYSTEMD="$T_W/systemd"; MT_LOCK_FILE="$T_W/lock"
MT_CONTAINER=0
MT_AGENT_UNIT="$T_W/unit/multitest-agent.service"
MT_CLI_BIN="$T_W/usr/bin/multitest"; MT_AGENT_BIN="$T_W/usr/lib/multitest/multitest"
mkdir -p "$MT_AGENT_DIR" "$T_W/unit" "$MT_SYSTEMD" "$T_W/usr/bin"
# T_ACTIVE=1 — служба уже идёт (is-active отвечает «да»)
systemctl() { echo "systemctl $*" >> "$T_W/systemctl"; [[ "$1" != is-active || "${T_ACTIVE:-0}" == 1 ]]; }
mt_agent_reexec() { echo "REEXEC $MT_AGENT_BIN" >> "$T_W/calls"; }
cp "$T_ROOT/multitest.sh" "$T_W/new.sh"
# Версия 2.0 как на проде: флаги не разбирает, меню крутит на EOF.
cat > "$T_W/old.sh" <<'EOF'
#!/bin/bash
SCRIPT_VERSION="2.0"
pause_prompt() { echo "Нажмите Enter для возврата в меню..."; read -r; }
while true; do
    printf '%s\n' "== MULTITEST ==" " 1) IP Region" " 0) Выход"
    printf 'Выберите пункт [0-14]: '
    read -r choice
    case "$choice" in 0) exit 0 ;; *) echo "Неверный выбор. Попробуйте снова."; pause_prompt ;; esac
done
EOF
fresh() { rm -rf "$T_W/curl" "$T_W/systemctl" "$T_W/calls" "$MT_AGENT_UNIT" "$MT_CLI_BIN" "$T_W/usr/lib"; mkdir -p "$T_W/curl"; }
same() { [ -f "$1" ] && [ -f "$2" ] && [ "$(cksum < "$1")" = "$(cksum < "$2")" ]; }
unit_ok() {
    grep -qx "ExecStart=$MT_AGENT_BIN --agent" "$MT_AGENT_UNIT" && grep -qx "StandardInput=null" "$MT_AGENT_UNIT" \
        && grep -qx "LogRateLimitIntervalSec=30s" "$MT_AGENT_UNIT" && grep -qx "LogRateLimitBurst=1000" "$MT_AGENT_UNIT" \
        && grep -qx "RestartPreventExitStatus=78" "$MT_AGENT_UNIT" && grep -qx "StartLimitBurst=5" "$MT_AGENT_UNIT"
}

# 0. Фикстура и правда воспроизводит прод: ~мегабайт за пару секунд
n=$(timeout 2 bash "$T_W/old.sh" --agent </dev/null 2>&1 | wc -c)
check "фикстура 2.0: --agent на /dev/null — поток меню"  '[ "$n" -gt 100000 ]'

# 1. Проверка кандидата: старая версия не проходит, быстро и без залитой памяти
check "новая сборка умеет агента"                      'mt_agent_ok "$T_W/new.sh"'
t0=$SECONDS; mt_agent_ok "$T_W/old.sh"; rc=$?
check "2.0 — не умеет, проверка не виснет"              '[ $rc != 0 ] && [ $(( SECONDS - t0 )) -lt 20 ]'
printf '<html>404</html>\n' > "$T_W/html.sh"; printf '#!/bin/bash\nif then\n' > "$T_W/broken.sh"
check "страница ошибки и битый скрипт — не умеют"      '! mt_agent_ok "$T_W/html.sh" && ! mt_agent_ok "$T_W/broken.sh"'

# 2. Включение агента: копия службы отдельно от /usr/local/bin, unit с потолком журнала
fresh; MT_SELF="$T_W/new.sh"
mt_agent_install > "$T_W/out" 2>&1; rc=$?
check "агент: установлен"                              '[ $rc = 0 ] && grep -q "enable --now multitest-agent" "$T_W/systemctl"'
check "агент: своя копия и команда multitest"          'same "$MT_AGENT_BIN" "$T_W/new.sh" && same "$MT_CLI_BIN" "$T_W/new.sh" && [ -x "$MT_AGENT_BIN" ]'
check "unit: копия службы, stdin=null, потолок журнала" 'unit_ok'
check "unit: SHELL и рабочий каталог"                  'grep -q "^Environment=SHELL=/bin/bash HOME=$MT_AGENT_DIR/work " "$MT_AGENT_UNIT" && grep -qx "WorkingDirectory=$MT_AGENT_DIR/work" "$MT_AGENT_UNIT" && grep -qx "ProtectHome=yes" "$MT_AGENT_UNIT" && grep -qx "PrivateTmp=yes" "$MT_AGENT_UNIT" && grep -qx "TasksMax=1024" "$MT_AGENT_UNIT" && ! grep -q "^MemoryMax=" "$MT_AGENT_UNIT"'
u_ct=$(MT_CONTAINER=1 mt_agent_unit)
check "unit: контейнер пропускает mount-ns"            'printf "%s\n" "$u_ct" | grep -qx "TasksMax=1024" && ! printf "%s\n" "$u_ct" | grep -qE "^(ProtectHome|PrivateTmp|ProtectKernelLogs|ProtectControlGroups|RestrictNamespaces|MemoryMax)="'
fresh; MT_SELF="$T_W/old.sh"
mt_agent_install > "$T_W/out" 2>&1; rc=$?
check "агент из 2.0 — отказ, ничего не записано"       '[ $rc != 0 ] && [ ! -e "$MT_AGENT_UNIT" ] && [ ! -e "$MT_AGENT_BIN" ] && [ ! -e "$T_W/systemctl" ]'
# «Обновить агент» при работающей службе: новая копия и перезапуск, без enable --now
fresh; MT_SELF="$T_W/new.sh"; mt_agent_install >/dev/null 2>&1; rm -f "$T_W/systemctl"
T_ACTIVE=1 mt_agent_install > "$T_W/out" 2>&1; rc=$?
check "обновить агент: перезапуск без enable --now"    '[ $rc = 0 ] && grep -q "try-restart multitest-agent" "$T_W/systemctl" && ! grep -q -- "--now" "$T_W/systemctl"'

# 3. Инцидент: агент стоит, /usr/local/bin переписали версией 2.0 — служба не задета
fresh; MT_SELF="$T_W/new.sh"; mt_agent_install >/dev/null 2>&1
cp "$T_W/old.sh" "$MT_CLI_BIN"
exe=$(sed -n 's/^ExecStart=\(.*\) --agent$/\1/p' "$MT_AGENT_UNIT")
n=$(MT_STATE_DIR="$T_W/nostate" timeout 5 bash "$exe" --agent </dev/null 2>&1 | wc -c); rc=${PIPESTATUS[0]}
check "старый /usr/local/bin: служба — своя копия"      '[ "$exe" = "$MT_AGENT_BIN" ] && same "$exe" "$T_W/new.sh"'
check "служба после этого: выход 78, не меню"           '[ "$n" -lt 2000 ]'

# 4. --install: только сборка с агентом; есть служба — обновляет и её
fresh; MT_SELF="$T_W/new.sh"
mt_install > "$T_W/out" 2>&1; rc=$?
check "--install: файл → /usr/local/bin"               '[ $rc = 0 ] && same "$MT_CLI_BIN" "$T_W/new.sh" && [ ! -e "$MT_AGENT_UNIT" ] && [ ! -e "$T_W/systemctl" ]'
fresh; MT_SELF="$T_W/old.sh"
mt_install > "$T_W/out" 2>&1; rc=$?
check "--install 2.0 — отказ"                          '[ $rc != 0 ] && [ ! -e "$MT_CLI_BIN" ]'
fresh; MT_SELF="$T_W/new.sh"; mt_agent_install >/dev/null 2>&1
echo "# правка" >> "$T_W/new.sh"; rm -f "$T_W/systemctl"
mt_install > "$T_W/out" 2>&1; rc=$?
check "--install при службе: обе копии свежие"          '[ $rc = 0 ] && same "$MT_CLI_BIN" "$T_W/new.sh" && same "$MT_AGENT_BIN" "$T_W/new.sh" && unit_ok'
check "--install при службе: перезапуск, раз простаивает" 'grep -q "daemon-reload" "$T_W/systemctl" && grep -q "try-restart multitest-agent" "$T_W/systemctl"'
fresh; MT_SELF="$T_W/old.sh"; printf '[Service]\nExecStart=%s --agent\n' "$MT_AGENT_BIN" > "$MT_AGENT_UNIT"
mkdir -p "${MT_AGENT_BIN%/*}"; cp "$T_W/new.sh" "$MT_AGENT_BIN"
mt_install > "$T_W/out" 2>&1; rc=$?
check "--install 2.0 при службе: отказ, служба цела"   '[ $rc != 0 ] && [ ! -e "$MT_CLI_BIN" ] && same "$MT_AGENT_BIN" "$T_W/new.sh" && grep -q "multitest-agent" "$T_W/out"'
# запущен через bash <(curl …) — файла нет, качаем; пришла 2.0 — отказ
fresh; MT_SELF="/dev/fd/63"; t_respond 200 "$(cat "$T_W/old.sh")"
mt_install > "$T_W/out" 2>&1; rc=$?
check "--install из pipe: скачанная 2.0 — отказ"        '[ $rc != 0 ] && [ ! -e "$MT_CLI_BIN" ] && [ "$(t_calls)" = 1 ]'

# [MA-4] multitest --install из уже установленного $MT_CLI_BIN качает свежий REPO_URL (+ .sig)
if command -v openssl >/dev/null 2>&1; then
    openssl ecparam -name prime256v1 -genkey -noout -out "$T_W/inst.key" 2>/dev/null
    IPUB=$(openssl ec -in "$T_W/inst.key" -pubout -outform DER 2>/dev/null | openssl base64 -A)
    cp "$T_W/new.sh" "$T_W/fresh_upd.sh"
    echo "# installed-from-repo" >> "$T_W/fresh_upd.sh"
    ISIG="r1 $(openssl dgst -sha256 -sign "$T_W/inst.key" "$T_W/fresh_upd.sh" | openssl base64 -A)"

    fresh; MT_SELF="$T_W/new.sh"; mt_agent_install >/dev/null 2>&1
    rm -rf "$T_W/curl" "$T_W/systemctl"; mkdir -p "$T_W/curl"
    cp "$T_W/fresh_upd.sh" "$T_W/curl/resp.1.body"; printf '200' > "$T_W/curl/resp.1.code"
    t_respond 200 "$ISIG"
    MT_SELF="$MT_CLI_BIN" MT_UPDATE_KEYS="r1 $IPUB" mt_install > "$T_W/out" 2>&1; rc=$?
    check "--install из CLI: скачан REPO_URL + .sig"       '[ $rc = 0 ] && grep -q "installed-from-repo" "$MT_CLI_BIN" && grep -q "installed-from-repo" "$MT_AGENT_BIN" && grep -qxF "$REPO_URL" "$T_W/curl/argv.1" && grep -qxF "${REPO_URL}.sig" "$T_W/curl/argv.2"'

    # Поддельный скрипт с битой подписью при MT_SELF=$MT_CLI_BIN отклоняется до mt_agent_ok
    rm -rf "$T_W/curl"; mkdir -p "$T_W/curl"
    printf '#!/bin/bash\ntouch %s/pwn_inst\necho agent-ok\n' "$T_W" > "$T_W/evil_inst.sh"
    cp "$T_W/evil_inst.sh" "$T_W/curl/resp.1.body"; printf '200' > "$T_W/curl/resp.1.code"
    t_respond 200 "$ISIG"
    MT_SELF="$MT_CLI_BIN" MT_UPDATE_KEYS="r1 $IPUB" mt_install > "$T_W/out" 2>&1; rc=$?
    check "--install из CLI: битая подпись отклонена"      '[ $rc != 0 ] && [ ! -e "$T_W/pwn_inst" ] && grep -q "installed-from-repo" "$MT_CLI_BIN"'
fi

# 5. Старый unit (ExecStart=/usr/local/bin/multitest) — агент сам переезжает в свою копию
fresh; cp "$T_W/new.sh" "$MT_CLI_BIN"; MT_SELF="$MT_CLI_BIN"
printf '[Service]\nExecStart=%s --agent\nStandardInput=null\n' "$MT_CLI_BIN" > "$MT_AGENT_UNIT"
pair() { MT_SRV_ID=AbCdEf123456; MT_SRV_TOKEN="mtk_$(printf 'f%.0s' {1..64})"; MT_API=https://bot.test; MT_BOT=test_bot; mt_conf_save; }
pair; t_respond 200 "ok"; MT_AGENT_POLLS=0
( mt_agent_main ) > "$T_W/out" 2>&1
check "старый unit: копия службы создана"              'same "$MT_AGENT_BIN" "$T_W/new.sh" && unit_ok'
check "старый unit: агент ушёл в свою копию"           'grep -qx "REEXEC $MT_AGENT_BIN" "$T_W/calls" && grep -q "daemon-reload" "$T_W/systemctl"'

# 6. Обычное обновление: новая версия в /usr/local/bin при запуске меню догоняет службу
fresh; MT_SELF="$T_W/new.sh"; mt_agent_install >/dev/null 2>&1; rm -f "$T_W/systemctl"
mt_agent_sync
check "та же версия — службу не трогаем"               '[ ! -e "$T_W/systemctl" ]'
echo "# ещё правка" >> "$T_W/new.sh"; cp "$T_W/new.sh" "$MT_CLI_BIN"; MT_SELF="$MT_CLI_BIN"
mt_agent_sync
check "новая версия — служба обновлена"                'same "$MT_AGENT_BIN" "$T_W/new.sh" && grep -q "try-restart multitest-agent" "$T_W/systemctl"'
cp "$T_W/old.sh" "$MT_CLI_BIN"; rm -f "$T_W/systemctl"
mt_agent_sync
check "2.0 в /usr/local/bin — служба не тронута"       'same "$MT_AGENT_BIN" "$T_W/new.sh" && [ ! -e "$T_W/systemctl" ]'

# [MA-3] mt_ver_lt и запрет отката самообновлённого агента более старым CLI
check "mt_ver_lt: 3.3 < 3.4 и 3.9 < 3.10"             'mt_ver_lt 3.3 3.4 && mt_ver_lt 3.9 3.10 && mt_ver_lt 3.3 3.3.1'
check "mt_ver_lt: !(3.10 < 3.9) и !(3.3 < 3.3)"       '! mt_ver_lt 3.10 3.9 && ! mt_ver_lt 3.3 3.3 && ! mt_ver_lt 3.4 3.3'

fresh; MT_SELF="$T_W/new.sh"; mt_agent_install >/dev/null 2>&1
sed 's/^SCRIPT_VERSION="3\.5"/SCRIPT_VERSION="3.6"/' "$T_W/new.sh" > "$T_W/v36.sh"
cp "$T_W/v36.sh" "$MT_AGENT_BIN"; MT_SELF="$MT_CLI_BIN"; rm -f "$T_W/systemctl"
mt_agent_sync
check "sync не откатывает 3.6 на 3.5"                  'same "$MT_AGENT_BIN" "$T_W/v36.sh" && [ ! -e "$T_W/systemctl" ]'

# Та же версия, но копия агента новее по mtime и unit не менялся — тоже без отката
fresh; MT_SELF="$T_W/new.sh"; mt_agent_install >/dev/null 2>&1
cp "$T_W/new.sh" "$T_W/newer_same.sh"; echo "# self-updated-patch" >> "$T_W/newer_same.sh"
cp "$T_W/newer_same.sh" "$MT_AGENT_BIN"
touch -t 202501010000 "$MT_CLI_BIN"
touch -t 202601010000 "$MT_AGENT_BIN"
MT_SELF="$MT_CLI_BIN"; rm -f "$T_W/systemctl"
mt_agent_sync
check "sync не откатывает более свежий mtime той же версии" 'same "$MT_AGENT_BIN" "$T_W/newer_same.sh" && [ ! -e "$T_W/systemctl" ]'
t_finish
