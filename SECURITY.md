# Security

This library is not audited and has not been reviewed by StarkWare or the Starknet Foundation.
Do not ship it to users yet.

What it does and does not touch: it takes a Cairo PIE and returns a proof and its output preimage.
It never receives a JWT, a pepper, a private key or network access; the host application owns all
of those. A PIE of a real login does contain the token and the pepper, so a host must treat PIEs as
secrets and never log or persist them.

If you find a way to make a proof that the stock prover would not make (or fail to make one it
would), a memory-safety problem across the FFI boundary, or any path by which a host's data could
leave the process, please report it privately to the repository owner (GitHub profile of
`haycarlitos`) rather than in a public issue. Problems in the prover itself belong to
`starkware-libs/proving`; problems in the low-memory patch to `starknet-innovation/snip-36-prover-backend`.
