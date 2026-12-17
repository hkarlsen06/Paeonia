# Fuzzing the CPace bridge

`run` fuzzes `paeonia_cpace_v1` on depressed-louis through its C ABI. It prepares the bridge exactly as [`../build`](../build) does (pin, digest, `entropy.patch`, `subtle` change and `Cargo.lock`, read from `build` itself) and compiles the unmodified `bridge.rs` into one fat-LTO object, as for the app. Only `paeonia_cpace_v1` stays global, so the bridge's `no_std` allocator and panic handler don't clash with the harness. rustc applies AddressSanitizer, debug assertions, overflow checks and core's UB checks to the bridge, CPace, curve25519-dalek (forced to the `serial` backend that arm64 uses), hmac-sha512, zeroize, core and alloc. It then emits the merged bitcode. The toolchain's `opt` adds libFuzzer coverage once, and `llc` compiles it. `-Cpasses=sancov-module` would run before and after the LTO merge and leave dangling counter references.

All targets share one 288-byte input format, documented on `Input` in [`src/lib.rs`](src/lib.rs). [`replay.c`](replay.c) decodes the same format.

| Target | Checks | Oracle |
|---|---|---|
| `differential` | Every byte and the result of every call: refusals, all-zero output on failure, tags only with a packet, keys only with the valid tag, same rows agree and different rows fail. Each call runs twice with different output fill, and inputs must stay unchanged. | An independent model (`src/model.rs`): libsodium for ristretto255, RustCrypto for SHA-512 and HMAC, plus the header's rules |
| `honest` | Both role directions with matching and different rows | Unmodified pinned upstream CPace, against both the bridge and the model. A second bridge call is a weaker check. Upstream draws its own randomness, so runs aren't reproducible |
| `contract` | The header's promises, determinism, keys only for the honest peer's tag, and rows, all from C | A second bridge call as the honest peer. This is the weakest oracle; it also replays the corpus in `../check` |

libsodium 1.0.18 accepts ristretto255 encodings with bit 255 set. The model checks the RFC 9496 range itself; the `noncanonical-top-bit` seeds keep that case.

## Sanitizers

- **AddressSanitizer** covers the bridge object (bridge, CPace, curve25519-dalek, hmac-sha512, zeroize, core, alloc), the Rust harness and the C harness. Every argument is its own exact-size heap allocation.
- **UndefinedBehaviorSanitizer** covers only `replay.c` in `contract`. rustc has no UBSan for Rust. It supports address, leak, memory, thread, cfi, kcfi, safestack, dataflow and realtime. `nullability` is left out because the harness passes NULL on purpose.
- **Rust checks** compiled into the bridge object: debug assertions, overflow checks and `-Zub-checks`. A failed check panics, and the bridge's panic handler aborts.
- **Miri** (`run miri`) interprets the unmodified `bridge.rs` and patched CPace for every committed input, with peers and tags resolved by `differential`.

## Commands

Run these from this directory through `louis-run`.

- `./run smoke`: build everything, replay the committed corpus through each target, and fuzz each for 60 seconds on all cores. This command proves the harness works.
- `./run full [seconds]`: build, then fuzz each target in turn for 3600 seconds (or more) on all cores. It runs detached as a `systemd-run --user` unit in `~/.cache/paeonia-fuzz/runs/<UTC stamp>` (`current` links to the latest). It writes logs, a status file per target and `summary`. The summary replays each artifact to name what broke. The unit fails if anything did.
- `./run status [run dir]`: progress and findings of the latest run. Use `ssh depressed-louis ~/.cache/paeonia-fuzz/current/run status`.
- `./run cmin`: merge `corpus/<target>` with the latest run's corpus into `~/.cache/paeonia-fuzz/cmin/<target>`, and copy it into the synced checkout. Bring it back to the Mac with `rsync -a --delete depressed-louis:.cache/paeonia-fuzz/cmin/<target>/ corpus/<target>/`.
- `./run mutants [names]`: build a deliberately broken bridge in a temporary copy for each entry in `mutant_table`. It replays the committed corpus and fuzzes from an empty corpus, writing `work/mutants/report`.
- `./run miri`: Miri over the committed corpus.
- `./seed` rewrites `corpus/seeds`, the hand-made inputs. Keep regression inputs there under a descriptive name. The replay in `../check` fails unless some committed input releases a key for each role, and `run miri` fails unless one does under Miri.

## Installed on depressed-louis

- rustup 1.29.3 in `~/.cargo` (`--no-modify-path`; the distro `cargo` 1.93.1 stays first on `PATH`), with toolchain `nightly-2026-12-16` (rustc 1.102.0-nightly 2c3183f9c, LLVM 23.1.7) plus `rust-src`, `miri` and `llvm-tools`
- cargo-fuzz 0.13.2, libfuzzer-sys 0.4.13
- clang-21 21.1.8, libclang-rt-21-dev, llvm-21, libsodium-dev 1.0.18 (apt)
