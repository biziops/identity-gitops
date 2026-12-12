#!/bin/bash
# Customer operator installs the reviewed executor once. Never run this from the feed.
set -euo pipefail
cd "$(dirname "$0")"
root=/etc/biziops-preferences
test ! -e "$root"
install -d -m700 "$root" /var/lib/biziops-preferences
install -m700 hotcheck "$root/hotcheck"
install -m600 preferences.arazzo.yaml openapi.yaml Preferences.lean "$root/"
install -m600 subscriber.py evidence.py hot.py native_fixture.py release.py my_preferences.sql grant.json signers installation.json "$root/"
install -m600 "$1" "$root/profile.json"
useradd --system --home-dir /var/cache/biziops-feed --shell /usr/sbin/nologin biziops-feed
install -d -m700 -o biziops-feed /var/cache/biziops-feed
runuser -u biziops-feed -- git init --bare -q /var/cache/biziops-feed
runuser -u postgres -- psql -X -v ON_ERROR_STOP=1 -d re8ch_identity <bootstrap.sql
install -m644 biziops-preferences.{service,timer} /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now biziops-preferences.timer
