// Built as an example against the unmodified pinned upstream source. This
// catches a transcript mismatch that two copies of our bridge would share.
use pake_cpace::{CPace, ChannelIdentifier, NetworkEncoder, NoAD, SessionAD};
use std::ptr;

#[link(name = "PaeoniaCPace", kind = "static")]
extern "C" {
    fn paeonia_cpace_v1(
        role: u8,
        context: *const u8,
        password: *const u8,
        session: *const u8,
        random: *const u8,
        peer: *const u8,
        tag: *const u8,
        output: *mut u8,
    ) -> i32;
}

const SESSION: [u8; 16] = [27; 16];
const PASSWORD: &[u8; 6] = b"AMTZ90";
const CONTEXT: [u8; 32] = [10; 32];

fn bridge(role: u8, peer: Option<&[u8]>, tag: Option<&[u8; 64]>) -> [u8; 160] {
    let mut bytes = [0; 160];
    let seed = [role + 23; 64];
    let packet = peer.map_or(ptr::null(), |p| {
        assert_eq!(p.len(), 32);
        p.as_ptr()
    });
    let mac = tag.map_or(ptr::null(), |t| t.as_ptr());
    let ok = unsafe {
        paeonia_cpace_v1(
            role,
            CONTEXT.as_ptr(),
            PASSWORD.as_ptr(),
            SESSION.as_ptr(),
            seed.as_ptr(),
            packet,
            mac,
            bytes.as_mut_ptr(),
        )
    };
    assert_eq!(ok, 1);
    bytes
}

fn main() {
    let channel = ChannelIdentifier {
        id_a: b"paeonia.cpace.v1.joiner",
        id_b: b"paeonia.cpace.v1.inviter",
        extra_context: &[&CONTEXT],
    };
    let ad = SessionAD {
        session_id: SESSION,
    };

    let joiner = CPace::new(&SESSION, PASSWORD, &channel, &ad).unwrap();
    let inviter = bridge(1, Some(&joiner.message()[16..]), None);
    let (exchange, _) = joiner
        .initiator_process_message::<NoAD>(inviter[..32].to_vec())
        .unwrap();
    let result = bridge(
        1,
        Some(&exchange.own_message()[16..]),
        Some(&exchange.tag()),
    );
    let verified = exchange.verify_tag(&inviter[32..96]).unwrap();
    assert!(verified == result[96..]);

    let offer = bridge(0, None, None);
    let packet = ad.network_encode_with(offer.first_chunk().unwrap());
    let (received, _) = CPace::responder_process_message::<SessionAD>(packet).unwrap();
    let responder = CPace::new(&SESSION, PASSWORD, &channel, &NoAD {}).unwrap();
    let exchange = received.finish(responder).unwrap();
    let result = bridge(0, Some(exchange.own_message()), Some(&exchange.tag()));
    let verified = exchange.verify_tag(&result[32..96]).unwrap();
    assert!(verified == result[96..]);
    println!("Both bridge roles agree with unmodified upstream CPace");
}
