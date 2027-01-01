/** The invite code in a `/join/<code>` path, or null. The join page and functions/join/[code].js both use it. */
export function normalizedInviteCode(pathname: string): string | null {
  const match = pathname.match(/^\/join\/([^/]+)\/?$/i);
  if (!match) return null;

  let candidate: string;
  try {
    candidate = decodeURIComponent(match[1]);
  } catch {
    return null;
  }

  const normalized = candidate
    .toUpperCase()
    .replace(/[\s_-]/g, '')
    .replace(/[IL]/g, '1')
    .replace(/O/g, '0');

  return /^[0123456789ABCDEFGHJKMNPQRSTVWXYZ]{6}$/.test(normalized) ? normalized : null;
}
