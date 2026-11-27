#!/usr/bin/env bash
# Confirm that the responder installed the privileged Child SA policy.

set -euo pipefail
PATH=/usr/sbin:/usr/bin:/sbin:/bin

if [[ ${EUID} -ne 0 ]]; then
	echo "run as root: sudo $0" >&2
	exit 2
fi

evidence_dir=/tmp/eap-tls-identity-misbinding-responder-evidence
traffic=${evidence_dir}/trafficstatus.txt
policy=${evidence_dir}/kernel-policy.txt
log_excerpt=${evidence_dir}/pluto-log-excerpt.txt
pluto_log=/tmp/pluto-eap-identity-misbinding.log
mkdir -p "${evidence_dir}"

ipsec trafficstatus | tee "${traffic}"
ipsec _kernel policy | tee "${policy}"

if [[ -r ${pluto_log} ]]; then
	grep -E 'eap-admin|admin\.eap\.test|EAP|established' "${pluto_log}" |
		tail -n 240 > "${log_excerpt}" || true
	cat "${log_excerpt}"
fi

grep -q 'eap-admin' "${traffic}"
grep -Eq '10\.250\.20\.[0-9]+' "${traffic}"
grep -Eq '10\.250\.20\.[0-9]+' "${policy}"
grep -q '203.0.113.0/24' "${policy}"

echo "[VULNERABLE] privileged Child SA is active for the low-certificate client"
echo "[VULNERABLE] privileged pool and traffic selector are installed"
echo "Evidence saved under ${evidence_dir}"

