#!/usr/bin/env bash
# Generate disposable PKI material and render the two-VM configurations.
# Usage: ./generate_lab.sh RESPONDER_IP INITIATOR_IP [output-directory]

set -euo pipefail
PATH=/usr/sbin:/usr/bin:/sbin:/bin
umask 077

if [[ $# -lt 2 || $# -gt 3 ]]; then
	echo "usage: $0 RESPONDER_IP INITIATOR_IP [output-directory]" >&2
	exit 2
fi

responder_ip=$1
initiator_ip=$2
script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
output_dir=${3:-${script_dir}/generated}

for value in "${responder_ip}" "${initiator_ip}"; do
	if [[ ! ${value} =~ ^[0-9A-Fa-f:.]+$ ]]; then
		echo "addresses must be numeric IPv4 or IPv6 literals" >&2
		exit 2
	fi
done

for command in install mktemp openssl sed; do
	if ! command -v "${command}" >/dev/null 2>&1; then
		echo "missing host command: ${command}" >&2
		exit 2
	fi
done

if [[ -e ${output_dir} ]]; then
	echo "refusing to overwrite existing output: ${output_dir}" >&2
	exit 2
fi

work_dir=$(mktemp -d)
trap 'rm -rf -- "${work_dir}"' EXIT

make_ca()
{
	local prefix=$1
	local common_name=$2
	local serial=$3

	openssl genpkey -quiet -algorithm RSA \
		-pkeyopt rsa_keygen_bits:3072 \
		-out "${work_dir}/${prefix}.key"
	openssl req -new -x509 -sha256 -days 365 \
		-key "${work_dir}/${prefix}.key" \
		-set_serial "${serial}" \
		-subj "/CN=${common_name}" \
		-addext "basicConstraints=critical,CA:TRUE,pathlen:0" \
		-addext "keyUsage=critical,keyCertSign,cRLSign" \
		-addext "subjectKeyIdentifier=hash" \
		-out "${work_dir}/${prefix}.crt"
}

make_server()
{
	local prefix=$1
	local identity=$2
	local ca_prefix=$3
	local serial=$4
	local nickname=$5

	printf '%s\n' \
		'[server]' \
		'basicConstraints=critical,CA:false' \
		'keyUsage=critical,digitalSignature,keyEncipherment' \
		'extendedKeyUsage=serverAuth' \
		"subjectAltName=DNS:${identity}" \
		'subjectKeyIdentifier=hash' \
		'authorityKeyIdentifier=keyid,issuer' \
		> "${work_dir}/${prefix}.ext"
	openssl genpkey -quiet -algorithm RSA \
		-pkeyopt rsa_keygen_bits:2048 \
		-out "${work_dir}/${prefix}.key"
	openssl req -new -sha256 \
		-key "${work_dir}/${prefix}.key" \
		-subj "/CN=${identity}" \
		-out "${work_dir}/${prefix}.csr"
	openssl x509 -req -sha256 -days 365 \
		-in "${work_dir}/${prefix}.csr" \
		-CA "${work_dir}/${ca_prefix}.crt" \
		-CAkey "${work_dir}/${ca_prefix}.key" \
		-set_serial "${serial}" \
		-extfile "${work_dir}/${prefix}.ext" \
		-extensions server \
		-out "${work_dir}/${prefix}.crt"
	openssl pkcs12 -export \
		-name "${nickname}" \
		-inkey "${work_dir}/${prefix}.key" \
		-in "${work_dir}/${prefix}.crt" \
		-certfile "${work_dir}/${ca_prefix}.crt" \
		-out "${work_dir}/${prefix}.p12" \
		-passout pass:
}

make_ca eap-poc-low-ca "EAP PoC Low Root" 1000
make_server eap-poc-low-server low-gateway.eap.test \
	eap-poc-low-ca 1001 eap-poc-low-server

printf '%s\n' \
	'[client]' \
	'basicConstraints=critical,CA:false' \
	'keyUsage=critical,digitalSignature' \
	'extendedKeyUsage=clientAuth' \
	'subjectAltName=DNS:low-client.eap.test' \
	'subjectKeyIdentifier=hash' \
	'authorityKeyIdentifier=keyid,issuer' \
	> "${work_dir}/eap-poc-low-client.ext"
openssl genpkey -quiet -algorithm EC \
	-pkeyopt ec_paramgen_curve:P-256 \
	-out "${work_dir}/eap-poc-low-client.key"
openssl req -new -sha256 \
	-key "${work_dir}/eap-poc-low-client.key" \
	-subj "/CN=low-client.eap.test" \
	-out "${work_dir}/eap-poc-low-client.csr"
openssl x509 -req -sha256 -days 365 \
	-in "${work_dir}/eap-poc-low-client.csr" \
	-CA "${work_dir}/eap-poc-low-ca.crt" \
	-CAkey "${work_dir}/eap-poc-low-ca.key" \
	-set_serial 1002 \
	-extfile "${work_dir}/eap-poc-low-client.ext" \
	-extensions client \
	-out "${work_dir}/eap-poc-low-client.crt"

make_ca eap-poc-admin-ca "EAP PoC Admin Responder Root" 2000
make_server eap-poc-admin-server admin-gateway.eap.test \
	eap-poc-admin-ca 2001 eap-poc-admin-server

openssl verify -CAfile "${work_dir}/eap-poc-low-ca.crt" \
	"${work_dir}/eap-poc-low-server.crt" \
	"${work_dir}/eap-poc-low-client.crt"
openssl verify -CAfile "${work_dir}/eap-poc-admin-ca.crt" \
	"${work_dir}/eap-poc-admin-server.crt"

install -d -m 700 "${output_dir}"

for file in \
	eap-poc-low-ca.crt \
	eap-poc-low-server.crt \
	eap-poc-low-client.crt \
	eap-poc-admin-ca.crt \
	eap-poc-admin-server.crt; do
	install -m 644 "${work_dir}/${file}" "${output_dir}/${file}"
done

install -m 600 "${work_dir}/eap-poc-low-client.key" \
	"${output_dir}/eap-poc-low-client.key"
install -m 600 "${work_dir}/eap-poc-low-server.p12" \
	"${output_dir}/eap-poc-low-server.p12"
install -m 600 "${work_dir}/eap-poc-admin-server.p12" \
	"${output_dir}/eap-poc-admin-server.p12"

sed \
	-e "s|@@RESPONDER_IP@@|${responder_ip}|g" \
	"${script_dir}/responder.conf.in" > "${output_dir}/responder.conf"
sed \
	-e "s|@@RESPONDER_IP@@|${responder_ip}|g" \
	-e "s|@@INITIATOR_IP@@|${initiator_ip}|g" \
	"${script_dir}/initiator.swanctl.conf.in" \
	> "${output_dir}/initiator.swanctl.conf"
chmod 600 "${output_dir}/responder.conf" \
	"${output_dir}/initiator.swanctl.conf"

echo "Generated disposable lab material under ${output_dir}"
echo "Client credential: low-client.eap.test only"
echo "No privileged client certificate or private key was generated"

