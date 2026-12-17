//! The shared input format, the C ABI wrapper, the header's contract and an
//! independent model of the bridge. `replay.c` decodes the same format.

use std::ptr;

pub mod model;

pub const INPUT: usize = 288;
pub type Output = [u8; 160];

/// One fixed 288-byte layout. Shorter inputs are zero-padded, longer ones cut.
///
/// | offset | size | field |
/// |---|---|---|
/// | 0 | 1 | role, passed through unchanged |
/// | 1 | 1 | NULL flags: 1 context, 2 password, 4 session, 8 random, 16 out |
/// | 2 | 1 | peer mode, low 2 bits: 0 NULL, 1 raw, 2 honest packet ^ mask, 3 own packet ^ mask |
/// | 3 | 1 | tag mode, low 2 bits: 0 NULL, 1 raw, 2 honest peer tag ^ mask, 3 own tag ^ mask |
/// | 4 | 32 | context |
/// | 36 | 6 | password, passed through unchanged |
/// | 42 | 16 | session |
/// | 58 | 64 | random |
/// | 122 | 32 | peer bytes or mask |
/// | 154 | 64 | tag bytes or mask |
/// | 218 | 64 | the honest peer's random |
/// | 282 | 6 | the honest peer's password, bytes outside the alphabet mapped to `ALPHABET[byte & 31]` |
///
/// The honest peer takes role `(role & 1) ^ 1` and shares context and session.
/// "Own packet" ignores the NULL flags. A packet or tag that can't be made is zero.
#[derive(Clone, Debug)]
pub struct Input {
    pub role: u8,
    pub nulls: u8,
    pub peer_mode: u8,
    pub tag_mode: u8,
    pub context: [u8; 32],
    pub password: [u8; 6],
    pub session: [u8; 16],
    pub random: [u8; 64],
    pub peer: [u8; 32],
    pub tag: [u8; 64],
    pub peer_random: [u8; 64],
    pub peer_password: [u8; 6],
}

pub const ALPHABET: &[u8; 32] = b"0123456789ABCDEFGHJKMNPQRSTVWXYZ";

/// Keeps alphabet bytes and maps any other byte to `ALPHABET[byte & 31]`.
pub fn normalize(password: &[u8; 6]) -> [u8; 6] {
    password.map(|byte| if ALPHABET.contains(&byte) { byte } else { ALPHABET[usize::from(byte & 31)] })
}

fn field<const N: usize>(bytes: &[u8; INPUT], at: usize) -> [u8; N] {
    bytes[at..at + N].try_into().unwrap()
}

fn xor<const N: usize>(a: [u8; N], b: [u8; N]) -> [u8; N] {
    std::array::from_fn(|i| a[i] ^ b[i])
}

/// The arguments of one call. `None` passes NULL.
#[derive(Clone, Debug, PartialEq)]
pub struct Call {
    pub role: u8,
    pub context: Option<[u8; 32]>,
    pub password: Option<[u8; 6]>,
    pub session: Option<[u8; 16]>,
    pub random: Option<[u8; 64]>,
    pub peer: Option<[u8; 32]>,
    pub tag: Option<[u8; 64]>,
    pub out: bool,
}

/// A party with every pointer present.
#[derive(Clone, Debug)]
pub struct Party {
    pub role: u8,
    pub context: [u8; 32],
    pub password: [u8; 6],
    pub session: [u8; 16],
    pub random: [u8; 64],
}

impl Party {
    pub fn call(&self, peer: Option<[u8; 32]>, tag: Option<[u8; 64]>) -> Call {
        Call {
            role: self.role,
            context: Some(self.context),
            password: Some(self.password),
            session: Some(self.session),
            random: Some(self.random),
            peer,
            tag,
            out: true,
        }
    }
}

/// Whatever computes packets and tags while an input is decoded: the model in
/// Rust, a second bridge call in C.
pub trait Engine {
    fn packet(&self, party: &Party) -> Option<[u8; 32]>;
    fn tag(&self, party: &Party, peer: [u8; 32]) -> Option<[u8; 64]>;
}

impl Input {
    pub fn decode(data: &[u8]) -> Input {
        let mut bytes = [0u8; INPUT];
        let length = data.len().min(INPUT);
        bytes[..length].copy_from_slice(&data[..length]);
        Input {
            role: bytes[0],
            nulls: bytes[1],
            peer_mode: bytes[2] & 3,
            tag_mode: bytes[3] & 3,
            context: field(&bytes, 4),
            password: field(&bytes, 36),
            session: field(&bytes, 42),
            random: field(&bytes, 58),
            peer: field(&bytes, 122),
            tag: field(&bytes, 154),
            peer_random: field(&bytes, 218),
            peer_password: field(&bytes, 282),
        }
    }

    pub fn encode(&self) -> [u8; INPUT] {
        let mut bytes = [0u8; INPUT];
        bytes[0] = self.role;
        bytes[1] = self.nulls;
        bytes[2] = self.peer_mode;
        bytes[3] = self.tag_mode;
        bytes[4..36].copy_from_slice(&self.context);
        bytes[36..42].copy_from_slice(&self.password);
        bytes[42..58].copy_from_slice(&self.session);
        bytes[58..122].copy_from_slice(&self.random);
        bytes[122..154].copy_from_slice(&self.peer);
        bytes[154..218].copy_from_slice(&self.tag);
        bytes[218..282].copy_from_slice(&self.peer_random);
        bytes[282..288].copy_from_slice(&self.peer_password);
        bytes
    }

    pub fn me(&self) -> Party {
        Party {
            role: self.role,
            context: self.context,
            password: self.password,
            session: self.session,
            random: self.random,
        }
    }

    pub fn honest_peer(&self) -> Party {
        Party {
            role: (self.role & 1) ^ 1,
            context: self.context,
            password: normalize(&self.peer_password),
            session: self.session,
            random: self.peer_random,
        }
    }

    /// Whether the peer is the honest peer's packet and the tag its confirmation, unmasked.
    pub fn honest_confirmation(&self) -> bool {
        self.peer_mode == 2 && self.tag_mode == 2 && self.peer == [0; 32] && self.tag == [0; 64]
    }

    pub fn call(&self, engine: &impl Engine) -> Call {
        let me = self.me();
        let own = engine.packet(&me).unwrap_or([0; 32]);
        let peer_party = self.honest_peer();
        let peer = match self.peer_mode {
            0 => None,
            1 => Some(self.peer),
            2 => Some(xor(engine.packet(&peer_party).unwrap_or([0; 32]), self.peer)),
            _ => Some(xor(own, self.peer)),
        };
        let tag = match self.tag_mode {
            0 => None,
            1 => Some(self.tag),
            2 => Some(xor(engine.tag(&peer_party, own).unwrap_or([0; 64]), self.tag)),
            _ => Some(xor(engine.tag(&me, peer.unwrap_or([0; 32])).unwrap_or([0; 64]), self.tag)),
        };
        let present = |bit: u8| self.nulls & bit == 0;
        Call {
            role: self.role,
            context: present(1).then_some(self.context),
            password: present(2).then_some(self.password),
            session: present(4).then_some(self.session),
            random: present(8).then_some(self.random),
            peer,
            tag,
            out: present(16),
        }
    }
}

impl Call {
    /// The same call in the input format with raw peer and tag, for replays
    /// that cannot make packets themselves (Miri).
    pub fn resolved(&self, input: &Input) -> [u8; INPUT] {
        let mut raw = input.clone();
        raw.nulls = input.nulls & 31;
        raw.peer_mode = u8::from(self.peer.is_some());
        raw.tag_mode = u8::from(self.tag.is_some());
        raw.peer = self.peer.unwrap_or([0; 32]);
        raw.tag = self.tag.unwrap_or([0; 64]);
        raw.encode()
    }
}

unsafe extern "C" {
    fn paeonia_cpace_v1(
        role: u8,
        context32: *const u8,
        password6: *const u8,
        session16: *const u8,
        random64: *const u8,
        peer32: *const u8,
        tag64: *const u8,
        out160: *mut u8,
    ) -> i32;
}

/// Calls the bridge with every buffer in its own exact-size heap allocation, so
/// AddressSanitizer sees any read past the declared length. The output starts
/// filled with `fill`. Inputs must come back unchanged.
pub fn bridge(call: &Call, fill: u8) -> (i32, Option<Output>) {
    fn heap(bytes: Option<&[u8]>) -> Option<Box<[u8]>> {
        bytes.map(Box::from)
    }
    let buffers = [
        heap(call.context.as_ref().map(|b| &b[..])),
        heap(call.password.as_ref().map(|b| &b[..])),
        heap(call.session.as_ref().map(|b| &b[..])),
        heap(call.random.as_ref().map(|b| &b[..])),
        heap(call.peer.as_ref().map(|b| &b[..])),
        heap(call.tag.as_ref().map(|b| &b[..])),
    ];
    let pointer = |i: usize| buffers[i].as_ref().map_or(ptr::null(), |b| b.as_ptr());
    let mut out = call.out.then(|| vec![fill; 160].into_boxed_slice());
    let result = unsafe {
        paeonia_cpace_v1(
            call.role,
            pointer(0),
            pointer(1),
            pointer(2),
            pointer(3),
            pointer(4),
            pointer(5),
            out.as_mut().map_or(ptr::null_mut(), |o| o.as_mut_ptr()),
        )
    };
    let originals = [
        call.context.as_ref().map(|b| &b[..]),
        call.password.as_ref().map(|b| &b[..]),
        call.session.as_ref().map(|b| &b[..]),
        call.random.as_ref().map(|b| &b[..]),
        call.peer.as_ref().map(|b| &b[..]),
        call.tag.as_ref().map(|b| &b[..]),
    ];
    for (buffer, original) in buffers.iter().zip(originals) {
        if buffer.as_deref() != original {
            broke("inputs-unchanged", format_args!("the bridge wrote to an input"));
        }
    }
    (result, out.map(|o| (*o).try_into().unwrap()))
}

/// Aborts the fuzz target with a line the run summary counts.
pub fn broke(property: &str, detail: std::fmt::Arguments) -> ! {
    eprintln!("PROPERTY {property}: {detail}");
    std::process::abort()
}

pub fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

/// The header's promises, judged from the arguments and the result alone.
pub fn contract(call: &Call, result: i32, out: Option<&Output>) {
    let fail = |why: &str| -> ! {
        broke(
            "contract",
            format_args!("{why}: result {result}, out {}, call {call:?}", out.map_or("NULL".into(), |o| hex(o))),
        )
    };
    if result != 0 && result != 1 {
        fail("result is neither 0 nor 1");
    }
    let Some(out) = out else {
        if result != 0 {
            fail("success without an output buffer");
        }
        return;
    };
    if result == 0 {
        if out != &[0; 160] {
            fail("failure left nonzero output");
        }
        return;
    }
    let refused = call.context.is_none()
        || call.password.is_none()
        || call.session.is_none()
        || call.random.is_none()
        || (call.tag.is_some() && call.peer.is_none())
        || call.role > 1
        || !call.password.is_some_and(|p| p.iter().all(|b| ALPHABET.contains(b)))
        || call.peer == Some([0; 32])
        || call.peer.is_some_and(|peer| peer[..] == out[..32]);
    if refused {
        fail("success where the header requires a refusal");
    }
    let nonzero = |range: std::ops::Range<usize>| out[range].iter().any(|&b| b != 0);
    if !nonzero(0..32) {
        fail("success with a zero packet");
    }
    if nonzero(32..96) != call.peer.is_some() {
        fail("tag bytes present without a peer packet, or missing with one");
    }
    if nonzero(96..160) != call.tag.is_some() {
        fail("key bytes present without a peer tag, or missing with one");
    }
}

/// Calls twice with different output fill. The first result must keep the
/// header's contract, and the second must equal it: replay depends on that.
pub fn checked(call: &Call) -> (i32, Option<Output>) {
    let first = bridge(call, 0xA5);
    contract(call, first.0, first.1.as_ref());
    let second = bridge(call, 0x5A);
    if first != second {
        broke(
            "deterministic",
            format_args!("{first:?} then {second:?} for {call:?}"),
        );
    }
    first
}
