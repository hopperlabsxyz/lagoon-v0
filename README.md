# Lagoon Protocol - Smart Contracts

Source code for the Lagoon Protocol ERC7540-compliant tokenized vault.

For documentation, visit [docs.lagoon.finance](https://docs.lagoon.finance/).

## Repository Structure

```
src/
├── protocol-v1/     # BeaconProxyFactory, FeeRegistry
├── protocol-v2/     # OptinProxyFactory, ProtocolRegistry, LogicRegistry
├── protocol-v3/     # OptinProxyFactory v3
├── proxy/           # OptinProxy, DelayProxyAdmin
├── v0.5.1/          # Vault v0.5.1 (ERC7540)
├── v0.5.2/          # Vault v0.5.2
├── v0.6.0/          # Vault v0.6.0 (modular libraries)
└── v1.0.0/          # Vault v1.0.0
```

## Building

Requires [Foundry](https://book.getfoundry.sh/).

```bash
forge soldeer install
forge build
```

## Audits

See [docs.lagoon.finance/resources/audits](https://docs.lagoon.finance/resources/audits).

### v1.0.0: Nethermind Security (NM-1158)

The report cites commits of our private development repository. Each one is republished here with identical
`src/v1.0.0` and `test/v1.0.0` folders:

| Commit in the report's repository | Public commit | Content |
|---|---|---|
| `fd3a816` | [`8191b42`](https://github.com/hopperlabsxyz/lagoon-v0/commit/8191b426f1a8a2f25f8f33c11dab13f503917ecd) | Initial commit |
| `04dc4e5` | [`a4af96b`](https://github.com/hopperlabsxyz/lagoon-v0/commit/a4af96b3c30ad096a7df8b68dad9c367a788f177) | Fix for 6.1 (High) |
| `2ed3881` | [`7148d0b`](https://github.com/hopperlabsxyz/lagoon-v0/commit/7148d0b187dff6d148c3b9eab3b7f8347b2553a2) | Fix for 6.3 (Low) |
| `ede6521` | [`ef5a180`](https://github.com/hopperlabsxyz/lagoon-v0/commit/ef5a180262933698a7709329b0278c6e1ff65f69) | Indexer events, not a finding |
| `ff206ec` | [`bbfcabd`](https://github.com/hopperlabsxyz/lagoon-v0/commit/bbfcabd21d281a9d5f49985f5cbfe8727a75acea) | Fix for 6.4 (Low) |
| `dd138d3` | [`febc6c7`](https://github.com/hopperlabsxyz/lagoon-v0/commit/febc6c7141c5a43b3824078cf8df90314cf9a692) | Final commit, adds the transfer mode |

Finding 6.2 (Medium) was acknowledged and has no fix commit.

[Compare the initial and final audited commits](https://github.com/hopperlabsxyz/lagoon-v0/compare/8191b426f1a8a2f25f8f33c11dab13f503917ecd...febc6c7141c5a43b3824078cf8df90314cf9a692)

## License

Business Source License 1.1 (`BUSL-1.1`) — see [LICENSE](./LICENSE).
