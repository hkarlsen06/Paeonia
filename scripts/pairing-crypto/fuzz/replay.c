/* The `contract` fuzz target, and with -DREPLAY_MAIN the corpus replay that
 * scripts/pairing-crypto/check runs on the Mac. It decodes the input format in
 * src/lib.rs and judges only the header's promises. A second bridge call plays
 * the honest peer: a weaker oracle than the model in the Rust targets. */
#include "PaeoniaCPace.h"
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { INPUT_SIZE = 288 };
static const char alphabet[] = "0123456789ABCDEFGHJKMNPQRSTVWXYZ";

typedef struct {
    uint8_t role, context[32], password[6], session[16], random[64];
} Party;

typedef struct {
    uint8_t role, nulls, peer_mode, tag_mode;
    Party me, peer_party;
    uint8_t peer[32], tag[64];
} Input;

typedef struct {
    int result;
    uint8_t out[160];
} Result;

static const char *current;
static bool broken;
static int keys[2];

static bool expect(bool condition, const char *property, const char *detail) {
    if (condition) return true;
    fprintf(stderr, "PROPERTY %s: %s (%s)\n", property, detail, current);
    broken = true;
#ifndef REPLAY_MAIN
    abort();
#endif
    return false;
}

/* Keeps alphabet bytes and maps any other byte to alphabet[byte & 31]. */
static uint8_t normalize(uint8_t byte) {
    return byte && memchr(alphabet, byte, 32) ? byte : (uint8_t)alphabet[byte & 31];
}

static Input decode(const uint8_t *data, size_t size) {
    uint8_t b[INPUT_SIZE] = {0};
    memcpy(b, data, size < INPUT_SIZE ? size : INPUT_SIZE);
    Input in;
    in.role = b[0];
    in.nulls = b[1];
    in.peer_mode = b[2] & 3;
    in.tag_mode = b[3] & 3;
    in.me.role = b[0];
    memcpy(in.me.context, b + 4, 32);
    memcpy(in.me.password, b + 36, 6);
    memcpy(in.me.session, b + 42, 16);
    memcpy(in.me.random, b + 58, 64);
    memcpy(in.peer, b + 122, 32);
    memcpy(in.tag, b + 154, 64);
    in.peer_party = in.me;
    in.peer_party.role = (b[0] & 1) ^ 1;
    memcpy(in.peer_party.random, b + 218, 64);
    for (int i = 0; i < 6; i++) in.peer_party.password[i] = normalize(b[282 + i]);
    return in;
}

static uint8_t *copy(const uint8_t *bytes, size_t size) {
    if (!bytes) return NULL;
    uint8_t *heap = malloc(size);
    if (!heap) abort();
    memcpy(heap, bytes, size);
    return heap;
}

/* Each buffer gets its own exact-size allocation so AddressSanitizer catches overreads. */
static Result call(uint8_t role, const uint8_t *context, const uint8_t *password, const uint8_t *session,
                   const uint8_t *random, const uint8_t *peer, const uint8_t *tag, bool out, uint8_t fill) {
    const uint8_t *inputs[6] = {context, password, session, random, peer, tag};
    static const size_t sizes[6] = {32, 6, 16, 64, 32, 64};
    uint8_t *heap[6];
    for (int i = 0; i < 6; i++) heap[i] = copy(inputs[i], sizes[i]);
    uint8_t *buffer = out ? malloc(160) : NULL;
    if (out && !buffer) abort();
    if (buffer) memset(buffer, fill, 160);
    Result r = {0, {0}};
    r.result = paeonia_cpace_v1(role, heap[0], heap[1], heap[2], heap[3], heap[4], heap[5], buffer);
    for (int i = 0; i < 6; i++) {
        expect(!heap[i] || !memcmp(heap[i], inputs[i], sizes[i]), "inputs-unchanged", "the bridge wrote to an input");
        free(heap[i]);
    }
    if (buffer) memcpy(r.out, buffer, 160);
    free(buffer);
    return r;
}

static Result party(const Party *p, const uint8_t *peer, const uint8_t *tag) {
    return call(p->role, p->context, p->password, p->session, p->random, peer, tag, true, 0xA5);
}

static bool zero(const uint8_t *bytes, size_t size) {
    for (size_t i = 0; i < size; i++)
        if (bytes[i]) return false;
    return true;
}

static void mask(uint8_t *bytes, const uint8_t *with, size_t size) {
    for (size_t i = 0; i < size; i++) bytes[i] ^= with[i];
}

static bool canonical(const uint8_t password[6]) {
    for (int i = 0; i < 6; i++)
        if (!memchr(alphabet, password[i], 32)) return false;
    return true;
}

/* Whether random64 reduces to zero modulo the group order: the only reason an
 * honest party with a valid row and role has no packet. */
static bool zero_scalar(const uint8_t random[64]) {
    static const uint8_t order[33] = {0xed, 0xd3, 0xf5, 0x5c, 0x1a, 0x63, 0x12, 0x58, 0xd6, 0x9c, 0xf7,
                                      0xa2, 0xde, 0xf9, 0xde, 0x14, [31] = 0x10};
    uint8_t rest[33] = {0};
    for (int bit = 511; bit >= 0; bit--) {
        int carry = (random[bit / 8] >> (bit % 8)) & 1;
        for (int i = 0; i < 33; i++) {
            int shifted = rest[i] << 1 | carry;
            rest[i] = (uint8_t)shifted;
            carry = shifted >> 8;
        }
        int i = 32;
        while (i > 0 && rest[i] == order[i]) i--;
        if (rest[i] < order[i]) continue;
        int borrow = 0;
        for (i = 0; i < 33; i++) {
            int difference = rest[i] - order[i] - borrow;
            borrow = difference < 0;
            rest[i] = (uint8_t)(difference + (borrow << 8));
        }
    }
    return zero(rest, 33);
}

static void honest_pair(const Input *in);

static void check_one(const uint8_t *data, size_t size) {
    Input in = decode(data, size);
    /* The arguments, built as src/lib.rs Input::call builds them. */
    uint8_t own[32], honest[32], peer[32], tag[64];
    memcpy(own, party(&in.me, NULL, NULL).out, 32);
    memcpy(honest, party(&in.peer_party, NULL, NULL).out, 32);
    switch (in.peer_mode) {
        case 1: memcpy(peer, in.peer, 32); break;
        case 2: memcpy(peer, honest, 32); mask(peer, in.peer, 32); break;
        case 3: memcpy(peer, own, 32); mask(peer, in.peer, 32); break;
        default: memset(peer, 0, 32);
    }
    uint8_t honest_tag[64];
    memcpy(honest_tag, party(&in.peer_party, own, NULL).out + 32, 64);
    switch (in.tag_mode) {
        case 1: memcpy(tag, in.tag, 64); break;
        case 2: memcpy(tag, honest_tag, 64); mask(tag, in.tag, 64); break;
        case 3: memcpy(tag, party(&in.me, peer, NULL).out + 32, 64); mask(tag, in.tag, 64); break;
        default: memset(tag, 0, 64);
    }
    bool has_peer = in.peer_mode != 0, has_tag = in.tag_mode != 0, has_out = !(in.nulls & 16);
    const Party *me = &in.me;
    #define ARGS(fill) me->role, in.nulls & 1 ? NULL : me->context, in.nulls & 2 ? NULL : me->password, \
        in.nulls & 4 ? NULL : me->session, in.nulls & 8 ? NULL : me->random, has_peer ? peer : NULL, \
        has_tag ? tag : NULL, has_out, fill
    Result first = call(ARGS(0xA5));
    const uint8_t *out = first.out;
    if (!expect(first.result == 0 || first.result == 1, "contract", "result is neither 0 nor 1")) return;
    if (!has_out && !expect(first.result == 0, "contract", "success without an output buffer")) return;
    if (has_out && first.result == 0 && !expect(zero(out, 160), "contract", "failure left nonzero output")) return;
    Result second = call(ARGS(0x5A));
    #undef ARGS
    if (!expect(first.result == second.result && !memcmp(first.out, second.out, 160), "deterministic",
                "two identical calls differ")) return;
    if (has_out && first.result == 1 && has_tag && me->role <= 1) keys[me->role]++;
    if (has_out && first.result == 1) {
        bool refused = (in.nulls & 15) || (has_tag && !has_peer) || me->role > 1 || !canonical(me->password) ||
                       (has_peer && (zero(peer, 32) || !memcmp(peer, out, 32)));
        if (!expect(!refused, "contract", "success where the header requires a refusal")) return;
        if (!expect(!zero(out, 32), "contract", "success with a zero packet")) return;
        if (!expect(zero(out + 32, 64) != has_peer, "contract", "tag bytes do not match the peer packet")) return;
        if (!expect(zero(out + 96, 64) != has_tag, "contract", "key bytes do not match the peer tag")) return;
        /* Nobody but the honest peer can make a valid tag. */
        if (has_tag) {
            bool genuine = !memcmp(peer, honest, 32) && !memcmp(tag, honest_tag, 64);
            if (!expect(genuine, "valid-tag", "key released for a tag the honest peer did not make")) return;
            Result theirs = party(&in.peer_party, out, out + 32);
            if (!expect(theirs.result == 1 && !memcmp(theirs.out + 96, out + 96, 64), "valid-tag",
                        "the honest peer does not hold the same key")) return;
        }
    }
    /* With both rows valid, the honest peer's confirmation succeeds exactly when the rows match. */
    if (in.peer_mode == 2 && in.tag_mode == 2 && zero(in.peer, 32) && zero(in.tag, 64) && !(in.nulls & 31) &&
        me->role <= 1 && canonical(me->password) && !zero(own, 32) && !zero(honest, 32) && memcmp(own, honest, 32)) {
        bool same = !memcmp(me->password, in.peer_party.password, 6);
        if (!expect(first.result == same, "rows", "matching rows must agree and different rows must fail")) return;
    }
    honest_pair(&in);
}

/* Bridge against bridge with valid rows, whatever the input's flags. */
static void honest_pair(const Input *in) {
    Party joiner = in->me, inviter = in->peer_party;
    joiner.role = 0;
    inviter.role = 1;
    for (int i = 0; i < 6; i++) joiner.password[i] = normalize(joiner.password[i]);
    Result offer = party(&joiner, NULL, NULL), reply = party(&inviter, offer.out, NULL);
    Result alone = party(&inviter, NULL, NULL);
    if (!expect(zero(offer.out, 32) == zero_scalar(joiner.random) && zero(alone.out, 32) == zero_scalar(inviter.random),
                "rows", "an honest party refused to make a packet, or made one from a zero scalar") ||
        zero(offer.out, 32) || zero(alone.out, 32) || !memcmp(offer.out, alone.out, 32)) {
        return; /* No exchange, or a reflected packet that the inviter must refuse. */
    }
    if (!expect(reply.result == 1, "rows", "the inviter refused an honest offer")) return;
    Result joined = party(&joiner, reply.out, reply.out + 32);
    Result joiner_tag = party(&joiner, reply.out, NULL);
    Result invited = party(&inviter, offer.out, joiner_tag.out + 32);
    bool same = !memcmp(joiner.password, inviter.password, 6);
    bool agree = joined.result == 1 && invited.result == 1 && !memcmp(joined.out + 96, invited.out + 96, 64);
    expect(same ? agree : (joined.result == 0 && invited.result == 0), "rows",
           "matching rows must agree and different rows must fail");
}

#ifdef REPLAY_MAIN
int main(int argc, char **argv) {
    for (int i = 1; i < argc; i++) {
        current = argv[i];
        FILE *file = fopen(argv[i], "rb");
        if (!file) {
            perror(argv[i]);
            return 1;
        }
        uint8_t data[INPUT_SIZE + 1];
        size_t size = fread(data, 1, sizeof(data), file);
        fclose(file);
        check_one(data, size > INPUT_SIZE ? INPUT_SIZE : size);
    }
    if (!keys[0] || !keys[1]) {
        fprintf(stderr, "The corpus never releases a key for role %d, so it misses the honest exchange\n", keys[0] ? 1 : 0);
        return 1;
    }
    if (broken) return 1;
    printf("Replayed %d corpus inputs through the C ABI; %d and %d released a key\n", argc - 1, keys[0], keys[1]);
    return 0;
}
#else
int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size);
int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size) {
    current = "fuzz input";
    check_one(data, size);
    return 0;
}
#endif
