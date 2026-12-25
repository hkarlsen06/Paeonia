type Spot = { latitude: number; longitude: number };

/** The great-circle distance in whole metres, as the phone measures it before it reports the score. */
export function haversineMeters(a: Spot, b: Spot) {
  const rad = Math.PI / 180;
  const dLat = (b.latitude - a.latitude) * rad;
  const dLng = (b.longitude - a.longitude) * rad;
  const h = Math.sin(dLat / 2) ** 2 + Math.cos(a.latitude * rad) * Math.cos(b.latitude * rad) * Math.sin(dLng / 2) ** 2;
  return Math.round(2 * 6371.0088 * 1000 * Math.asin(Math.min(1, Math.sqrt(h))));
}
