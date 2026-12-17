//! What the bridge must return for any call, computed without its code or its
//! dependencies: libsodium for ristretto255 and RustCrypto for SHA-512 and HMAC.
//! It follows CPace draft 06 with upstream's transcript choices (a hashed channel
//! identifier, the session ID as the joiner's associated data), and the
//! `honest` target checks it against unmodified upstream on every input.

use crate::{Call, Output, Party};
use hmac::{Hmac, Mac};
use sha2::{Digest, Sha512};
use std::sync::Once;

#[link(name = "sodium")]
unsafe extern "C" {
    fn sodium_init() -> i32;
    fn crypto_core_ristretto255_from_hash(p: *mut u8, r: *const u8) -> i32;
    fn crypto_core_ristretto255_scalar_reduce(r: *mut u8, s: *const u8);
    fn crypto_scalarmult_ristretto255(q: *mut u8, n: *const u8, p: *const u8) -> i32;
}

const JOINER: &[u8] = b"paeonia.cpace.v1.joiner";
const INVITER: &[u8] = b"paeonia.cpace.v1.inviter";

fn init() {
    static ONCE: Once = Once::new();
    ONCE.call_once(|| assert!(unsafe { sodium_init() } >= 0));
}

/// Crockford base32 upper case: digits and letters other than I, L, O and U.
pub fn canonical(password: &[u8; 6]) -> bool {
    password
        .iter()
        .all(|&b| b.is_ascii_digit() || (b.is_ascii_uppercase() && !b"ILOU".contains(&b)))
}

/// prepend_len from the draft. Every field here is shorter than 128 bytes.
fn lv(hash: &mut Sha512, bytes: &[u8]) {
    assert!(bytes.len() < 128);
    hash.update([bytes.len() as u8]);
    hash.update(bytes);
}

fn generator(party: &Party) -> [u8; 32] {
    let mut ci = Sha512::new();
    lv(&mut ci, JOINER);
    lv(&mut ci, INVITER);
    lv(&mut ci, &party.context);
    let ci = ci.finalize();

    const DSI: &[u8] = b"CPaceRistretto255";
    let zero_pad = 128 - 1 - (1 + party.password.len()) - (1 + DSI.len());
    let mut hash = Sha512::new();
    lv(&mut hash, DSI);
    lv(&mut hash, &party.password);
    lv(&mut hash, &vec![0; zero_pad]);
    lv(&mut hash, &ci);
    lv(&mut hash, &party.session);
    let mut point = [0u8; 32];
    assert_eq!(unsafe { crypto_core_ristretto255_from_hash(point.as_mut_ptr(), hash.finalize().as_ptr()) }, 0);
    point
}

fn scalar(party: &Party) -> [u8; 32] {
    let mut scalar = [0u8; 32];
    unsafe { crypto_core_ristretto255_scalar_reduce(scalar.as_mut_ptr(), party.random.as_ptr()) };
    scalar
}

/// RFC 9496: s is a non-negative field element below p. libsodium 1.0.18
/// ignores bit 255 here, so the range is checked first.
fn canonical_encoding(point: &[u8; 32]) -> bool {
    let mut p = [0xff; 32];
    p[0] = 0xed;
    p[31] = 0x7f;
    point[0] & 1 == 0 && point.iter().rev().lt(p.iter().rev())
}

/// libsodium refuses other invalid encodings and an identity result.
fn multiply(scalar: &[u8; 32], point: &[u8; 32]) -> Option<[u8; 32]> {
    if !canonical_encoding(point) {
        return None;
    }
    let mut result = [0u8; 32];
    (unsafe { crypto_scalarmult_ristretto255(result.as_mut_ptr(), scalar.as_ptr(), point.as_ptr()) } == 0)
        .then_some(result)
}

/// The packet, or `None` when the bridge must refuse to make one.
pub fn packet(party: &Party) -> Option<[u8; 32]> {
    init();
    if party.role > 1 || !canonical(&party.password) {
        return None;
    }
    multiply(&scalar(party), &generator(party))
}

pub struct Exchange {
    pub packet: [u8; 32],
    pub tag: [u8; 64],
    pub peer_tag: [u8; 64],
    pub key: [u8; 64],
}

fn hmac(key: &[u8], message: &[u8]) -> [u8; 64] {
    let mut mac = Hmac::<Sha512>::new_from_slice(key).unwrap();
    mac.update(message);
    mac.finalize().into_bytes().into()
}

pub fn exchange(party: &Party, peer: [u8; 32]) -> Option<Exchange> {
    let packet = packet(party)?;
    // Bridge policy beyond CPace: a reflected packet is refused.
    if peer == packet {
        return None;
    }
    let k = multiply(&scalar(party), &peer)?;
    let with_session = |point: &[u8; 32]| [&party.session[..], point].concat();
    let (own, other) = if party.role == 0 {
        (with_session(&packet), peer.to_vec())
    } else {
        (packet.to_vec(), with_session(&peer))
    };
    let (a, b) = if party.role == 0 { (&own, &other) } else { (&other, &own) };
    let mut isk = Sha512::new();
    lv(&mut isk, b"CPaceRistretto255_ISK");
    lv(&mut isk, &party.session);
    lv(&mut isk, &k);
    isk.update(a);
    isk.update(b);
    let key: [u8; 64] = isk.finalize().into();
    let mac_key = Sha512::new().chain_update(b"CPaceMac").chain_update(key).finalize();
    Some(Exchange {
        packet,
        tag: hmac(&mac_key, &own),
        peer_tag: hmac(&mac_key, &other),
        key,
    })
}

/// The output the header requires for this call, or `None` for a refusal.
pub fn output(call: &Call) -> Option<Output> {
    if !call.out {
        return None;
    }
    let party = Party {
        role: call.role,
        context: call.context?,
        password: call.password?,
        session: call.session?,
        random: call.random?,
    };
    if call.tag.is_some() && call.peer.is_none() {
        return None;
    }
    let mut out = [0u8; 160];
    let Some(peer) = call.peer else {
        out[..32].copy_from_slice(&packet(&party)?);
        return Some(out);
    };
    let exchange = exchange(&party, peer)?;
    out[..32].copy_from_slice(&exchange.packet);
    out[32..96].copy_from_slice(&exchange.tag);
    if let Some(tag) = call.tag {
        if tag != exchange.peer_tag {
            return None;
        }
        out[96..].copy_from_slice(&exchange.key);
    }
    Some(out)
}

pub struct Model;

impl crate::Engine for Model {
    fn packet(&self, party: &Party) -> Option<[u8; 32]> {
        packet(party)
    }

    fn tag(&self, party: &Party, peer: [u8; 32]) -> Option<[u8; 64]> {
        exchange(party, peer).map(|e| e.tag)
    }
}
