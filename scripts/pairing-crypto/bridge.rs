#![no_std]

use core::alloc::{GlobalAlloc, Layout};
use core::ptr;
use pake_cpace::{CPace, ChannelIdentifier, NetworkEncoder, NoAD, SessionAD};
use zeroize::{Zeroize, Zeroizing};

// CPace allocates its public packets. Link just Darwin's allocator, keeping the
// Rust standard library and panic machinery out of the app and its extensions.
struct Darwin;
#[global_allocator]
static ALLOCATOR: Darwin = Darwin;

unsafe impl GlobalAlloc for Darwin {
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        let mut result = ptr::null_mut();
        let alignment = layout.align().max(size_of::<*mut u8>());
        // SAFETY: alignment is a power of two and at least sizeof(void *); the
        // nonzero layout and its size are guaranteed by GlobalAlloc callers.
        if unsafe { libc::posix_memalign(&mut result, alignment, layout.size()) } != 0 {
            return ptr::null_mut();
        }
        result.cast()
    }

    unsafe fn dealloc(&self, ptr: *mut u8, _: Layout) {
        // SAFETY: all allocations above are compatible with free.
        unsafe { libc::free(ptr.cast()) }
    }
}

#[panic_handler]
fn panic(_: &core::panic::PanicInfo) -> ! {
    // No unwinding or formatting across FFI. Invalid input is handled below.
    unsafe { libc::abort() }
}

struct Exchange<'a> {
    role: u8,
    context: &'a [u8; 32],
    password: &'a [u8; 6],
    session: &'a [u8; 16],
    random: &'a [u8; 64],
    peer: Option<&'a [u8; 32]>,
    tag: Option<&'a [u8; 64]>,
}

impl Exchange<'_> {
    fn run(self, result: &mut [u8; 160]) -> Option<()> {
        if self.tag.is_some() && self.peer.is_none() {
            return None;
        }
        const ALPHABET: &[u8] = b"0123456789ABCDEFGHJKMNPQRSTVWXYZ";
        if !self.password.iter().all(|byte| ALPHABET.contains(byte)) {
            return None;
        }

        let identities = ChannelIdentifier {
            id_a: b"paeonia.cpace.v1.joiner",
            id_b: b"paeonia.cpace.v1.inviter",
            extra_context: &[self.context],
        };
        let header = SessionAD {
            session_id: *self.session,
        };
        let session = match self.role {
            0 => CPace::new_with_random(
                self.session,
                self.password,
                &identities,
                &header,
                self.random,
            ),
            1 => CPace::new_with_random(
                self.session,
                self.password,
                &identities,
                &NoAD {},
                self.random,
            ),
            _ => return None,
        }
        .ok()?;

        let own = session.message().last_chunk::<32>()?;
        if own == &[0; 32] {
            return None;
        }
        result[..32].copy_from_slice(own);
        let Some(peer) = self.peer else {
            return Some(());
        };
        if own == peer || peer == &[0; 32] {
            return None;
        }
        // SessionAD occurs exactly once in the CPace transcript. Only the
        // 32-byte point travels here because both sides already have the ID.
        let mut exchange = if self.role == 0 {
            session
                .initiator_process_message::<NoAD>(peer.to_vec())
                .ok()?
                .0
        } else {
            let packet = header.network_encode_with(peer);
            CPace::responder_process_message::<SessionAD>(packet)
                .ok()?
                .0
                .finish(session)
                .ok()?
        };
        result[32..96].copy_from_slice(&exchange.tag());
        if let Some(tag) = self.tag {
            let key = Zeroizing::new(exchange.verify_tag(tag).ok()?);
            result[96..].copy_from_slice(&key[..]);
        } else {
            exchange.isk.zeroize();
        }
        Some(())
    }
}

/// # Safety
/// A non-null buffer must supply the byte count in its name. The output must be
/// writable, distinct from all inputs and valid for the duration of this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn paeonia_cpace_v1(
    role: u8,
    context32: *const u8,
    password6: *const u8,
    session16: *const u8,
    random64: *const u8,
    peer32: *const u8,
    tag64: *const u8,
    out160: *mut u8,
) -> i32 {
    // SAFETY: C callers supply byte-aligned, fixed-size buffers as above.
    let Some(out) = (unsafe { out160.cast::<[u8; 160]>().as_mut() }) else {
        return 0;
    };
    out.fill(0);
    let mut scratch = Zeroizing::new([0u8; 160]);
    // SAFETY: null inputs become None. No input can alias the output.
    let success = (|| unsafe {
        Exchange {
            role,
            context: context32.cast::<[u8; 32]>().as_ref()?,
            password: password6.cast::<[u8; 6]>().as_ref()?,
            session: session16.cast::<[u8; 16]>().as_ref()?,
            random: random64.cast::<[u8; 64]>().as_ref()?,
            peer: peer32.cast::<[u8; 32]>().as_ref(),
            tag: tag64.cast::<[u8; 64]>().as_ref(),
        }
        .run(&mut scratch)
    })();
    if success.is_some() {
        out.copy_from_slice(&scratch[..]);
        return 1;
    }
    0
}
