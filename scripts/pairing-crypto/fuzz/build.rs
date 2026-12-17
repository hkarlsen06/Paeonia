// Links the instrumented bridge object that ./run builds from the shipped sources.
fn main() {
    let object = std::env::var("PAEONIA_CPACE_OBJECT")
        .expect("build through scripts/pairing-crypto/fuzz/run, which sets PAEONIA_CPACE_OBJECT");
    println!("cargo:rerun-if-env-changed=PAEONIA_CPACE_OBJECT");
    println!("cargo:rerun-if-changed={object}");
    println!("cargo:rustc-link-arg-bins={object}");
}
