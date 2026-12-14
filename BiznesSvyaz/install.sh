#!/bin/sh
set -eu

CRONTAB=/etc/crontabs/root
CRON_TIME='4 0 * * 1'
INIT_DIR=/etc/init.d
IPSET_DIR=/opt/zapret2/ipset
BASE_URL=https://raw.githubusercontent.com/medvedicos/getconfig2/refs/heads/main
PROVIDER=BiznesSvyaz

download() {
    curl -fsSL --connect-timeout 5 --max-time 15 --retry 2 --retry-max-time 30 \
        --output "$2" "$1"
}

seed_auto_hosts() (
    dest="$IPSET_DIR/zapret-hosts-auto.txt"
    if [ -e "$dest" ] || [ -L "$dest" ]; then
        return 0
    fi

    tmp=$(mktemp "$IPSET_DIR/.hosts-auto.XXXXXX") || return 1
    trap 'rm -f "$tmp"' 0
    trap 'exit 1' HUP INT TERM
    download "$BASE_URL/zapret-hosts-auto.txt" "$tmp" &&
        LC_ALL=C awk '
            /^[[:space:]]*($|#)/ { next }
            /^[[:space:]]*[[:alnum:]_.^:*-]+(\/[0-9]+)?[[:space:]]*$/ { found=1; next }
            { invalid=1 }
            END { exit (!found || invalid) }
        ' "$tmp" &&
        chmod 644 "$tmp" || return 1

    # Publish atomically without overwriting a list created during download.
    if ! ln "$tmp" "$dest"; then
        [ -f "$dest" ] || return 1
    fi
)

ensure_cron() {
    service="$INIT_DIR/$1"
    if [ -f "$CRONTAB" ] && awk -v service="$service" '
        NF >= 2 && $0 !~ /^[[:space:]]*#/ && $(NF-1)==service && $NF=="restart" { found=1 }
        END { exit !found }
    ' "$CRONTAB"; then
        return 0
    fi
    printf '%s  %s restart\n' "$CRON_TIME" "$service" >> "$CRONTAB"
}

mkdir -p "$IPSET_DIR"
stage=$(mktemp -d "$INIT_DIR/.getconfig-install.XXXXXX")
trap 'rm -rf "$stage"' 0
trap 'exit 1' HUP INT TERM

download "$BASE_URL/$PROVIDER/getconfig" "$stage/getconfig"
download "$BASE_URL/getexclude" "$stage/getexclude"
for service in getconfig getexclude; do
    test -s "$stage/$service"
    IFS= read -r first < "$stage/$service"
    test "$first" = '#!/bin/sh /etc/rc.common'
    /bin/sh -n "$stage/$service"
    chmod 755 "$stage/$service"
done

if ! seed_auto_hosts; then
    printf '%s\n' 'getconfig: could not initialize zapret2 autohostlist' >&2
    exit 1
fi

# Install the exclusion list before starting the provider updater.
mv -f "$stage/getexclude" "$INIT_DIR/getexclude"
"$INIT_DIR/getexclude" start
mv -f "$stage/getconfig" "$INIT_DIR/getconfig"
"$INIT_DIR/getconfig" start

for service in getconfig getexclude; do
    "$INIT_DIR/$service" enable
    ensure_cron "$service"
done
printf '%s\n' 'getconfig: installation complete'
