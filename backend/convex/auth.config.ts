export default {
  providers: [
    // Verifies Clerk tokens against the JWKS directly, so sign-in checks don't
    // depend on Clerk's OIDC discovery document, which hung for clerk.paeonia.no
    // on 2026-12-23.
    {
      type: "customJwt",
      issuer: process.env.CLERK_JWT_ISSUER_DOMAIN,
      jwks: `${process.env.CLERK_JWT_ISSUER_DOMAIN}/.well-known/jwks.json`,
      algorithm: "RS256",
      applicationID: "convex",
    },
  ],
};
