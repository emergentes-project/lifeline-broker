#!/usr/bin/env bash
# Upgrade the original Lifeline VM without changing its named journal volume.
set -euo pipefail
[[ $(id -u) == 0 ]] || { echo 'Run with sudo.' >&2; exit 1; }
home=/opt/lifeline/broker
fqdn=lifeline-broker-bf52ef8b.canadacentral.cloudapp.azure.com
cd "$home"
test -f docker-compose.yml
test -f config/broker.xml
test -f "/etc/letsencrypt/live/$fqdn/fullchain.pem"
volume=$(docker inspect lifeline-broker --format '{{range .Mounts}}{{if eq .Destination "/var/lib/artemis-instance"}}{{.Name}}{{end}}{{end}}')
[[ "$volume" == broker_artemis-data ]] || { echo 'Unexpected journal volume; refusing upgrade.' >&2; exit 1; }
live=$(docker volume inspect "$volume" --format '{{.Mountpoint}}')
test -f "$live/etc/broker.xml"
uid=$(docker exec lifeline-broker id -u)
gid=$(docker exec lifeline-broker id -g)
backup="$home/backups/$(date -u +%Y%m%dT%H%M%SZ)"
install -d -m 700 "$backup"
cp -p docker-compose.yml "$backup/docker-compose.yml"
cp -p config/broker.xml "$backup/override.xml"
cp -p "$live/etc/broker.xml" "$backup/live.xml"
chmod 600 "$backup"/*
python3 - <<'PY'
from pathlib import Path
import secrets
p = Path('.env')
content = p.read_text()
keys = {line.split('=', 1)[0] for line in content.splitlines() if '=' in line}
if 'BROKER_KEYSTORE_PASSWORD' not in keys:
    content += '\nBROKER_KEYSTORE_PASSWORD=' + secrets.token_hex(32) + '\n'
if 'BROKER_FQDN' not in keys:
    content += '\nBROKER_FQDN=lifeline-broker-bf52ef8b.canadacentral.cloudapp.azure.com\n'
p.write_text(content)
p.chmod(0o600)
PY
BROKER_HOME="$home" bash ./export-certificate.sh
# Configure a copy first; etc-override alone does not replace an initialized instance.
cp "$live/etc/broker.xml" config/broker.xml.next
python3 ./configure-broker.py --xml config/broker.xml.next --env .env
python3 - <<'PY'
from pathlib import Path
p = Path('docker-compose.yml')
text = p.read_text()
if '61617:61617' not in text:
    assert '      - "61616:61616"' in text, 'Unexpected port layout'
    text = text.replace('      - "61616:61616"', '      - "61616:61616"\n      - "61617:61617"')
if './tls:/var/lib/artemis-instance/tls:ro' not in text:
    assert '      - ./config:/var/lib/artemis-instance/etc-override:ro' in text, 'Unexpected mounts'
    text = text.replace('      - ./config:/var/lib/artemis-instance/etc-override:ro',
        '      - ./config:/var/lib/artemis-instance/etc-override:ro\n      - ./tls:/var/lib/artemis-instance/tls:ro')
p.write_text(text)
PY
docker compose config --quiet
systemctl stop lifeline-worker
docker compose stop artemis
install -o "$uid" -g "$gid" -m 600 config/broker.xml.next "$live/etc/broker.xml"
install -o "$uid" -g "$gid" -m 600 config/broker.xml.next config/broker.xml
docker compose up -d artemis
install -d /etc/letsencrypt/renewal-hooks/deploy
cat > /etc/letsencrypt/renewal-hooks/deploy/lifeline-artemis.sh <<'HOOK'
#!/usr/bin/env bash
set -euo pipefail
BROKER_HOME=/opt/lifeline/broker /opt/lifeline/broker/export-certificate.sh
cd /opt/lifeline/broker
docker compose restart artemis
HOOK
chmod 700 /etc/letsencrypt/renewal-hooks/deploy/lifeline-artemis.sh
echo "TLS configured; journal volume preserved. Backup: $backup. Worker paused for API deployment."
