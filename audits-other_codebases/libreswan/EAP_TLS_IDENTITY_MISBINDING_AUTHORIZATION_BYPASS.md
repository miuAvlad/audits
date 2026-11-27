# IKEv2 EAP-TLS certificate-to-IDi misbinding allows authorization bypass

> **AI usage disclosure:** AI-assisted tools were used to trace the IKEv2
> EAP-TLS authentication and connection-selection paths, review identity
> ownership, prepare the isolated test environment, and edit this report. The
> behavior was verified against the referenced source and reproduced in a
> controlled two-VM laboratory.

## Summary

Libreswan's IKEv2 EAP-TLS responder validates the initiator's client
certificate but, on the affected path, does not bind the certificate identity
to the outer IKE identity (`IDi`) used to select the connection and its
authorization policy.

When multiple `IDi`-selectable EAP-TLS connections trust the same client PKI
but grant different network access, a client holding a valid low-privilege
certificate can claim a privileged `IDi`. Pluto completes EAP-TLS and installs
the IKE and Child SAs using the privileged connection's address pool and
traffic selectors.

## Report metadata

- Reporter: Vlad Miu (`miuAvlad`)
- Product: Libreswan Pluto IKE daemon
- Component: IKEv2 EAP-only authentication using EAP-TLS
- Vulnerability class: identity misbinding / incorrect authorization
- Primary CWE: CWE-863 — Incorrect Authorization
- Suggested severity: High when the selectable connections enforce materially
  different authorization policies
- Suggested CVSS 3.1: 8.1 —
  `CVSS:3.1/AV:N/AC:L/PR:L/UI:N/S:U/C:H/I:H/A:N`
- Confirmed runtime: `libreswan-5.3.2-2.fc44.x86_64`
- Source revision analyzed: `v5.4-346-gb49d6bcaeb`
- Test platform: Fedora 44, x86-64

## Demonstrated impact

The controlled test configured two responder connections:

| Connection | Required `IDi` | Client certificate expected | Address pool | Protected network |
| --- | --- | --- | --- | --- |
| Low privilege | `@low-client.eap.test` | `low-client.eap.test` | `10.250.10.0/24` | `10.20.0.0/24` |
| Privileged | `@admin.eap.test` | an admin-authorized identity | `10.250.20.0/24` | `10.0.0.0/8` |

The initiator possessed only the certificate and private key for
`low-client.eap.test`. It sent `IDi=@admin.eap.test` while presenting and
proving possession of the low-privilege EAP-TLS certificate.

Pluto accepted the exchange and established the privileged IKE and Child SAs,
including an address from `10.250.20.0/24` and the `10.0.0.0/8` traffic
selector. Test traffic crossed the resulting Child SA. The attack did not use
an admin client certificate or private key.

## Preconditions

The demonstrated authorization bypass requires:

1. an IKEv2 responder using EAP-only authentication with EAP-TLS;
2. a valid client certificate and corresponding private key accepted by the
   responder's EAP-TLS trust configuration;
3. multiple connections selectable through `IDi` that grant different
   authorization policies;
4. a client able to choose the outer `IDi` independently from the identity in
   its EAP-TLS certificate.

The attack is authenticated with a valid lower-privilege credential. It does
not require the privileged user's certificate, private key, session, SPI, or
network address. It does not depend on malformed packets, a race condition, or
memory corruption.

## Root cause

### Connection selection precedes EAP-TLS client authentication

`process_v2_IKE_AUTH_request_EAP_start()` first processes the standard
IKE_AUTH payloads:

```c
stf_status status = process_v2_IKE_AUTH_request_standard_payloads(ike, md);
...
c = ike->sa.st_connection; /* could have been changed */
```

That processing decodes attacker-controlled `IDi` and can call
`refine_host_connection_of_state_on_responder()`. An exact privileged `IDi`
can therefore select the privileged connection before the EAP-TLS client
certificate has been authenticated.

### EAP-TLS success is not converted into an authorization identity

The NSS TLS endpoint requires and validates a client certificate. On successful
completion, however, the affected implementation records EAP-TLS success and
exports the MSK without retaining the peer certificate in
`st_remote_certs.verified` or deriving a Libreswan peer identity from its
Subject/SAN values.

Consequently, the normal non-EAP X.509 path through `match_peer_id_cert()` is
not applied to the certificate carried inside EAP-TLS. In particular,
`require-id-on-certificate=yes` does not perform an equivalent
certificate-to-`IDi` check on this path.

### Existing identity comparisons compare the claimed ID to configuration

The no-certificate path in `update_peer_id()` evaluates the configured remote
identity against the peer ID decoded from the IKE packet:

```c
same_id(&c->remote->host.id, peer_id)
```

For the attack, both operands represent `@admin.eap.test`: one comes from the
already selected privileged connection and the other from attacker-controlled
`IDi`. The authenticated certificate identity `low-client.eap.test` is not an
operand, so the check succeeds.

The later `compare_connection_id()` path compares configured connection
identities and CA constraints. It does not receive the identity authenticated
inside EAP-TLS, so evaluating the already selected privileged connection does
not repair the missing binding.

### Final AUTH does not establish certificate authorization for IDi

EAP-TLS derives an MSK, which is used to generate and verify the final IKE_AUTH
payload. This correctly proves that the EAP-authenticated peer participated in
the exchange containing the selected `IDi`. It does not prove that the
identity in the accepted client certificate is authorized to use that `IDi`.

Pluto then processes address assignment and Child SA authorization using the
connection selected from the claimed identity.

## Attack flow

```text
Low-privilege client                         Pluto responder
        |                                           |
        |--- IKE_SA_INIT -------------------------->|
        |<-------------------------- IKE_SA_INIT ---|
        |                                           |
        |--- IKE_AUTH: IDi=@admin.eap.test -------->|
        |                                           | select privileged policy
        |<-------------------- IKE_AUTH: EAP-TLS ---|
        |                                           |
        |<========== EAP-TLS handshake ===========>|
        | certificate=low-client.eap.test           | certificate chain valid
        |                                           | no cert-to-IDi binding
        |                                           |
        |--- final IKE_AUTH using EAP MSK --------->|
        |                                           | AUTH succeeds
        |                                           | privileged Child SA installed
        |<--------------------- final IKE_AUTH ------|
```

## Why distinct responder certificates do not prevent the bypass

The final test used different responder certificates and identities for the
low and privileged connections. Those credentials authenticate Pluto to the
initiator; they do not authorize the initiator's client certificate for a
particular `IDi`. The bypass therefore remained reproducible with separate
responder PKIs.

Separating the client trust domains would prevent a low-privilege certificate
from being accepted by the privileged EAP-TLS endpoint, but that is an
operational workaround rather than a certificate-to-`IDi` authorization check.

## Reproduction

A sanitized two-VM reproducer is available in
[`eap_tls_identity_misbinding_poc/`](eap_tls_identity_misbinding_poc/README.md).
It generates disposable credentials locally and contains no private key,
password, SSH account, or laboratory address.

The reproducer includes a small initiator-only `LD_PRELOAD` helper. Standard
strongSwan filters its local TLS credential using the configured outer
identity; the helper removes that honest-client restriction so the initiator
can model a malicious implementation that independently chooses `IDi` while
still proving possession of the low-privilege private key. Pluto is not
modified.

## Standards considerations

RFC 7296 Section 2.16 permits the identity authenticated by EAP to differ from
`IDi`, but states that access-control decisions must use authenticated identity
information. RFC 5998 Section 6.4 likewise distinguishes the IKE identity from
the identity authenticated inside the EAP method.

- <https://www.rfc-editor.org/rfc/rfc7296.html#section-2.16>
- <https://www.rfc-editor.org/rfc/rfc5998.html#section-6.4>

## Recommended remediation

After successful EAP-TLS authentication and before establishing the IKE SA or
authorizing a Child SA, Pluto should:

1. retain the authenticated EAP-TLS peer certificate with correct NSS
   ownership;
2. apply connection-specific certificate and CA constraints;
3. derive the authenticated EAP identity from the applicable certificate
   Subject/SAN fields;
4. enforce `require-id-on-certificate` semantics;
5. revalidate or reselect the authorization connection using authenticated
   identity information;
6. reject the exchange when no unambiguous authorized mapping exists.

## Disclosure status

The Libreswan maintainers confirmed the behavior and supplied a patch that
binds the EAP-TLS peer certificate to the IKE identity when
`require-id-on-certificate=yes`. The revised patch was tested successfully
against the reproducer. The maintainers indicated that no CVE would be
assigned.

- Upstream remediation: [libreswan/libreswan#3163](https://github.com/libreswan/libreswan/pull/3163)
