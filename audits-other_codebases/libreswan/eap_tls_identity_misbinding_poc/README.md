# EAP-TLS certificate-to-IDi misbinding reproducer

This two-VM reproducer accompanies the
[public report](../EAP_TLS_IDENTITY_MISBINDING_AUTHORIZATION_BYPASS.md). It
demonstrates a low-privilege EAP-TLS client certificate being accepted while
the initiator claims a privileged outer IKE identity.

Use disposable VMs on an isolated network. The preparation scripts replace
the active Libreswan/strongSwan configuration, import disposable credentials,
install a test-only `LD_PRELOAD` helper on the initiator, and restart services.

No certificate, private key, password, SSH account, or laboratory address is
committed. `generate_lab.sh` creates a fresh fixture set under `generated/`,
which is ignored by Git.

## Tested design

The generated fixture contains:

- two separate responder PKIs and responder certificates;
- one low-privilege client certificate and private key;
- no privileged client certificate or private key;
- a low policy protecting `198.51.100.0/24`;
- a privileged policy protecting `203.0.113.0/24`.

Both responder certificates are independently authenticated by the initiator.
The responder's NSS trust store accepts the low client CA during EAP-TLS.

## Requirements

- responder VM: the affected Libreswan build, NSS tools, and OpenSSL;
- initiator VM: strongSwan with EAP-TLS, `swanctl`, a C compiler, and OpenSSL;
- host: Bash, OpenSSL, SSH, and SCP;
- direct IKE connectivity between the VMs.

The helper was tested with Fedora's x86-64 strongSwan layout. The initiator
preparation script discovers `libtls.so.0` using `ldconfig`; set `LIBTLS_PATH`
explicitly if the library is installed in a non-standard location.

## 1. Generate disposable credentials and configurations

On the host, substitute the isolated VM addresses:

```bash
./generate_lab.sh RESPONDER_IP INITIATOR_IP
```

The generator validates every certificate chain and writes private material
with mode `0600`. It refuses to overwrite an existing output directory.

## 2. Copy the appropriate files to each VM

```bash
./copy_to_vms.sh user@RESPONDER user@INITIATOR
```

The responder receives the two responder identities and public CAs, but no
client private key. The initiator receives both public responder CAs and only
the low-privilege client certificate/private key.

## 3. Prepare both VMs

Responder:

```bash
cd /tmp/eap-tls-identity-misbinding
sudo ./prepare_responder.sh
```

Initiator:

```bash
cd /tmp/eap-tls-identity-misbinding
sudo ./prepare_initiator.sh
```

Open UDP/500 and UDP/4500 between the VMs if required by the laboratory
firewall.

## 4. Run the control and cross-identity cases

On the initiator:

```bash
sudo ./run.sh both
```

The control case uses `IDi=@low-client.eap.test` and should receive the low
pool and `198.51.100.0/24` selector.

The cross-identity case uses `IDi=@admin.eap.test` while presenting the same
`low-client.eap.test` certificate. On an affected responder it receives the
privileged pool and `203.0.113.0/24` selector.

While the cross-identity SA remains active, verify the responder:

```bash
sudo ./verify_responder.sh
```

## Why the initiator helper is required

Unmodified strongSwan behaves as an honest client and filters its local TLS
credential using the configured outer identity. `force_eap_tls_cert.c`
removes only that local selection filter, allowing the test client to choose
`IDi` independently while still performing a normal EAP-TLS handshake and
proving possession of the low-privilege private key.

The helper does not modify Pluto, forge a signature, bypass TLS certificate
validation, or change packets after transmission.

## Expected result after remediation

The control case should continue to succeed. With
`require-id-on-certificate=yes`, the cross-identity case should be rejected
before the privileged IKE/Child SA is established.

With `require-id-on-certificate=no`, Libreswan may intentionally retain the
legacy behavior that allows the EAP-TLS certificate identity and `IDi` to
differ.

## Restoring the VMs

Responder:

```bash
sudo cp -a /etc/ipsec.conf.eap-misbinding-backup /etc/ipsec.conf
sudo systemctl restart ipsec
```

Initiator:

```bash
sudo cp -a /etc/strongswan/swanctl/swanctl.conf.eap-misbinding-backup \
  /etc/strongswan/swanctl/swanctl.conf
sudo rm -f /etc/systemd/system/strongswan.service.d/eap-misbinding.conf
sudo systemctl daemon-reload
sudo systemctl restart strongswan
```

The imported test certificates use distinctive `eap-poc-*` nicknames and
filenames. Remove them before reusing either VM outside this laboratory.

