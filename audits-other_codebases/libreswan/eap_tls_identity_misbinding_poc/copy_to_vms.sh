#!/usr/bin/env bash
# Copy each side of the reproducer to explicitly supplied disposable VMs.
# Usage: ./copy_to_vms.sh user@responder user@initiator [remote-directory]

set -euo pipefail
PATH=/usr/sbin:/usr/bin:/sbin:/bin

if [[ $# -lt 2 || $# -gt 3 ]]; then
	echo "usage: $0 user@responder user@initiator [remote-directory]" >&2
	exit 2
fi

responder_target=$1
initiator_target=$2
remote_dir=${3:-/tmp/eap-tls-identity-misbinding}
script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
generated=${script_dir}/generated

if [[ ! ${remote_dir} =~ ^/tmp/[A-Za-z0-9._/-]+$ ]]; then
	echo "remote directory must be a simple absolute path below /tmp" >&2
	exit 2
fi

for command in scp ssh; do
	if ! command -v "${command}" >/dev/null 2>&1; then
		echo "missing host command: ${command}" >&2
		exit 2
	fi
done

for file in \
	responder.conf \
	initiator.swanctl.conf \
	eap-poc-low-ca.crt \
	eap-poc-low-server.p12 \
	eap-poc-low-client.crt \
	eap-poc-low-client.key \
	eap-poc-admin-ca.crt \
	eap-poc-admin-server.p12; do
	if [[ ! -r ${generated}/${file} ]]; then
		echo "missing ${generated}/${file}; run generate_lab.sh first" >&2
		exit 2
	fi
done

ssh -- "${responder_target}" "install -d -m 700 '${remote_dir}'"
ssh -- "${initiator_target}" "install -d -m 700 '${remote_dir}'"

scp -p -- \
	"${generated}/responder.conf" \
	"${generated}/eap-poc-low-ca.crt" \
	"${generated}/eap-poc-low-server.p12" \
	"${generated}/eap-poc-admin-ca.crt" \
	"${generated}/eap-poc-admin-server.p12" \
	"${script_dir}/prepare_responder.sh" \
	"${script_dir}/verify_responder.sh" \
	"${responder_target}:${remote_dir}/"

scp -p -- \
	"${generated}/initiator.swanctl.conf" \
	"${generated}/eap-poc-low-ca.crt" \
	"${generated}/eap-poc-low-client.crt" \
	"${generated}/eap-poc-low-client.key" \
	"${generated}/eap-poc-admin-ca.crt" \
	"${script_dir}/force_eap_tls_cert.c" \
	"${script_dir}/strongswan-eap-poc-override.conf" \
	"${script_dir}/prepare_initiator.sh" \
	"${script_dir}/run.sh" \
	"${initiator_target}:${remote_dir}/"

echo "Responder files: ${responder_target}:${remote_dir}"
echo "Initiator files: ${initiator_target}:${remote_dir}"

