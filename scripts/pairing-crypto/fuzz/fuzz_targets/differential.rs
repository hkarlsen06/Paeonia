//! Every byte the bridge returns, against the independent model.
#![no_main]

use libfuzzer_sys::fuzz_target;
use paeonia_cpace_fuzz::model::{self, Model};
use paeonia_cpace_fuzz::{Input, broke, checked, hex};

fuzz_target!(|data: &[u8]| {
    let input = Input::decode(data);
    let call = input.call(&Model);
    if let Some(path) = std::env::var_os("PAEONIA_RESOLVED") {
        use std::io::Write;
        let mut file = std::fs::OpenOptions::new().append(true).create(true).open(path).unwrap();
        file.write_all(&call.resolved(&input)).unwrap();
    }
    let (result, out) = checked(&call);

    let expected = model::output(&call);
    if result != i32::from(expected.is_some()) || (out.is_some() && out != Some(expected.unwrap_or([0; 160]))) {
        broke(
            "model",
            format_args!(
                "bridge {result} {}, model {}, call {call:?}",
                out.map_or("NULL".into(), |o| hex(&o)),
                expected.map_or("refusal".into(), |o| hex(&o)),
            ),
        );
    }

    // The honest peer's own view of the same exchange.
    if input.honest_confirmation() && call == input.me().call(call.peer, call.tag) {
        let me = input.me();
        let peer = input.honest_peer();
        let usable = model::packet(&me).is_some() && model::packet(&peer).is_some();
        let Some(out) = out.filter(|_| usable) else { return };
        let Some(theirs) = model::exchange(&peer, out[..32].try_into().unwrap()) else { return };
        let agree = result == 1 && out[96..] == theirs.key && out[32..96] == theirs.peer_tag;
        if (me.password == peer.password) != agree {
            broke(
                "rows",
                format_args!("rows {:?} and {:?} gave result {result}", me.password, peer.password),
            );
        }
    }
});
