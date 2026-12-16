# Apple CPace bridge

The app links the three small arm64 archives in [PairingCrypto](../../ios/PairingCrypto). No Rust build or download runs inside Xcode.

- `scripts/pairing-crypto/check` compiles and links C and Swift for macOS, iOS and the simulator, then runs the macOS tests.
- `scripts/pairing-crypto/build` rebuilds, tests both roles against unmodified upstream and compares every archive and [licence notice](../../ios/PaeoniaApp/Resources/Licences/PairingLicences.txt) byte for byte. Only `--write` replaces them.
- Reproduce with Apple Silicon, Xcode 27.3 and Rust 1.98.1. Install `rustup target add aarch64-apple-ios aarch64-apple-ios-sim` for that toolchain. A cached, unmodified codeload tarball can be supplied as `CPACE_SOURCE_ARCHIVE`. The digest check still runs.

## Provenance

The [1Password source](https://github.com/1Password/cpace/tree/7e2e42c7d359969f4356292c2bd2cf3ff6eeeecc) uses CPace draft 06, Ristretto255 and SHA-512. Its Git tree is `a6244188bc47ec59eb711dbfdbccd1e795cd4d8a`. The build pins the archive hash, Rust compiler revision and Cargo dependency checksums. It turns off the `std` feature of `subtle` and applies [one entropy hook](entropy.patch). Keep the generated notices with the distributed app. [Cure53’s 2022 review](https://github.com/1Password/cpace/blob/7e2e42c7d359969f4356292c2bd2cf3ff6eeeecc/assets/2022-Cure53-Audit.pdf) predates this pin. Paeonia’s integration and replay policy need separate review.

## Call boundary

Follow [the header](../../ios/PairingCrypto/include/PaeoniaCPace.h). Check all lengths before passing pointers. The caller owns randomness and one-attempt enforcement. Generate independent uniform 64-byte entropy on each device, persist it before sending and bind it to exactly one attempt. Freeze the first peer packet before releasing a tag. Resume by replaying the same exchange. Never transmit entropy, the private characters or the derived key. Only a successful call **with** the peer tag yields a verified key.
