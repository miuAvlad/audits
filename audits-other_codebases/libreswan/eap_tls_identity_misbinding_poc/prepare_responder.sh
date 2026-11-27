#!/usr/bin/env bash
# Configure a disposable Libreswan responder for the EAP-TLS PoC.

set -euo pipefail
PATH=/usr/sbin:/usr/bin:/sbin:/bin

if [[ ${EUID} -ne 0 ]]; then
	echo "run as root: sudo $0" >&2
	exit 2
fi

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
config=${script_dir}/responder.conf
nss_path=/var/lib/ipsec/nss
nss_db=sql:${nss_path}
backup=/etc/ipsec.conf.eap-misbinding-backup

for command in certutil install ipsec pk12util systemctl; do
	if ! command -v "${command}" >/dev/null 2>&1; then
		echo "missing responder command: ${command}" >&2
		exit 2
	fi
done

for file in \
	"${config}" \
	"${script_dir}/eap-poc-low-ca.crt" \
	"${script_dir}/eap-poc-low-server.p12" \
	"${script_dir}/eap-poc-admin-ca.crt" \
	"${script_dir}/eap-poc-admin-server.p12"; do
	if [[ ! -r ${file} ]]; then
		echo "missing responder fixture: ${file}" >&2
		exit 2
	fi
done

if [[ ! -f ${nss_path}/cert9.db ]]; then
	ipsec initnss
fi

ipsec stop || true

for nickname in eap-poc-low-server eap-poc-admin-server; do
	if certutil -L -d "${nss_db}" -n "${nickname}" >/dev/null 2>&1; then
		certutil -F -d "${nss_db}" -n "${nickname}"
	fi
done
for nickname in eap-poc-low-ca eap-poc-admin-ca; do
	if certutil -L -d "${nss_db}" -n "${nickname}" >/dev/null 2>&1; then
		certutil -D -d "${nss_db}" -n "${nickname}"
	fi
done

certutil -A -d "${nss_db}" -n eap-poc-low-ca -t "CT,," -a \
	-i "${script_dir}/eap-poc-low-ca.crt"
certutil -A -d "${nss_db}" -n eap-poc-admin-ca -t "CT,," -a \
	-i "${script_dir}/eap-poc-admin-ca.crt"
pk12util -i "${script_dir}/eap-poc-low-server.p12" \
	-d "${nss_db}" -K "" -W ""
pk12util -i "${script_dir}/eap-poc-admin-server.p12" \
	-d "${nss_db}" -K "" -W ""

for nickname in \
	eap-poc-low-ca \
	eap-poc-low-server \
	eap-poc-admin-ca \
	eap-poc-admin-server; do
	certutil -L -d "${nss_db}" -n "${nickname}" >/dev/null
done

if [[ ! -e ${backup} ]]; then
	cp -a /etc/ipsec.conf "${backup}"
fi
ipsec addconn --checkconfig --config "${config}"
install -m 600 "${config}" /etc/ipsec.conf
systemctl restart ipsec

echo "Responder ready"
echo "  low policy:   IDi=low-client.eap.test, TS=198.51.100.0/24"
echo "  admin policy: IDi=admin.eap.test, TS=203.0.113.0/24"
echo "  log: /tmp/pluto-eap-identity-misbinding.log"

