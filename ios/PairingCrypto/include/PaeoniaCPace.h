#ifndef PAEONIA_CPACE_H
#define PAEONIA_CPACE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* All buffers are byte-aligned. The output must be writable and separate from inputs.
 * Role 0 joins, role 1 invites. Pass six canonical ASCII invite characters.
 * Supply a fresh random64 per attempt, retained for exact replay only. Bind context32,
 * session16, and a single peer packet per attempt before disclosing a confirmation.
 * Pass NULL for a missing packet or tag. Never pass a tag without a packet.
 * On success (1), out160 holds our packet [0,32), our tag [32,96) if given a packet,
 * and the verified shared key [96,160) ONLY if given a valid tag. Other bytes are zero.
 * On failure (0), the entire output is zero. A packet or a tag alone grants no trust.
 */
int32_t paeonia_cpace_v1(uint8_t role, const uint8_t * _Nonnull context32,
                         const uint8_t * _Nonnull password6, const uint8_t * _Nonnull session16,
                         const uint8_t * _Nonnull random64, const uint8_t * _Nullable peer32,
                         const uint8_t * _Nullable tag64, uint8_t * _Nonnull out160);

#ifdef __cplusplus
}
#endif
#endif
