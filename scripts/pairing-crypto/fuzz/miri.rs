// Runs bridge.rs, unmodified, under Miri over the committed corpus. ./run miri
// builds this as the only binary of a copy of the bridge's manifest, so the
// bridge's own allocator and panic handler serve this no_std program. Peer and
// tag fields are passed raw: this checks the unsafe boundary, not the crypto.
#![no_std]
#![no_main]

#[path = "bridge.rs"]
mod bridge;

const INPUT: usize = 288;
static CORPUS: &[u8] = include_bytes!(env!("PAEONIA_MIRI_CORPUS"));

fn fail(message: &str) -> ! {
    unsafe {
        libc::write(2, message.as_ptr().cast(), message.len());
        libc::abort()
    }
}

fn field<const N: usize>(input: &[u8], at: usize) -> [u8; N] {
    input[at..at + N].try_into().unwrap()
}

/// Each argument is its own exact-size local, so Miri sees any read past it.
fn call(input: &[u8], fill: u8) -> (i32, Option<[u8; 160]>) {
    let (context, password) = (field::<32>(input, 4), field::<6>(input, 36));
    let (session, random) = (field::<16>(input, 42), field::<64>(input, 58));
    let (peer, tag) = (field::<32>(input, 122), field::<64>(input, 154));
    let pass = |present: bool, bytes: *const u8| if present { bytes } else { core::ptr::null() };
    let mut out = [fill; 160];
    let has_out = input[1] & 16 == 0;
    let result = unsafe {
        bridge::paeonia_cpace_v1(
            input[0],
            pass(input[1] & 1 == 0, context.as_ptr()),
            pass(input[1] & 2 == 0, password.as_ptr()),
            pass(input[1] & 4 == 0, session.as_ptr()),
            pass(input[1] & 8 == 0, random.as_ptr()),
            pass(input[2] & 3 != 0, peer.as_ptr()),
            pass(input[3] & 3 != 0, tag.as_ptr()),
            if has_out { out.as_mut_ptr() } else { core::ptr::null_mut() },
        )
    };
    (result, has_out.then_some(out))
}

fn print(label: &[u8], mut value: usize) {
    let mut digits = [0u8; 20];
    let mut at = digits.len();
    loop {
        at -= 1;
        digits[at] = b'0' + (value % 10) as u8;
        value /= 10;
        if value == 0 {
            break;
        }
    }
    unsafe {
        libc::write(1, label.as_ptr().cast(), label.len());
        libc::write(1, digits[at..].as_ptr().cast(), digits.len() - at);
    }
}

#[unsafe(no_mangle)]
fn miri_start(_: isize, _: *const *const u8) -> isize {
    let (mut inputs, mut successes, mut keys) = (0, 0, 0);
    for input in CORPUS.chunks_exact(INPUT) {
        let (result, out) = call(input, 0xA5);
        inputs += 1;
        successes += usize::from(result == 1);
        keys += usize::from(result == 1 && out.is_some_and(|o| o[96..] != [0; 64]));
        if (result, out) != call(input, 0x5A) {
            fail("PROPERTY deterministic\n");
        }
        match (result, out) {
            (0, Some(out)) if out != [0; 160] => fail("PROPERTY contract: failure left nonzero output\n"),
            (1, None) => fail("PROPERTY contract: success without an output buffer\n"),
            (0 | 1, _) => {}
            _ => fail("PROPERTY contract: result is neither 0 nor 1\n"),
        }
    }
    print(b"inputs ", inputs);
    print(b" successes ", successes);
    print(b" keys ", keys);
    unsafe { libc::write(1, b"\n".as_ptr().cast(), 1) };
    0
}
