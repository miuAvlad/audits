#!/usr/bin/env bash
# Configure a disposable strongSwan initiator with only the low client key.

set -euo pipefail
PATH=/usr/sbin:/usr/bin:/sbin:/bin

if [[ ${EUID} -ne 0 ]]; then
	echo "run as root: sudo $0" >&2
	exit 2
fi

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
service=${STRONGSWAN_SERVICE:-strongswan}
config_dir=/etc/strongswan/swanctl
config=${config_dir}/swanctl.conf
backup=${config}.eap-misbinding-backup
hook_dir=/usr/local/libexec/eap-misbinding-poc
hook=${hook_dir}/libforce-eap-tls-cert.so
override_dir=/etc/systemd/system/${service}.service.d
override=${override_dir}/eap-misbinding.conf

for command in cc install ldconfig swanctl systemctl; do
	if ! command -v "${command}" >/dev/null 2>&1; then
		echo "missing initiator command: ${command}" >&2
		exit 2
	fi
done

for file in \
	"${script_dir}/initiator.swanctl.conf" \
	"${script_dir}/eap-poc-low-client.crt" \
	"${script_dir}/eap-poc-low-client.key" \
	"${script_dir}/eap-poc-low-ca.crt" \
	"${script_dir}/eap-poc-admin-ca.crt" \
	"${script_dir}/force_eap_tls_cert.c" \
	"${script_dir}/strongswan-eap-poc-override.conf"; do
	if [[ ! -r ${file} ]]; then
		echo "missing initiator fixture: ${file}" >&2
		exit 2
	fi
done

libtls_path=${LIBTLS_PATH:-}
if [[ -z ${libtls_path} ]]; then
	libtls_path=$(ldconfig -p | awk '/libtls\.so\.0/{print $NF; exit}')
fi
if [[ -z ${libtls_path} || ! -r ${libtls_path} ]]; then
	echo "could not locate libtls.so.0; set LIBTLS_PATH explicitly" >&2
	exit 1
fi

install -d -m 755 "${hook_dir}"
cc -shared -fPIC -O2 -Wall -Wextra \
	-DLIBTLS_PATH="\"${libtls_path}\"" \
	-o "${hook}" "${script_dir}/force_eap_tls_cert.c" -ldl
chmod 755 "${hook}"

if [[ ! -e ${backup} ]]; then
	cp -a "${config}" "${backup}"
fi
install -m 600 "${script_dir}/initiator.swanctl.conf" "${config}"

install -d -m 755 "${config_dir}/x509" "${config_dir}/x509ca"
install -d -m 700 "${config_dir}/ecdsa"
install -m 644 "${script_dir}/eap-poc-low-client.crt" \
	"${config_dir}/x509/eap-poc-low-client.crt"
install -m 600 "${script_dir}/eap-poc-low-client.key" \
	"${config_dir}/ecdsa/eap-poc-low-client.key"
install -m 644 "${script_dir}/eap-poc-low-ca.crt" \
	"${config_dir}/x509ca/eap-poc-low-ca.crt"
install -m 644 "${script_dir}/eap-poc-admin-ca.crt" \
	"${config_dir}/x509ca/eap-poc-admin-ca.crt"

install -d -m 755 "${override_dir}"
if [[ -e ${override} && ! -e ${override}.eap-misbinding-backup ]]; then
	cp -a "${override}" "${override}.eap-misbinding-backup"
fi
install -m 644 "${script_dir}/strongswan-eap-poc-override.conf" "${override}"

systemctl daemon-reload
systemctl restart "${service}"
swanctl --load-all --noprompt

if ! systemctl show "${service}" --property=Environment --value |
	grep -q 'libforce-eap-tls-cert.so'; then
	echo "LD_PRELOAD helper is not active in ${service}.service" >&2
	exit 1
fi

echo "Initiator ready with low-client.eap.test as its only client credential"
echo "Run: sudo ${script_dir}/run.sh both"

