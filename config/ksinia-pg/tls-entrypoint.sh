#!/bin/bash
# Entrypoint of ksinia-pg: gives PostgreSQL its own copy of the site certificate, keeps the copy
# current, and then hands over to the image's entrypoint.
#
# le-dns-updater keeps the certificates readable by root only and replaces them every few days
# (short-lived profile). PostgreSQL refuses a key it does not own and reads the files only at
# start and on reload, so they are copied here for the postgres user, and a change is followed by
# a reload.
set -euo pipefail

src=/certs
dst=/etc/ssl/postgresql
name=${TLS_CERT_NAME:?name of the certificate files in $src, without extension}

# copies both files when either differs from the copy: 0 copied, 1 nothing to do, 2 failed
sync_tls() {
	if cmp -s "$src/$name.crt" "$dst/server.crt" && cmp -s "$src/$name.key" "$dst/server.key"; then
		return 1
	fi
	install -o postgres -g postgres -m 0644 "$src/$name.crt" "$dst/server.crt.new" &&
		install -o postgres -g postgres -m 0600 "$src/$name.key" "$dst/server.key.new" &&
		mv -f "$dst/server.crt.new" "$dst/server.crt" &&
		mv -f "$dst/server.key.new" "$dst/server.key" ||
		return 2
}

install -d -o postgres -g postgres -m 0700 "$dst"
# a restarted container already has a current copy, which is fine; a failed copy is not
sync_tls || [ $? -eq 1 ]

# A renewal caught between its two file writes gives a pair that does not match: PostgreSQL then
# keeps the certificate it has, and the next round copies the complete pair. While the database
# is still being initialised, process 1 is not the server yet and gets no signal; the server
# reads the files when it starts.
while sleep "${TLS_SYNC_INTERVAL:-600}"; do
	if sync_tls && [ "$(cat /proc/1/comm)" = postgres ]; then
		echo "tls-entrypoint: certificate $name changed, reloading PostgreSQL"
		kill -HUP 1
	fi
done &

exec docker-entrypoint.sh "$@"
