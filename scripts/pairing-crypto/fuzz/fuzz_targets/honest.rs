//! Honest exchanges in both role directions. The bridge and the model each face
//! unmodified upstream CPace; the bridge also faces itself. Upstream draws its
//! own randomness, so this target is not deterministic across runs.
#![no_main]

use libfuzzer_sys::fuzz_target;
use paeonia_cpace_fuzz::model::{self, Model};
use paeonia_cpace_fuzz::{Engine, Input, Party, bridge, broke, normalize};
use upstream::{CPace, ChannelIdentifier, NoAD, SessionAD};

/// One side of the exchange: given the peer packet and tag, return result,
/// packet, own tag and key in the bridge's output layout.
trait Side {
    fn run(&self, party: &Party, peer: Option<[u8; 32]>, tag: Option<[u8; 64]>) -> (i32, [u8; 160]);
}

struct Bridge;
impl Side for Bridge {
    fn run(&self, party: &Party, peer: Option<[u8; 32]>, tag: Option<[u8; 64]>) -> (i32, [u8; 160]) {
        let (result, out) = bridge(&party.call(peer, tag), 0xA5);
        (result, out.unwrap())
    }
}

impl Side for Model {
    fn run(&self, party: &Party, peer: Option<[u8; 32]>, tag: Option<[u8; 64]>) -> (i32, [u8; 160]) {
        model::output(&party.call(peer, tag)).map_or((0, [0; 160]), |out| (1, out))
    }
}

fn check(name: &str, side: &impl Side, me: &Party, row: &[u8; 6]) {
    let same = me.password == *row;
    let channel = ChannelIdentifier {
        id_a: b"paeonia.cpace.v1.joiner",
        id_b: b"paeonia.cpace.v1.inviter",
        extra_context: &[&me.context],
    };
    let fail = |what: &str| -> ! {
        broke("upstream", format_args!("{name} as role {}: {what}; rows {:?} {:?}", me.role, me.password, row))
    };
    let (result, offer) = side.run(me, None, None);
    if result != 1 {
        fail("no packet for valid inputs");
    }
    let packet: [u8; 32] = offer[..32].try_into().unwrap();
    let (peer_packet, peer_tag, theirs) = if me.role == 0 {
        let message = SessionAD { session_id: me.session };
        let message = upstream::NetworkEncoder::network_encode_with(&message, &packet);
        let (processed, ad) = CPace::responder_process_message::<SessionAD>(message).unwrap();
        assert_eq!(ad.session_id, me.session);
        let responder = CPace::new(&me.session, row, &channel, &NoAD {}).unwrap();
        let negotiation = processed.finish(responder).unwrap_or_else(|_| fail("upstream refused our packet"));
        let own: [u8; 32] = negotiation.own_message().try_into().unwrap();
        (own, negotiation.tag(), negotiation)
    } else {
        let initiator = CPace::new(&me.session, row, &channel, &SessionAD { session_id: me.session }).unwrap();
        let own: [u8; 32] = initiator.message()[16..].try_into().unwrap();
        let (negotiation, _) = initiator
            .initiator_process_message::<NoAD>(packet.to_vec())
            .unwrap_or_else(|_| fail("upstream refused our packet"));
        (own, negotiation.tag(), negotiation)
    };
    let (result, reply) = side.run(me, Some(peer_packet), None);
    if result != 1 || reply[..32] != packet {
        fail("no reply to an honest packet");
    }
    let (result, confirmed) = side.run(me, Some(peer_packet), Some(peer_tag));
    let accepted = theirs.verify_tag(&reply[32..96]);
    let upstream_accepted = accepted.is_ok();
    match (same, result, accepted) {
        (true, 1, Ok(key)) if confirmed[96..] == key && confirmed[..96] == reply[..96] => {}
        (false, 0, Err(_)) => {}
        _ => fail(&format!("rows match: {same}, result {result}, upstream accepted our tag: {upstream_accepted}")),
    }
}

/// The weaker oracle: two bridge calls, one per role.
fn bridge_pair(joiner: &Party, inviter: &Party) {
    let same = joiner.password == inviter.password;
    let fail = |what: &str| -> ! {
        broke("bridge-pair", format_args!("{what}; rows {:?} {:?}", joiner.password, inviter.password))
    };
    let offer = Bridge.run(joiner, None, None).1;
    let offer: [u8; 32] = offer[..32].try_into().unwrap();
    let (result, reply) = Bridge.run(inviter, Some(offer), None);
    if offer == reply[..32] || Model.packet(inviter) == Some(offer) {
        return; // Equal randomness and rows: the reflection refusal applies.
    }
    if result != 1 {
        fail("inviter refused an honest offer");
    }
    let packet: [u8; 32] = reply[..32].try_into().unwrap();
    let tag: [u8; 64] = reply[32..96].try_into().unwrap();
    let (joined, confirmation) = Bridge.run(joiner, Some(packet), Some(tag));
    let joiner_tag: [u8; 64] = Bridge.run(joiner, Some(packet), None).1[32..96].try_into().unwrap();
    let (invited, verified) = Bridge.run(inviter, Some(offer), Some(joiner_tag));
    let agree = joined == 1 && invited == 1 && confirmation[96..] == verified[96..];
    if same != agree || (joined | invited != 0 && !agree) {
        fail(&format!("joiner {joined}, inviter {invited}"));
    }
}

fuzz_target!(|data: &[u8]| {
    let input = Input::decode(data);
    let mut me = input.me();
    me.role &= 1;
    me.password = normalize(&me.password);
    let mut other = input.honest_peer();
    if model::packet(&me).is_none() || model::packet(&other).is_none() {
        return; // A random value that reduces to zero; differential covers it.
    }
    let row = other.password;
    check("bridge", &Bridge, &me, &row);
    check("model", &Model, &me, &row);
    other.role = 1;
    let mut joiner = me.clone();
    joiner.role = 0;
    bridge_pair(&joiner, &other);
});
