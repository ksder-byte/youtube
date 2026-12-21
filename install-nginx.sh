#!/usr/bin/env bash
# Ubuntu / Debian with systemd. Usage: sudo bash install-nginx.sh [domain | --nginx-only]
set -Eeuo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/snap/bin
umask 022
die() { printf 'Ошибка — %s\n' "$*" >&2; exit 1; }
notice() { printf '\n== %s ==\n' "$*"; }
valid_domain() {
    local d=$1 part
    local -a labels
    [[ ${#d} -le 253 && $d == *.* && $d != .* && $d != *. && $d != *..* && $d =~ ^[a-z0-9.-]+$ && ! $d =~ ^[0-9.]+$ ]] || return 1
    IFS=. read -r -a labels <<< "$d"
    for part in "${labels[@]}"; do
        [[ ${#part} -le 63 && $part != -* && $part != *- ]] || return 1
    done
}
socket=/run/remna-site/nginx.sock
config=/etc/nginx/conf.d/remna-site.conf
dir=/var/www/remna-site
marker='# Managed by install-nginx.sh'
render_http() {
    cat <<EOF
server {
    listen 80;
    $ipv6
    server_name $domain;
    location ^~ /.well-known/acme-challenge/ { root $dir/acme; }
    location / { return 301 https://$domain\$request_uri; }
}
EOF
}
render_site() {
    local spec='ssl' h2=''
    if dpkg --compare-versions "$version" ge 1.25.1; then
        h2='http2 on;'
    else
        spec='ssl http2'
    fi
    cat <<EOF
server {
    listen unix:$socket $spec;
    $h2
    server_name $domain;
    ssl_certificate $cert;
    ssl_certificate_key $key;
    ssl_protocols TLSv1.2 TLSv1.3;
    root $dir/public;
    index index.html;
    location / { try_files \$uri \$uri/ =404; }
}
EOF
}
create_page() {
    cat <<'PAGE'
<!doctype html>
<html lang="ru"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Время в городах мира</title>
<style>
*{box-sizing:border-box}body{margin:0;background:#f6f5ee;color:#192f31;font:16px/1.5 system-ui,sans-serif}
main{width:min(90%,720px);margin:9vh auto}h1{font-size:clamp(2rem,6vw,3.8rem);letter-spacing:-.05em;line-height:1.04}
p{color:#496768}section{display:flex;justify-content:space-between;align-items:center;border-top:1px solid #c0cfc6;padding:1rem 0;gap:12px}
time{font-size:clamp(1.6rem,6vw,2.6rem);font-variant-numeric:tabular-nums;letter-spacing:-.05em}small{display:block;color:#496768}b{font-size:1.1rem}
</style><main><h1>Время в городах мира</h1><p>Местное время и дата по часам вашего устройства</p>
<div id="cities"></div><noscript>Включите JavaScript для отображения часов.</noscript></main>
<script>
const cities=[['У вас',undefined],['Лондон','Europe/London'],['Москва','Europe/Moscow'],['Дубай','Asia/Dubai'],['Токио','Asia/Tokyo'],['Нью-Йорк','America/New_York']];
const clocks=cities.map(([city,timeZone])=>{
 const row=document.createElement('section');
 row.innerHTML='<div><b></b><small></small></div><time></time>';
 row.querySelector('b').textContent=city;document.querySelector('#cities').append(row);
 const d=new Intl.DateTimeFormat('ru',{timeZone,day:'numeric',month:'long',weekday:'short'});
 const t=new Intl.DateTimeFormat('ru',{timeZone,hour:'2-digit',minute:'2-digit',second:'2-digit'});
 return now=>{row.querySelector('small').textContent=d.format(now);row.querySelector('time').textContent=t.format(now)};
});function tick(){const now=new Date();clocks.forEach(show=>show(now))}tick();setInterval(tick,1000);
</script></html>
PAGE
}
main() {
    (( EUID == 0 )) || die 'Запустите через sudo bash install-nginx.sh'
    [[ -f /etc/debian_version && -d /run/systemd/system ]] || die 'Требуется Ubuntu или Debian с systemd.'
    (( $# <= 1 )) || die 'Укажите один домен или --nginx-only.'
    domain=${1:-}
    if [[ -z $domain && -t 0 ]]; then
        read -r -p 'Домен для REALITY (Enter — установить только Nginx): ' domain
    fi
    domain=${domain,,}
    if [[ $domain == --nginx-only || -z $domain ]]; then domain=''
    else
        valid_domain "$domain" || die 'Нужен домен без https://, порта и пути. Для IDN используйте Punycode.'
    fi
    exec 9>/run/install-nginx-remna.lock
    flock -n 9 || die 'Установщик уже запущен.'
    if command -v nginx >/dev/null; then
        nginx -t || die 'Сначала исправьте действующий конфиг Nginx.'
    elif command -v ss >/dev/null && [[ -n $(ss -H -ltn 'sport = :80') ]]; then
        die 'TCP 80 уже занят. Работающий сервис не остановлен.'
    fi
    notice 'Установка и запуск Nginx'
    local -a needed=()
    command -v nginx >/dev/null || needed+=(nginx)
    if [[ -n $domain ]]; then
        command -v curl >/dev/null || needed+=(curl)
        command -v ss >/dev/null || needed+=(iproute2)
        [[ -s /etc/ssl/certs/ca-certificates.crt ]] || needed+=(ca-certificates)
    fi
    if (( ${#needed[@]} )); then
        apt-get update
        DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "${needed[@]}"
    fi
    nginx -t
    systemctl enable --now nginx
    systemctl is-active --quiet nginx || die 'Проверьте journalctl -u nginx -n 50'
    nginx -v
    if [[ -z $domain ]]; then notice 'Nginx работает. Режим без настройки REALITY.'; return 0; fi

    [[ -d /etc/nginx/conf.d ]] || die 'Не найден стандартный каталог /etc/nginx/conf.d.'
    version=$(nginx -v 2>&1 | sed -n 's|.*nginx/\([0-9.]*\).*|\1|p')
    [[ -n $version ]] || die 'Не удалось определить версию Nginx.'
    cert="/etc/letsencrypt/live/$domain/fullchain.pem"
    key="/etc/letsencrypt/live/$domain/privkey.pem"
    [[ ! -L $config && ! -L /run/remna-site && ! -L $dir ]] || die 'Обнаружена символическая ссылка в служебных путях.'
    state=$(mktemp -d /run/remna-nginx.XXXXXXXX)
    changed=0
    trap cleanup EXIT
    nginx -T > "$state/nginx.txt"
    grep -Eq '^[[:space:]]*include[[:space:]]+/etc/nginx/conf\.d/\*\.conf[[:space:]]*;' "$state/nginx.txt" || die 'Проверьте подключение /etc/nginx/conf.d/*.conf в nginx.conf.'
    if [[ -e $config ]]; then
        [[ $(head -n 1 "$config") == "$marker $domain" ]] || die "Файл $config уже используется. Он сохранён."
        cp -p "$config" "$state/previous"
    elif grep -Fq "unix:$socket" "$state/nginx.txt" || [[ -e $socket || -L $socket ]]; then
        die "Сокет $socket уже используется. Существующий сайт оставлен без изменений."
    fi
    ipv6=''
    if [[ -r /proc/sys/net/ipv6/conf/all/disable_ipv6 ]]; then
        if [[ $(cat /proc/sys/net/ipv6/conf/all/disable_ipv6) == 0 ]]; then ipv6='listen [::]:80;'; fi
    fi
    own_http=0
    if [[ -f $state/previous ]] && grep -q 'listen 80;' "$state/previous"; then own_http=1; fi
    if [[ ! -s $cert || ! -s $key ]]; then
        if (( ! own_http )) && awk -v d="$domain" '$1=="server_name" {for(i=2;i<=NF;i++){sub(/;$/,"",$i);if(tolower($i)==d) found=1}} END{exit !found}' "$state/nginx.txt"; then
            die "Домен уже есть в Nginx. Для него нужен существующий сертификат $cert и privkey.pem. Действующий сайт сохранён."
        fi
        [[ -t 0 ]] || die 'Для получения сертификата запустите скрипт в интерактивном терминале.'
        printf 'Сертификат не найден. Для выпуска нужен доступ к %s по TCP 80 из интернета.\n' "$domain"
        read -r -p 'Запросить публичный сертификат Let’s Encrypt через Certbot? [y/N] ' ans
        [[ $ans =~ ^([Yy]|[Дд]|[Дд][Аа])$ ]] || die 'Выпуск пропущен. Nginx установлен.'
        if ! command -v certbot >/dev/null; then
            apt-get update
            DEBIAN_FRONTEND=noninteractive apt-get install -y certbot
        fi
        install -d -m 0755 "$dir/acme/.well-known/acme-challenge"
        own_http=1
        { echo "$marker $domain"; render_http; } > "$state/new"
        apply_config
        certbot certonly --webroot -w "$dir/acme" -d "$domain" --cert-name "$domain" --keep-until-expiring
    fi
    [[ -s $cert && -s $key ]] || die 'Не найдены оба файла сертификата.'
    local tmpfile=/etc/tmpfiles.d/remna-site.conf
    if [[ ! -e $tmpfile && ! -L $tmpfile ]]; then
        printf '%s\n' 'd /run/remna-site 0700 root root -' > "$tmpfile"
    else
        grep -Eq '^d[[:space:]]+/run/remna-site[[:space:]]' "$tmpfile" || die "Проверьте существующий файл $tmpfile"
    fi
    systemd-tmpfiles --create "$tmpfile"
    [[ -d /run/remna-site ]] || die 'Не удалось создать каталог сокета.'
    [[ ! -L $dir/public ]] || die 'Каталог сайта не должен быть символической ссылкой.'
    install -d -m 0755 "$dir/public"
    if [[ ! -e $dir/public/index.html && ! -L $dir/public/index.html ]]; then
        create_page > "$dir/public/index.html"
    fi
    { echo "$marker $domain"; if (( own_http )); then render_http; fi; render_site; } > "$state/new"
    apply_config
    local result='' attempt
    for attempt in {1..10}; do
        if [[ -S $socket ]] && result=$(curl --noproxy '*' --unix-socket "$socket" --max-time 3 -sS -o /dev/null -w '%{http_code}' "https://$domain/" 2>"$state/curl.log") && [[ $result == 200 ]]; then break; fi
        sleep 1
    done
    [[ -S $socket && $result == 200 ]] || { if [[ -f $state/curl.log ]]; then cat "$state/curl.log" >&2; fi; die 'Проверка HTTPS через сокет не прошла.'; }
    [[ $(stat -c '%a' "$socket") == 666 ]] || die 'Режим сокета отличается от 0666.'
    changed=0
    if (( own_http )); then
        local hook=/etc/letsencrypt/renewal-hooks/deploy/95-remna-site
        install -d -m 0755 /etc/letsencrypt/renewal-hooks/deploy
        if [[ ! -e $hook && ! -L $hook ]]; then
            printf '%s\n' '#!/bin/sh' 'nginx -t && systemctl reload nginx' > "$hook"
            chmod 0755 "$hook"
        fi
        if systemctl cat certbot.timer >/dev/null 2>&1; then systemctl enable --now certbot.timer; fi
    fi
    notice 'Сайт отвечает по HTTPS через Unix-сокет'
    stat -c '%a %F %n' "$socket"
    printf 'HTTP %s. Файлы сайта в %s/public\n' "$result" "$dir"
    printf 'Remnawave Node в Docker нужен том /run/remna-site:/run/remna-site:ro и доступ к каталогу.\n'
    printf 'REALITY target = %s, xver = 0. Настройки Docker и Xray не изменялись.\n' "$socket"
    if [[ -n $(ss -H -ltn 'sport = :443') ]]; then
        printf 'TCP 443 уже прослушивается. Если это не Xray, проверьте перед переключением.\n'
        ss -ltnp 'sport = :443'
    else
        printf 'TCP 443 свободен. Сайт станет доступен извне после запуска входящего подключения REALITY.\n'
    fi
}
apply_config() {
    local stage
    stage=$(mktemp /etc/nginx/conf.d/.remna.XXXXXXXX)
    install -m 0644 "$state/new" "$stage"
    changed=1
    mv -fT "$stage" "$config"
    nginx -t
    systemctl reload nginx
}
cleanup() {
    local rc=$?
    trap - EXIT
    set +e
    if (( changed )); then
        printf 'Восстанавливаю предыдущую конфигурацию сайта Nginx.\n' >&2
        if [[ -f $state/previous ]]; then
            cp -p "$state/previous" "$config"
        else
            rm -f -- "$config"
        fi
        nginx -t && systemctl reload nginx
    fi
    rm -f -- "$state/previous" "$state/nginx.txt" "$state/new" "$state/curl.log"
    rmdir "$state"
    exit "$rc"
}
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then main "$@"; fi
