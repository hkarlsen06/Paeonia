/** The app's invite code alphabet: digits and capitals without I, L, O and U. */
export const INVITE_CODE_ALPHABET = "0123456789ABCDEFGHJKMNPQRSTVWXYZ";

/** Six characters from the app's invite code alphabet. App Review codes have the same shape. */
export const INVITE_CODE_PATTERN = /^[0-9ABCDEFGHJKMNPQRSTVWXYZ]{6}$/;
