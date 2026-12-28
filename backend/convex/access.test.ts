// @vitest-environment node
import { createHash, generateKeyPairSync, verify } from "node:crypto";
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, test, vi } from "vitest";
import { api } from "./_generated/api";
import { makeChain, removeChains, signJws, type Chain } from "./appleChain.testHelpers";
import { newUuid } from "./lib/ids";
import { seedProducts } from "./storekit.testHelpers";
import { createCouple, createSignedInUser, newTest, rateLimitValue, resetRateLimit, type TestConvex, type TestUser } from "./test.setup";

const NOW = new Date("2026-10-10T12:00:00.000Z");
const day = 86_400_000;
// The test certificates are valid from when they are made, and the clock is set back to NOW, so an
// upload is signed at the real time.
// The test chain is made after this line runs, and a certificate is not valid before it was made.
const SIGNED_AT = Date.now() + 60_000;

let apple: Chain;
let other: Chain;
beforeAll(() => {
  apple = makeChain("access");
  other = makeChain("not-apple");
  vi.spyOn(console, "warn").mockImplementation(() => {});
});
afterAll(removeChains);

const keys = generateKeyPairSync("ec", { namedCurve: "prime256v1" });

function b64url(value: string | Buffer): string {
  return Buffer.from(value).toString("base64url");
}

/** A JWS in Apple's shape. The App Store Server API path decodes it without checking the signature. */
function jws(payload: Record<string, unknown>): string {
  return `${b64url(JSON.stringify({ alg: "ES256" }))}.${b64url(JSON.stringify(payload))}.${b64url("signature")}`;
}

type Fetch = (url: string, init?: RequestInit) => Promise<Response>;
/** Requests to the App Store Server API. Apple's root certificates are served outside it. */
let fetchMock: ReturnType<typeof vi.fn<Fetch>>;

function jsonResponse(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), { status });
}

beforeEach(() => {
  vi.useFakeTimers();
  vi.setSystemTime(NOW);
  vi.stubEnv("APPLE_IAP_KEY_ID", "KEY123");
  vi.stubEnv("APPLE_IAP_ISSUER_ID", "issuer-1");
  vi.stubEnv("APPLE_IAP_PRIVATE_KEY", keys.privateKey.export({ type: "pkcs8", format: "pem" }).toString().replace(/\n/g, "\\n"));
  vi.stubEnv("APPLE_BUNDLE_ID", "no.paeonia.app");
  fetchMock = vi.fn<Fetch>();
  vi.stubGlobal("fetch", (url: string, init?: RequestInit) =>
    url.includes("/certificateauthority/") ? Promise.resolve(new Response(new Uint8Array(apple.rootDer))) : fetchMock(url, init),
  );
});
afterEach(() => {
  vi.useRealTimers();
  vi.unstubAllEnvs();
  vi.unstubAllGlobals();
});

function transactionInfo(token: string | undefined, overrides: Record<string, unknown> = {}) {
  return {
    transactionId: "2000000000001",
    originalTransactionId: "2000000000001",
    bundleId: "no.paeonia.app",
    productId: "no.paeonia.couple",
    purchaseDate: NOW.getTime() - day,
    expiresDate: NOW.getTime() + 30 * day,
    environment: "Sandbox",
    type: "Auto-Renewable Subscription",
    ...(token ? { appAccountToken: token } : {}),
    ...overrides,
  };
}

/** Makes the mocked Apple API answer the transaction lookup. */
function appleReturns(info: Record<string, unknown>, renewal?: Record<string, unknown>) {
  fetchMock.mockImplementation(async (url) => {
    if (url.includes("/inApps/v1/transactions/")) {
      return jsonResponse(200, { signedTransactionInfo: jws(info) });
    }
    if (url.includes("/inApps/v1/subscriptions/")) {
      return renewal
        ? jsonResponse(200, { data: [{ lastTransactions: [{ signedRenewalInfo: jws(renewal) }] }] })
        : jsonResponse(404, {});
    }
    return jsonResponse(500, {});
  });
}

type UploadBody = {
  jws: string;
  transactionId: string;
  originalTransactionId: string;
  productId: string;
  environment: "xcode" | "sandbox" | "production";
  priceDisplay?: string;
  deviceVerificationId?: string;
};

/** What StoreKit hands the app: the transaction signed by Apple's chain, or by `chain`. */
function uploadBody(info: Record<string, unknown>, overrides: Partial<UploadBody> = {}, chain = apple): UploadBody {
  return {
    jws: signJws(chain, { ...info, signedDate: SIGNED_AT }),
    transactionId: String(info.transactionId),
    originalTransactionId: String(info.originalTransactionId),
    productId: String(info.productId),
    environment: "sandbox",
    priceDisplay: "kr 49,00",
    ...overrides,
  };
}

/** The streak restore action takes the upload without `priceDisplay`. */
function restoreBody(info: Record<string, unknown>) {
  const { priceDisplay: _priceDisplay, ...body } = uploadBody(info);
  return body;
}

async function tokenFor(user: TestUser): Promise<string> {
  return await user.as.mutation(api.access.get_or_create_app_account_token, { p_user_id: user.userId });
}

async function setup() {
  const t = newTest();
  await seedProducts(t);
  const user = await createSignedInUser(t);
  return { t, user, token: await tokenFor(user) };
}

async function transactions(t: TestConvex) {
  return await t.run((ctx) => ctx.db.query("storekit_transactions").collect());
}

/** Gives the user their whole `purchaseVerify` budget back, for a test that calls more than it holds. */
async function refillPurchaseVerify(t: TestConvex, user: TestUser) {
  await t.run((ctx) => resetRateLimit(ctx, "purchaseVerify", user.userId));
}

/** Finishes `user`'s account deletion the way the deletion drain leaves it. */
async function deleteAccount(t: TestConvex, user: TestUser) {
  await t.run(async (ctx) => {
    const now = new Date().toISOString();
    await ctx.db.insert("account_deletion_jobs", {
      id: newUuid(),
      request_id: newUuid(),
      user_id: user.userId,
      auth_provider: "apple",
      status: "completed",
      provider_revocation_status: "not_required",
      completed_at: now,
      created_at: now,
      updated_at: now,
    });
    const tokens = await ctx.db.query("app_account_tokens").withIndex("by_user_id", (q) => q.eq("user_id", user.userId)).collect();
    for (const row of tokens) await ctx.db.delete(row._id);
  });
}

describe("app account token", () => {
  test("is created once per user and only for the caller", async () => {
    const t = newTest();
    const user = await createSignedInUser(t);
    const other = await createSignedInUser(t);
    const token = await tokenFor(user);
    expect(token).toMatch(/^[0-9a-f-]{36}$/);
    expect(await user.as.mutation(api.access.get_or_create_app_account_token, { p_user_id: user.userId.toUpperCase() })).toBe(token);
    await expect(other.as.mutation(api.access.get_or_create_app_account_token, { p_user_id: user.userId })).rejects.toThrow(
      /42501.*not authorized/,
    );
    await expect(t.mutation(api.access.get_or_create_app_account_token, { p_user_id: user.userId })).rejects.toThrow(/42501/);
    expect(await t.run((ctx) => ctx.db.query("app_account_tokens").collect())).toHaveLength(1);
  });
});

describe("access snapshot", () => {
  test("a user without a couple gets an empty relationship and couple entitlement", async () => {
    const t = newTest();
    const user = await createSignedInUser(t);
    const rows = await user.as.query(api.access.get_access_snapshot, {});
    expect(rows).toEqual([
      {
        account_status: "active",
        user_entitlement: {
          user_id: user.userId,
          is_entitled: false,
          source: null,
          status: null,
          product_id: null,
          billing_period: null,
          current_period_end: null,
          will_renew: false,
          subscribed_since: null,
          updated_at: null,
        },
        couple_entitlement: null,
        relationship_state: null,
        restore_request: null,
      },
    ]);
    await expect(t.query(api.access.get_access_snapshot, {})).rejects.toThrow(/42501.*authenticated user required/);
  });

  test("a lifetime grant on one partner covers the couple", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    const [row] = await couple.second.as.query(api.access.get_access_snapshot, {});
    expect(row.user_entitlement).toMatchObject({ is_entitled: false });
    expect(row.couple_entitlement).toMatchObject({
      couple_id: couple.coupleId,
      is_entitled: true,
      covering_user_id: couple.first.userId,
      source: "lifetime_grant",
      status: "lifetime",
      access_ends_at: null,
    });
    expect(row.relationship_state).toMatchObject({
      couple_id: couple.coupleId,
      relationship_status: "active",
      member_status: "active",
      accepted_invite: true,
      partner_user_id: couple.first.userId,
      partner_account_name: null,
      partner_nickname: null,
    });
    const [creatorRow] = await couple.first.as.query(api.access.get_access_snapshot, {});
    expect(creatorRow.relationship_state).toMatchObject({ accepted_invite: false });
  });
});

describe("verify_purchase", () => {
  test("verifies with Apple, stores the transaction, and entitles the user", async () => {
    const { t, user, token } = await setup();
    const info = transactionInfo(token);
    appleReturns(info, { originalTransactionId: info.originalTransactionId, autoRenewStatus: 1 });

    const result = await user.as.action(api.access.verify_purchase, uploadBody(info));

    expect(result).toEqual({
      entitled: true,
      subscription: {
        status: "active",
        productId: "no.paeonia.couple",
        expiresAt: new Date(NOW.getTime() + 30 * day).toISOString(),
        environment: "sandbox",
        originalTransactionId: "2000000000001",
        transactionId: "2000000000001",
      },
    });
    const [row] = await transactions(t);
    expect(row).toMatchObject({ user_id: user.userId, app_account_token: token, status: "active", environment: "sandbox" });
    const payload = await t.run((ctx) => ctx.db.query("storekit_payloads").first());
    expect(payload!.payload_json).toMatchObject({
      priceDisplay: "kr 49,00",
      transactionInfo: { productId: "no.paeonia.couple" },
      renewalInfo: { autoRenewStatus: 1 },
      verifiedAt: NOW.toISOString(),
    });
    expect(payload!.payload_json).not.toHaveProperty("uploadedTransactionInfo");

    // The first call asks the sandbox API, with a signed ES256 token for the app.
    const [url, init] = fetchMock.mock.calls[0];
    expect(url).toBe("https://api.storekit-sandbox.itunes.apple.com/inApps/v1/transactions/2000000000001");
    const bearer = String((init!.headers as Record<string, string>).Authorization).replace("Bearer ", "");
    const [header, claims, signature] = bearer.split(".");
    expect(JSON.parse(Buffer.from(header, "base64url").toString())).toEqual({ alg: "ES256", kid: "KEY123", typ: "JWT" });
    expect(JSON.parse(Buffer.from(claims, "base64url").toString())).toMatchObject({
      iss: "issuer-1",
      aud: "appstoreconnect-v1",
      bid: "no.paeonia.app",
    });
    expect(
      verify("sha256", Buffer.from(`${header}.${claims}`), { key: keys.publicKey, dsaEncoding: "ieee-p1363" }, Buffer.from(signature, "base64url")),
    ).toBe(true);
    expect((await user.as.query(api.access.get_access_snapshot, {}))[0].user_entitlement).toMatchObject({ is_entitled: true, source: "storekit" });
  });

  test("asks Apple only about an upload whose product, original transaction and environment match the call", async () => {
    const { t, user, token } = await setup();
    const info = transactionInfo(token, { environment: "Production" });
    appleReturns(info);
    const refused = async (body: UploadBody) => {
      await refillPurchaseVerify(t, user);
      return await user.as.action(api.access.verify_purchase, body).then(
        () => null,
        (error: { data?: unknown }) => error.data,
      );
    };
    expect(await refused(uploadBody(info, { environment: "sandbox" }))).toEqual({
      code: "transaction_mismatch",
      message: "Environment does not match Apple verification",
    });
    expect(await refused(uploadBody(info, { environment: "production", productId: "no.paeonia.couple.year" }))).toEqual({
      code: "transaction_mismatch",
      message: "Product does not match Apple verification",
    });
    expect(await refused(uploadBody(info, { environment: "production", originalTransactionId: "2000000000000" }))).toEqual({
      code: "transaction_mismatch",
      message: "Original transaction does not match Apple verification",
    });
    expect(fetchMock).not.toHaveBeenCalled();

    expect(await user.as.action(api.access.verify_purchase, uploadBody(info, { environment: "production" }))).toMatchObject({
      subscription: { environment: "production" },
    });
    expect(fetchMock.mock.calls[0][0]).toContain("https://api.storekit.itunes.apple.com/");
  });

  test("a lapsed subscription is stored but does not entitle", async () => {
    const { t, user, token } = await setup();
    const info = transactionInfo(token, { expiresDate: NOW.getTime() - day });
    appleReturns(info, { originalTransactionId: info.originalTransactionId, isInBillingRetryPeriod: true });
    const result = await user.as.action(api.access.verify_purchase, uploadBody(info));
    expect(result).toMatchObject({ entitled: false, subscription: { status: "billing_retry" } });
    expect((await transactions(t))[0].status).toBe("billing_retry");
  });

  async function expectFailure(promise: Promise<unknown>, code: string, message: string) {
    await expect(promise).rejects.toMatchObject({ data: { code, message } });
  }

  test("fails with the codes the app matches on", async () => {
    const { t, user, token } = await setup();
    const info = transactionInfo(token);
    appleReturns(info);

    const stranger = await createSignedInUser(t);
    await expectFailure(
      stranger.as.action(api.access.verify_purchase, uploadBody(info)),
      "purchase_linked_to_another_account",
      "Apple transaction belongs to a different user",
    );

    const missingToken = transactionInfo(undefined);
    appleReturns(missingToken);
    await expectFailure(
      user.as.action(api.access.verify_purchase, uploadBody(missingToken)),
      "app_account_token_missing",
      "Apple transaction is missing appAccountToken",
    );
    expect(await transactions(t)).toHaveLength(0);
  });

  test("a subscription from a deleted account moves to the account that sends it", async () => {
    const { t, user: deleted, token: oldToken } = await setup();
    const first = transactionInfo(oldToken);
    appleReturns(first);
    await deleted.as.action(api.access.verify_purchase, uploadBody(first));
    await deleteAccount(t, deleted);

    const next = await createSignedInUser(t);
    await tokenFor(next);
    const renewal = transactionInfo(oldToken, { transactionId: "2000000000002" });
    appleReturns(renewal);
    expect(await next.as.action(api.access.verify_purchase, uploadBody(renewal))).toMatchObject({ entitled: true });
    expect((await transactions(t)).map((row) => row.user_id)).toEqual([next.userId, next.userId]);
  });

  test("a subscription whose token no account holds and this server never saw is refused without asking Apple", async () => {
    const { t, user } = await setup();
    const info = transactionInfo(newUuid());
    appleReturns(info);
    await expectFailure(
      user.as.action(api.access.verify_purchase, uploadBody(info)),
      "purchase_linked_to_another_account",
      "Apple appAccountToken is not registered",
    );
    expect(fetchMock).not.toHaveBeenCalled();
    expect(await transactions(t)).toHaveLength(0);
  });

  test("accounts that replay a deleted account's subscription share a small budget for it", async () => {
    const { t, user: deleted, token: oldToken } = await setup();
    const info = transactionInfo(oldToken);
    appleReturns(info);
    await deleted.as.action(api.access.verify_purchase, uploadBody(info));
    await deleteAccount(t, deleted);
    fetchMock.mockClear();
    fetchMock.mockResolvedValue(jsonResponse(500, {}));
    const appStoreBudget = () => t.run(async (ctx) => await rateLimitValue(ctx, "appStoreApi"));
    const before = await appStoreBudget();

    for (let account = 0; account < 5; account += 1) {
      const replayer = await createSignedInUser(t);
      await expectFailure(
        replayer.as.action(api.access.verify_purchase, uploadBody(info)),
        "apple_verification_failed",
        "Apple could not verify this purchase",
      );
    }
    const requests = fetchMock.mock.calls.length;
    const sixth = await createSignedInUser(t);
    await expect(sixth.as.action(api.access.verify_purchase, uploadBody(info))).rejects.toMatchObject({
      data: { code: "53300", message: "too many requests: orphanedPurchaseVerify" },
    });
    expect(fetchMock.mock.calls.length).toBe(requests);
    expect(await appStoreBudget()).toBe(before - 5);
  });

  test("a subscription a live account took over stays with it", async () => {
    const { t, user: deleted, token: oldToken } = await setup();
    const info = transactionInfo(oldToken);
    appleReturns(info);
    await deleted.as.action(api.access.verify_purchase, uploadBody(info));
    await deleteAccount(t, deleted);
    const holder = await createSignedInUser(t);
    await holder.as.action(api.access.verify_purchase, uploadBody(info));

    const other = await createSignedInUser(t);
    const renewal = transactionInfo(oldToken, { transactionId: "2000000000002" });
    appleReturns(renewal);
    await expectFailure(
      other.as.action(api.access.verify_purchase, uploadBody(renewal)),
      "purchase_linked_to_another_account",
      "Apple transaction belongs to a different user",
    );
    expect((await transactions(t)).map((row) => row.user_id)).toEqual([holder.userId]);
  });

  test("fails requests that are not valid purchases", async () => {
    const { t, user, token } = await setup();
    const info = transactionInfo(token);

    appleReturns(info);
    await expectFailure(user.as.action(api.access.verify_purchase, uploadBody(info, { jws: "" })), "invalid_request", "Invalid Apple JWS format");
    await expectFailure(user.as.action(api.access.verify_purchase, uploadBody(info, { jws: "nope" })), "invalid_request", "Invalid Apple JWS format");
    await expectFailure(user.as.action(api.access.verify_purchase, uploadBody(info, { transactionId: " " })), "invalid_request", "Missing transactionId");
    await expectFailure(
      user.as.action(api.access.verify_purchase, uploadBody(info, { environment: "xcode" })),
      "invalid_request",
      "Local StoreKit transactions cannot be verified by Apple",
    );
    await expectFailure(
      user.as.action(api.access.verify_purchase, uploadBody(info, { productId: "no.paeonia.other" })),
      "transaction_mismatch",
      "Product does not match Apple verification",
    );
    await expectFailure(
      user.as.action(api.access.verify_purchase, uploadBody(info, { originalTransactionId: "other" })),
      "transaction_mismatch",
      "Original transaction does not match Apple verification",
    );
    await expectFailure(
      user.as.action(api.access.verify_purchase, uploadBody({ ...info, bundleId: "someone.else" })),
      "invalid_transaction",
      "Apple did not sign this transaction",
    );

    await refillPurchaseVerify(t, user);
    appleReturns(transactionInfo(token, { bundleId: "someone.else" }));
    await expectFailure(
      user.as.action(api.access.verify_purchase, uploadBody(info)),
      "transaction_mismatch",
      "Uploaded transaction does not match Apple verification",
    );
    appleReturns(transactionInfo(token, { productId: "no.paeonia.streak.restore", type: "Consumable" }));
    await expectFailure(
      user.as.action(api.access.verify_purchase, uploadBody(transactionInfo(token, { productId: "no.paeonia.streak.restore" }), { productId: "no.paeonia.streak.restore" })),
      "invalid_transaction",
      "Apple product is not supported",
    );
    appleReturns(transactionInfo(token, { type: "Consumable" }));
    await expectFailure(
      user.as.action(api.access.verify_purchase, uploadBody(info)),
      "invalid_transaction",
      "Apple transaction is not a subscription",
    );
    appleReturns(transactionInfo(token, { expiresDate: undefined }), {
      originalTransactionId: "2000000000001",
      gracePeriodExpiresDate: NOW.getTime() + day,
    });
    await expectFailure(
      user.as.action(api.access.verify_purchase, uploadBody(info)),
      "invalid_transaction",
      "Apple subscription is missing an expiry date",
    );
  });

  test("hides Apple's error detail and reports setup problems", async () => {
    const { t, user, token } = await setup();
    const info = transactionInfo(token);
    fetchMock.mockResolvedValue(jsonResponse(500, { secret: "detail" }));
    await expectFailure(user.as.action(api.access.verify_purchase, uploadBody(info)), "apple_verification_failed", "Apple could not verify this purchase");

    await expectFailure(
      t.action(api.access.verify_purchase, uploadBody(info)),
      "not_signed_in",
      "Invalid session",
    );

    vi.stubEnv("APPLE_IAP_PRIVATE_KEY", "");
    await expectFailure(
      user.as.action(api.access.verify_purchase, uploadBody(info)),
      "service_not_ready",
      "Purchase verification is not ready yet.",
    );
  });

  test("refuses a burst past 5 verifications without asking Apple", async () => {
    const { user, token } = await setup();
    const info = transactionInfo(token);
    appleReturns(info, { originalTransactionId: info.originalTransactionId, autoRenewStatus: 1 });
    for (let call = 0; call < 5; call += 1) {
      expect(await user.as.action(api.access.verify_purchase, uploadBody(info))).toMatchObject({ entitled: true });
    }
    const requests = fetchMock.mock.calls.length;
    await expect(user.as.action(api.access.verify_purchase, uploadBody(info))).rejects.toMatchObject({ data: { code: "53300" } });
    expect(fetchMock.mock.calls.length).toBe(requests);
  });

  test("asks Apple only about a transaction Apple signed with the caller's account token", async () => {
    const { t, user, token } = await setup();
    const info = transactionInfo(token);
    appleReturns(info);
    const refused = async (body: UploadBody, as = user) => {
      await refillPurchaseVerify(t, as);
      return await as.as.action(api.access.verify_purchase, body).then(
        () => null,
        (error: { data?: unknown }) => error.data,
      );
    };

    expect(await refused(uploadBody(info, {}, other))).toEqual({ code: "invalid_transaction", message: "Apple did not sign this transaction" });
    expect(await refused(uploadBody(info, { transactionId: "2000000000009" }))).toEqual({
      code: "invalid_transaction",
      message: "Apple did not sign this transaction",
    });
    const padded = uploadBody(info);
    expect(await refused({ ...padded, jws: padded.jws.replace(".", `.${"A".repeat(16_384)}`) })).toEqual({
      code: "invalid_request",
      message: "Invalid Apple JWS format",
    });
    const stranger = await createSignedInUser(t);
    expect(await refused(uploadBody(info), stranger)).toEqual({
      code: "purchase_linked_to_another_account",
      message: "Apple transaction belongs to a different user",
    });
    expect(fetchMock).not.toHaveBeenCalled();
    expect(await transactions(t)).toHaveLength(0);
  });

  test("keeps one payload row per transaction and refuses a long display price", async () => {
    const { t, user, token } = await setup();
    const info = transactionInfo(token);
    appleReturns(info, { originalTransactionId: info.originalTransactionId, autoRenewStatus: 1 });
    for (const price of ["kr 49,00", "kr 59,00", "kr 69,00"]) {
      await user.as.action(api.access.verify_purchase, uploadBody(info, { priceDisplay: price }));
    }
    const payloads = await t.run((ctx) => ctx.db.query("storekit_payloads").collect());
    expect(payloads).toHaveLength(1);
    expect(payloads[0]!.payload_json).toMatchObject({ priceDisplay: "kr 69,00" });
    await expectFailure(
      user.as.action(api.access.verify_purchase, uploadBody(info, { priceDisplay: "x".repeat(65) })),
      "invalid_request",
      "priceDisplay is too long",
    );
  });

  test("rejects a Clerk user that has no Paeonia account yet", async () => {
    const t = newTest();
    await seedProducts(t);
    const info = transactionInfo(newUuid());
    appleReturns(info);
    await expect(
      t.withIdentity({ subject: "user_unprovisioned", issuer: "https://clerk.test" }).action(api.access.verify_purchase, uploadBody(info)),
    ).rejects.toMatchObject({ data: { code: "not_signed_in", message: "Invalid session" } });
  });
});

describe("verify_purchase without an account token", () => {
  const TOKEN_URL = "https://api.storekit-sandbox.itunes.apple.com/inApps/v1/transactions/2000000000001/appAccountToken";
  /** What Apple says about the next renewal of a subscription that has no account token. */
  const renewal = { originalTransactionId: "2000000000001", autoRenewStatus: 1 };

  /** An offer code redeemed in the App Store, as StoreKit hands it to the phone with this id. */
  function redeemed(phone: string, overrides: Record<string, unknown> = {}) {
    const deviceVerificationNonce = newUuid();
    return transactionInfo(undefined, {
      offerType: 3,
      inAppOwnershipType: "PURCHASED",
      deviceVerificationNonce,
      deviceVerification: createHash("sha384").update(deviceVerificationNonce + phone).digest("base64"),
      ...overrides,
    });
  }

  const claim = (user: TestUser, phone: string, overrides: Record<string, unknown> = {}) =>
    user.as.action(
      api.access.verify_purchase,
      // The app sends the id as Swift writes a UUID.
      uploadBody(redeemed(phone, overrides), { deviceVerificationId: phone.toUpperCase() }),
    );

  const isLinkedToAnotherAccount = { data: { code: "purchase_linked_to_another_account" } };
  const tokensGivenToApple = () =>
    fetchMock.mock.calls
      .filter(([, init]) => init?.method === "PUT")
      .map(([url, init]) => ({ url, body: JSON.parse(String(init?.body)) }));

  /** Someone whose first purchase is a code, and Apple's answer about it. */
  async function redeemedSetup() {
    const { t, user, token } = await setup();
    appleReturns(transactionInfo(undefined), renewal);
    return { t, user, token, phone: newUuid() };
  }

  test("a code redeemed in the App Store lets its buyer in, and Apple learns whose it is", async () => {
    const { t, user, token, phone } = await redeemedSetup();
    expect(await claim(user, phone)).toMatchObject({ entitled: true });
    expect(await transactions(t)).toMatchObject([{ user_id: user.userId, status: "active" }]);
    expect((await user.as.query(api.access.get_access_snapshot, {}))[0].user_entitlement).toMatchObject({ is_entitled: true });

    await t.finishAllScheduledFunctions(vi.runAllTimers);
    expect(tokensGivenToApple()).toEqual([{ url: TOKEN_URL, body: { appAccountToken: token } }]);
    // The id of the phone is checked and dropped.
    const stored = await t.run(async (ctx) => JSON.stringify([
      await ctx.db.query("storekit_payloads").collect(),
      await ctx.db.query("storekit_transactions").collect(),
    ]));
    expect(stored.toLowerCase()).not.toContain(phone);
  });

  test("a signed transaction alone claims nothing", async () => {
    const { t, user: thief, phone } = await redeemedSetup();
    const stolen = redeemed(phone);
    const send = (info: Record<string, unknown>, deviceVerificationId?: string) =>
      thief.as.action(api.access.verify_purchase, uploadBody(info, deviceVerificationId === undefined ? {} : { deviceVerificationId }));

    await expect(send(stolen)).rejects.toMatchObject({ data: { code: "app_account_token_missing" } });
    // The thief's own phone, and a copy that Apple's server signed for no phone.
    await expect(send(stolen, newUuid())).rejects.toMatchObject({ data: { code: "invalid_transaction" } });
    await expect(send({ ...stolen, deviceVerification: undefined }, phone)).rejects.toMatchObject({ data: { code: "invalid_transaction" } });
    expect(fetchMock).not.toHaveBeenCalled();
    expect(await transactions(t)).toHaveLength(0);
  });

  test("a subscription someone shares with this person is not theirs", async () => {
    const { t, user, phone } = await redeemedSetup();
    await expect(claim(user, phone, { inAppOwnershipType: "FAMILY_SHARED" })).rejects.toMatchObject({
      data: { code: "app_account_token_missing" },
    });
    expect(await transactions(t)).toHaveLength(0);
  });

  test("the first account keeps it on every phone, and no other account gets it", async () => {
    const { t, user, phone } = await redeemedSetup();
    const second = await createSignedInUser(t);
    const results = await Promise.allSettled([claim(user, phone), claim(second, phone)]);
    expect(results.map((result) => result.status).sort()).toEqual(["fulfilled", "rejected"]);
    const [holder, refused] = results[0].status === "fulfilled" ? [user, second] : [second, user];

    const otherPhone = newUuid();
    expect(await claim(holder, otherPhone)).toMatchObject({ entitled: true });
    for (const id of [phone, otherPhone]) {
      await expect(claim(refused, id)).rejects.toMatchObject(isLinkedToAnotherAccount);
      // Neither does a later period of the same subscription.
      await expect(claim(refused, id, { transactionId: "2000000000002" })).rejects.toMatchObject(isLinkedToAnotherAccount);
    }
    expect((await transactions(t)).map((row) => row.user_id)).toEqual([holder.userId]);
  });

  test("a code redeemed for a subscription bought in the app stays with the account that bought it", async () => {
    const { t, user: buyer, token, phone } = await redeemedSetup();
    const bought = transactionInfo(token);
    appleReturns(bought, { ...renewal, appAccountToken: token });
    await buyer.as.action(api.access.verify_purchase, uploadBody(bought));

    const stranger = await createSignedInUser(t);
    const later = { transactionId: "2000000000002" };
    appleReturns(transactionInfo(undefined, later), renewal);
    await expect(claim(stranger, phone, later)).rejects.toMatchObject(isLinkedToAnotherAccount);
    expect(await claim(buyer, phone, later)).toMatchObject({ entitled: true });
    expect((await transactions(t)).map((row) => row.user_id)).toEqual([buyer.userId, buyer.userId]);
  });

  test("an account Apple knows for the subscription decides, also when this server never saw it", async () => {
    const { t, user, phone } = await redeemedSetup();
    const buyersToken = await tokenFor(await createSignedInUser(t));
    const later = { transactionId: "2000000000002" };
    const answers = (firstToken: string | undefined, renewalToken: string | undefined) =>
      fetchMock.mockImplementation(async (url) =>
        url.includes("/inApps/v1/subscriptions/")
          ? jsonResponse(200, { data: [{ lastTransactions: [{ signedRenewalInfo: jws({ ...renewal, appAccountToken: renewalToken }) }] }] })
          : jsonResponse(200, { signedTransactionInfo: jws(url.endsWith("2000000000001") ? transactionInfo(firstToken) : transactionInfo(undefined, later)) }),
      );
    // Someone else's account, and the token of an account that no longer exists.
    for (const token of [buyersToken, newUuid()]) {
      answers(token, undefined);
      await expect(claim(user, phone, later)).rejects.toMatchObject(isLinkedToAnotherAccount);
      answers(undefined, token);
      await expect(claim(user, phone, later)).rejects.toMatchObject(isLinkedToAnotherAccount);
      await refillPurchaseVerify(t, user);
    }
    // No answer about the next renewal can hide such a token.
    appleReturns(transactionInfo(undefined));
    await expect(claim(user, phone)).rejects.toMatchObject({ data: { code: "apple_verification_failed" } });
    expect(await transactions(t)).toHaveLength(0);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    expect(tokensGivenToApple()).toEqual([]);
  });

  test("a different subscription listed first cannot hide the account that owns this renewal", async () => {
    const { t, user, phone } = await redeemedSetup();
    const appAccountToken = await tokenFor(await createSignedInUser(t));
    const other = { ...renewal, originalTransactionId: "2000000000042" };
    fetchMock.mockImplementation(async (url) =>
      url.includes("/inApps/v1/subscriptions/")
        ? jsonResponse(200, {
            data: [other, { ...renewal, appAccountToken }].map((info) => ({
              lastTransactions: [{ originalTransactionId: info.originalTransactionId, signedRenewalInfo: jws(info) }],
            })),
          })
        : jsonResponse(200, { signedTransactionInfo: jws(transactionInfo(undefined)) }),
    );
    await expect(claim(user, phone)).rejects.toMatchObject(isLinkedToAnotherAccount);
    expect(await transactions(t)).toHaveLength(0);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    expect(tokensGivenToApple()).toEqual([]);
  });

  test("a token Apple got meanwhile is never replaced", async () => {
    const { t, user, phone } = await redeemedSetup();
    await claim(user, phone);
    appleReturns(transactionInfo(undefined), { ...renewal, appAccountToken: newUuid() });
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    expect(tokensGivenToApple()).toEqual([]);
  });

  test("after the buyer deletes their account, only their phone moves it to a new one", async () => {
    const { t, user: deleted, phone } = await redeemedSetup();
    await claim(deleted, phone);
    await deleteAccount(t, deleted);
    const next = await createSignedInUser(t);
    await expect(next.as.action(api.access.verify_purchase, uploadBody(redeemed(phone)))).rejects.toMatchObject({
      data: { code: "app_account_token_missing" },
    });
    expect(await claim(next, phone)).toMatchObject({ entitled: true });
    expect((await transactions(t)).map((row) => row.user_id)).toEqual([next.userId]);
  });

  test("a purchase refunded before the app sends it opens nothing", async () => {
    const { t, user, phone } = await redeemedSetup();
    appleReturns(transactionInfo(undefined, { revocationDate: NOW.getTime() - 1, revocationReason: 0 }), renewal);
    expect(await claim(user, phone)).toMatchObject({ entitled: false, subscription: { status: "revoked" } });
    expect(await transactions(t)).toMatchObject([{ user_id: user.userId, status: "revoked" }]);
  });
});

describe("redeem_streak_restore", () => {
  /** A broken seven-day streak whose free save day ends `saveEndsIn` ms from now (passed by default). */
  async function restoreSetup({ saveEndsIn = -3_600_000 } = {}) {
    const t = newTest();
    await seedProducts(t);
    const couple = await createCouple(t, { timeZones: ["Europe/Oslo", "Europe/Oslo"] });
    await t.run(async (ctx) => {
      await ctx.db.insert("streak_states", {
        couple_id: couple.coupleId,
        current_count: 0,
        longest_count: 7,
        restorable_count: 7,
        restorable_through_date: "2026-10-08",
        save_deadline: new Date(NOW.getTime() + saveEndsIn).toISOString(),
        restore_deadline: new Date(NOW.getTime() + day).toISOString(),
        updated_at: NOW.toISOString(),
      });
    });
    return { t, couple, token: await tokenFor(couple.second) };
  }
  const consumable = (token: string | undefined, overrides: Record<string, unknown> = {}) =>
    transactionInfo(token, {
      transactionId: "3000000000001",
      originalTransactionId: "3000000000001",
      productId: "no.paeonia.streak.restore",
      type: "Consumable",
      expiresDate: undefined,
      ...overrides,
    });

  test("restores the couple's streak for the paying partner's couple", async () => {
    const { t, couple, token } = await restoreSetup();
    const info = consumable(token);
    appleReturns(info);

    const result = await couple.second.as.action(api.access.redeem_streak_restore, restoreBody(info));
    expect(result).toEqual({ restoredCount: 7 });
    const [restoration] = await t.run((ctx) => ctx.db.query("streak_restorations").collect());
    expect(restoration).toMatchObject({ couple_id: couple.coupleId, purchaser_user_id: couple.second.userId, restored_count: 7 });
    const state = await t.run((ctx) => ctx.db.query("streak_states").first());
    expect(state).toMatchObject({ current_count: 7, restorable_count: 0 });

    // Redeeming the same purchase again reports the same count.
    expect(await couple.second.as.action(api.access.redeem_streak_restore, restoreBody(info))).toEqual({ restoredCount: 7 });
    // A refund after the restore keeps it, so a late retry still gets the count.
    appleReturns(consumable(token, { revocationDate: NOW.getTime(), revocationReason: 1 }));
    expect(await couple.second.as.action(api.access.redeem_streak_restore, restoreBody(info))).toEqual({ restoredCount: 7 });
  });

  test("fails with the codes the app matches on", async () => {
    const { t, couple, token } = await restoreSetup();
    const info = consumable(token);
    appleReturns(info);

    await expect(
      couple.first.as.action(api.access.redeem_streak_restore, restoreBody(info)),
    ).rejects.toMatchObject({ data: { code: "purchase_linked_to_another_account", message: "Apple transaction belongs to a different user" } });

    // A purchase Apple refunded before it was used restores nothing, while a streak is still on offer.
    const refunded = consumable(token, { revocationDate: NOW.getTime(), revocationReason: 1 });
    appleReturns(refunded);
    await expect(
      couple.second.as.action(api.access.redeem_streak_restore, restoreBody(refunded)),
    ).rejects.toMatchObject({ data: { code: "no_streak_to_restore", message: "Apple refunded this streak restore" } });
    expect(await t.run((ctx) => ctx.db.query("streak_restorations").collect())).toHaveLength(0);
    appleReturns(info);
    await refillPurchaseVerify(t, couple.second);

    await t.run(async (ctx) => {
      const state = await ctx.db.query("streak_states").first();
      await ctx.db.patch(state!._id, { restorable_count: 0 });
    });
    await expect(
      couple.second.as.action(api.access.redeem_streak_restore, restoreBody(info)),
    ).rejects.toMatchObject({ data: { code: "no_streak_to_restore", message: "No streak is available to restore" } });

    const orphaned = consumable(newUuid());
    appleReturns(orphaned);
    const requests = fetchMock.mock.calls.length;
    await expect(
      couple.second.as.action(api.access.redeem_streak_restore, restoreBody(orphaned)),
    ).rejects.toMatchObject({ data: { code: "purchase_linked_to_another_account", message: "Apple appAccountToken is not registered" } });
    expect(fetchMock.mock.calls.length).toBe(requests);

    appleReturns(consumable(undefined));
    await expect(
      couple.second.as.action(api.access.redeem_streak_restore, restoreBody(consumable(undefined))),
    ).rejects.toMatchObject({ data: { code: "app_account_token_missing", message: "Apple transaction is missing appAccountToken" } });

    appleReturns(transactionInfo(token));
    await expect(
      couple.second.as.action(api.access.redeem_streak_restore, restoreBody(transactionInfo(token))),
    ).rejects.toMatchObject({ data: { code: "invalid_transaction", message: "Apple product is not supported" } });

    appleReturns(consumable(token, { type: "Non-Consumable" }));
    await expect(
      couple.second.as.action(api.access.redeem_streak_restore, restoreBody(consumable(token))),
    ).rejects.toMatchObject({ data: { code: "invalid_transaction", message: "Apple transaction is not a streak restore" } });
  });

  test("refuses a purchase on the free save day", async () => {
    const { t, couple, token } = await restoreSetup({ saveEndsIn: 3_600_000 });
    const info = consumable(token);
    appleReturns(info);
    await expect(
      couple.second.as.action(api.access.redeem_streak_restore, restoreBody(info)),
    ).rejects.toMatchObject({ data: { code: "no_streak_to_restore", message: "No streak is available to restore" } });
    expect(await t.run((ctx) => ctx.db.query("streak_restorations").collect())).toEqual([]);
    expect(await t.run((ctx) => ctx.db.query("streak_states").first())).toMatchObject({ current_count: 0, restorable_count: 7 });
  });

  test("refuses someone outside the couple and a couple without access", async () => {
    const { t } = await restoreSetup();
    const outsider = await createSignedInUser(t);
    const outsiderInfo = consumable(await tokenFor(outsider), { transactionId: "3000000000002", originalTransactionId: "3000000000002" });
    appleReturns(outsiderInfo);
    await expect(
      outsider.as.action(api.access.redeem_streak_restore, restoreBody(outsiderInfo)),
    ).rejects.toMatchObject({ data: { code: "no_entitled_couple" } });

    const unpaid = await createCouple(t, { entitled: false });
    const unpaidInfo = consumable(await tokenFor(unpaid.first), { transactionId: "3000000000003", originalTransactionId: "3000000000003" });
    appleReturns(unpaidInfo);
    await expect(
      unpaid.first.as.action(api.access.redeem_streak_restore, restoreBody(unpaidInfo)),
    ).rejects.toMatchObject({ data: { code: "no_entitled_couple" } });
    expect(await t.run((ctx) => ctx.db.query("streak_restorations").collect())).toEqual([]);
  });

  test("an app that closes payments sends that along, and hears why one can never be used", async () => {
    const { t, couple, token } = await restoreSetup();
    await t.run(async (ctx) => {
      for (const member of await ctx.db.query("couple_members").collect()) {
        await ctx.db.patch(member._id, { joined_at: new Date(NOW.getTime() - 10 * day).toISOString() });
      }
    });
    const closes = (info: ReturnType<typeof consumable>) => ({ ...restoreBody(info), closesUnusedPayments: true });
    // It was made for the streak before this one.
    const old = consumable(token, { purchaseDate: NOW.getTime() - 3 * day });
    appleReturns(old);
    await expect(couple.second.as.action(api.access.redeem_streak_restore, closes(old))).rejects.toMatchObject({
      data: { code: "no_streak_to_restore", message: "This payment's streak can no longer be restored" },
    });
    expect(await t.run((ctx) => ctx.db.query("streak_states").first())).toMatchObject({ restorable_count: 7 });
    // An older app can't close it, so there it brings back the streak that can be bought now.
    expect(await couple.second.as.action(api.access.redeem_streak_restore, restoreBody(old))).toEqual({ restoredCount: 7 });
  });
});
