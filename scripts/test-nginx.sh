#!/bin/sh
set -eu

image="${1:?Usage: test-nginx.sh IMAGE}"
container=$(docker run -d --rm -p 127.0.0.1::80 \
    --read-only \
    --tmpfs /var/cache/nginx --tmpfs /var/run --tmpfs /tmp \
    --cap-drop ALL --cap-add CHOWN --cap-add SETUID --cap-add SETGID \
    --cap-add NET_BIND_SERVICE \
    --security-opt no-new-privileges \
    "$image")
trap 'docker stop "$container" >/dev/null' EXIT
port=$(docker port "$container" 80/tcp | head -n 1)
base="http://$port"

docker exec "$container" nginx -t
curl -sS --retry 10 --retry-all-errors --retry-delay 1 --max-time 2 -o /dev/null "$base/healthz"
docker exec "$container" wget -q --spider http://127.0.0.1/healthz

failures=0

fetch() {
    curl -sS -D - -o /dev/null -H "Host: $1" -H 'X-Forwarded-Proto: https' "$base$2" | tr -d '\r'
}

# check HOST PATH STATUS LOCATION
check() {
    response=$(fetch "$1" "$2")
    status=$(printf '%s\n' "$response" | awk 'NR == 1 {print $2}')
    location=$(printf '%s\n' "$response" | awk 'tolower($1) == "location:" {print $2}')
    case "$location" in
        http://*)
            echo "FAIL $1$2: insecure Location $location" >&2
            failures=$((failures + 1))
            ;;
    esac
    if [ "$status" != "$3" ] || [ "$location" != "$4" ]; then
        echo "FAIL $1$2: status=$status location=$location (expected $3 '$4')" >&2
        failures=$((failures + 1))
    fi
}

# check_header HOST PATH HEADER VALUE
check_header() {
    value=$(fetch "$1" "$2" | awk -v h="$(echo "$3" | tr 'A-Z' 'a-z'):" \
        'tolower($1) == h {sub(/^[^:]*: */, ""); print; exit}')
    if [ "$value" != "$4" ]; then
        echo "FAIL $1$2: $3='$value' (expected '$4')" >&2
        failures=$((failures + 1))
    fi
}

# check_body HOST PATH TEXT
check_body() {
    if ! curl -sS -H "Host: $1" "$base$2" | grep -qF "$3"; then
        echo "FAIL $1$2: body does not contain '$3'" >&2
        failures=$((failures + 1))
    fi
}

h=adrianba.net

# Hostnames
check www.adrianba.net '/2020/?a=1&b=2' 301 'https://adrianba.net/2020/?a=1&b=2'
check www.adrianba.net /feed 301 'https://adrianba.net/feed'
check unknown.example.org / 404 ''
check localhost /healthz 200 ''
check $h / 200 ''

# Legacy feed URLs
check $h /feed 301 /feed.xml
check $h /FEED 301 /feed.xml
check $h /Atom.aspx 301 /feed.xml
check $h /rss.aspx 301 /feed.xml
check $h /RSS/RSS.aspx 301 /feed.xml
check $h /feed.xml 200 ''
check_header $h /feed.xml Content-Type application/atom+xml
check_header $h /feed.xml Cache-Control 'public, max-age=14400'

# default.aspx
check $h /software/default.aspx 301 /software/
check $h /default.aspx 301 /default/

# Pass-through exceptions
check $h /index.html 200 ''
check $h /privacy/index.html 200 ''
check $h /404.html 200 ''
check $h /2002/03/04.html 200 ''
check $h /software/download/IEPrint.htm 200 ''
check $h /software/download/ScriptSite.h.html 200 ''
check $h /archive/blog-missing.aspx 404 ''

# Archive pages
check $h /archive/2005/01/foo.aspx 301 /2005/01/foo/
check $h /archive/2005/01.aspx 301 /2005/01/

# /pages/ folder
check $h /pages/privacy 301 /privacy
check $h /pages/software/casetool.aspx 301 /software/casetool.aspx

# Extension stripping
check $h /about.html 301 /about/
check $h /software/casetool.htm 301 /software/casetool/
check $h /software/casetool.aspx 301 /software/casetool/
check $h '/privacy.html?x=1' 301 '/privacy/?x=1'

# Directory redirect is relative (live origin emitted http://)
check $h /privacy 301 /privacy/
check $h /privacy/ 200 ''

# Static files and headers
check $h /.well-known/microsoft-identity-association.json 200 ''
check_header $h /.well-known/microsoft-identity-association.json Content-Type application/json
check $h /robots.txt 200 ''
check $h /sitemap.xml 200 ''
check_header $h /robots.txt Cache-Control 'public, max-age=86400'
check_header $h /robots.txt X-Xss-Protection '1; mode=block'
check_header $h / Cache-Control 'public, max-age=14400'
check_header $h /index.html Cache-Control 'public, max-age=14400'
check_header $h /privacy/ Cache-Control 'public, max-age=86400'
check_header $h / Server nginx

# 404 page
check $h /does-not-exist 404 ''
check_body $h /does-not-exist 'Page not found :('

# Denied / excluded files
check $h /web.config 403 ''
check $h /nginx.conf 403 ''
check $h /.git/config 403 ''
check $h /.gitattributes 403 ''
if docker exec "$container" sh -c 'ls -A /usr/share/nginx/html' | grep -qxE '\.git|\.gitattributes|web\.config|nginx\.conf'; then
    echo 'FAIL: image contains .git, web.config or nginx.conf' >&2
    failures=$((failures + 1))
fi

if [ "$failures" -ne 0 ]; then
    echo "$failures nginx check(s) failed" >&2
    exit 1
fi
echo 'nginx checks passed'
