#include "PaeoniaCPace.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

/* Synthetic fixtures. Exercise the exact C ABI and validate zero output on failure. */
typedef struct {
    uint8_t role, context[32], password[6], session[16], random[64];
} Attempt;

typedef struct {
    uint8_t packet[32], tag[64], key[64];
} Output;

_Static_assert(sizeof(Output) == 160, "C ABI");
static const Output zero = {0};

static Output run(Attempt input, const uint8_t *peer, const uint8_t *tag, int expected) {
    Output out;
    memset(&out, 0x7F, sizeof(out));
    int success = paeonia_cpace_v1(input.role, input.context, input.password,
                                   input.session, input.random, peer, tag, (uint8_t *)&out);
    assert(success == expected);
    if (!expected) {
        assert(!memcmp(&out, &zero, sizeof(out)));
    } else {
        assert(memcmp(out.packet, zero.packet, sizeof(out.packet)));
        assert(!!memcmp(out.tag, zero.tag, sizeof(out.tag)) == !!peer);
        assert(!!memcmp(out.key, zero.key, sizeof(out.key)) == !!tag);
    }
    return out;
}

int main(void) {
    Attempt join = {0, {2}, {'A','B','C','2','3','4'}, {4}, {5}};
    Attempt invite = {1, {2}, {'A','B','C','2','3','4'}, {4}, {6}};
    Output a = run(join, NULL, NULL, 1);
    Output b = run(invite, a.packet, NULL, 1);
    Output alone = run(invite, NULL, NULL, 1);
    assert(!memcmp(alone.packet, b.packet, 32));
    Output first = run(join, b.packet, b.tag, 1);
    Output second = run(invite, a.packet, first.tag, 1);
    assert(!memcmp(first.key, second.key, 64));
    assert(!memcmp(first.packet, a.packet, 32));
    assert(!memcmp(second.tag, b.tag, 64));
    Output repeat = run(join, b.packet, b.tag, 1);
    assert(!memcmp(&repeat, &first, sizeof(repeat)));

    for (int role = 0; role <= 1; role++) {
        Attempt me = role ? invite : join;
        Output mine = role ? second : first;
        Output other = role ? first : second;
        run(me, mine.packet, NULL, 0);
        run(me, zero.packet, NULL, 0);
        run(me, NULL, other.tag, 0);
        run(me, other.packet, mine.tag, 0);
        run(me, other.packet, zero.tag, 0);

        Attempt bad = me;
        bad.role = 2;
        run(bad, NULL, NULL, 0);
        bad = me;
        bad.role ^= 1;
        run(bad, other.packet, other.tag, 0);
        bad = me;
        bad.context[31] ^= 1;
        run(bad, other.packet, other.tag, 0);
        bad = me;
        bad.session[15] ^= 1;
        run(bad, other.packet, other.tag, 0);
        bad = me;
        bad.random[63] ^= 1;
        run(bad, other.packet, other.tag, 0);
        memset(bad.random, 0, sizeof(bad.random));
        run(bad, NULL, NULL, 0);
        bad = me;
        bad.password[4] = 'Z';
        run(bad, other.packet, other.tag, 0);
        bad.password[4] = 'U'; /* Not in the invite alphabet. */
        run(bad, NULL, NULL, 0);
        /* Every character outside the 32-symbol alphabet, including the
         * look-alikes the editor folds, lowercase, NUL and high bytes. */
        const uint8_t refused[] = {'I', 'L', 'O', 'U', 'a', 'z', '0' - 1, 'Z' + 1, 0, 0x80, 0xff};
        for (size_t i = 0; i < sizeof(refused); i++) {
            bad = me;
            bad.password[0] = refused[i];
            run(bad, NULL, NULL, 0);
        }
        bad = me;
        bad.role = 0xff;
        run(bad, other.packet, other.tag, 0);
        /* A non-canonical encoding of the peer's own point (negative), and p itself. */
        Output odd = other;
        odd.packet[0] |= 1;
        run(me, odd.packet, NULL, 0);
        run(me, odd.packet, odd.tag, 0);
        memset(odd.packet, 0xff, 32);
        odd.packet[0] = 0xed;
        odd.packet[31] = 0x7f;
        run(me, odd.packet, NULL, 0);
        run(me, zero.packet, other.tag, 0);
        other.tag[63] ^= 1;
        run(me, other.packet, other.tag, 0);
        memset(other.packet, 0xff, 32);
        run(me, other.packet, NULL, 0);
    }

    /* NULL for a required buffer refuses without reading the others. A NULL
     * output cannot be written, so only the status is observable. */
    Output out;
    memset(&out, 0x7F, sizeof(out));
    const uint8_t *buffers[4] = {join.context, join.password, join.session, join.random};
    for (int missing = 0; missing < 4; missing++) {
        const uint8_t *in[4];
        memcpy(in, buffers, sizeof(in));
        in[missing] = NULL;
        memset(&out, 0x7F, sizeof(out));
        assert(paeonia_cpace_v1(0, in[0], in[1], in[2], in[3], b.packet, b.tag, (uint8_t *)&out) == 0);
        assert(!memcmp(&out, &zero, sizeof(out)));
    }
    uint8_t *volatile nowhere = NULL; /* The header forbids this; the bridge still refuses it. */
    assert(paeonia_cpace_v1(0, join.context, join.password, join.session, join.random, b.packet, b.tag, nowhere) == 0);
    puts("C bridge passed both roles, confirmations, replays and refusal cases");
    return 0;
}
