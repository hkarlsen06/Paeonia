import { signEs256Jwt } from "./apns";
import type { WeatherStatus } from "./memberStatus";

// The current weather from Apple's WeatherKit REST API (`memberStatusWeather.ts`). The app stores
// and shows a condition as WeatherKit's Swift `WeatherCondition` raw value and an SF Symbol name,
// so this turns Apple's REST answer into that shape.

export type WeatherKitConfig = { keyId: string; teamId: string; serviceId: string; privateKey: string };

/** The WeatherKit settings, or the names that are missing. Local backends have none. */
export function readWeatherKitConfig(
  env: Record<string, string | undefined>,
): { config: WeatherKitConfig; missing: [] } | { config: null; missing: string[] } {
  const values = {
    WEATHERKIT_KEY_ID: env.WEATHERKIT_KEY_ID ?? "",
    WEATHERKIT_TEAM_ID: env.WEATHERKIT_TEAM_ID ?? "",
    WEATHERKIT_SERVICE_ID: env.WEATHERKIT_SERVICE_ID ?? "",
    WEATHERKIT_PRIVATE_KEY: env.WEATHERKIT_PRIVATE_KEY ?? "",
  };
  const missing = Object.entries(values)
    .filter(([, value]) => value === "")
    .map(([name]) => name);
  if (missing.length > 0) return { config: null, missing };
  return {
    config: {
      keyId: values.WEATHERKIT_KEY_ID,
      teamId: values.WEATHERKIT_TEAM_ID,
      serviceId: values.WEATHERKIT_SERVICE_ID,
      privateKey: values.WEATHERKIT_PRIVATE_KEY,
    },
    missing: [],
  };
}

export async function weatherKitJwt(config: WeatherKitConfig, nowSeconds: number): Promise<string> {
  return await signEs256Jwt(
    { alg: "ES256", kid: config.keyId, id: `${config.teamId}.${config.serviceId}` },
    { iss: config.teamId, iat: nowSeconds, exp: nowSeconds + 3600, sub: config.serviceId },
    config.privateKey,
  );
}

/**
 * The request for the current weather. Apple gets the position rounded to two decimals, about a
 * kilometre, which is all the current weather needs.
 */
export function currentWeatherUrl(latitude: number, longitude: number): string {
  const round = (value: number) => (Math.round(value * 100) / 100).toFixed(2);
  return `https://weatherkit.apple.com/api/v1/weather/en/${round(latitude)}/${round(longitude)}?dataSets=currentWeather`;
}

type Condition = { condition: string; day: string; night: string };
const condition = (name: string, day: string, night = day): Condition => ({ condition: name, day, night });

/**
 * Every `WeatherCondition` raw value, with the symbol for day and night. The key is Apple's REST
 * `conditionCode`, which is the raw value with a capital first letter.
 */
const CONDITIONS: Record<string, Condition> = {
  Blizzard: condition("blizzard", "wind.snow"),
  BlowingDust: condition("blowingDust", "sun.dust", "moon.dust"),
  BlowingSnow: condition("blowingSnow", "wind.snow"),
  Breezy: condition("breezy", "wind"),
  Clear: condition("clear", "sun.max", "moon.stars"),
  Cloudy: condition("cloudy", "cloud"),
  Drizzle: condition("drizzle", "cloud.drizzle"),
  Flurries: condition("flurries", "cloud.snow"),
  Foggy: condition("foggy", "cloud.fog"),
  FreezingDrizzle: condition("freezingDrizzle", "cloud.sleet"),
  FreezingRain: condition("freezingRain", "cloud.sleet"),
  Frigid: condition("frigid", "thermometer.snowflake"),
  Hail: condition("hail", "cloud.hail"),
  Haze: condition("haze", "sun.haze", "moon.haze"),
  HeavyRain: condition("heavyRain", "cloud.heavyrain"),
  HeavySnow: condition("heavySnow", "snowflake"),
  Hot: condition("hot", "thermometer.sun"),
  Hurricane: condition("hurricane", "hurricane"),
  IsolatedThunderstorms: condition("isolatedThunderstorms", "cloud.sun.bolt", "cloud.moon.bolt"),
  MostlyClear: condition("mostlyClear", "sun.max", "moon.stars"),
  MostlyCloudy: condition("mostlyCloudy", "cloud"),
  PartlyCloudy: condition("partlyCloudy", "cloud.sun", "cloud.moon"),
  Rain: condition("rain", "cloud.rain"),
  ScatteredThunderstorms: condition("scatteredThunderstorms", "cloud.sun.bolt", "cloud.moon.bolt"),
  Sleet: condition("sleet", "cloud.sleet"),
  Smoky: condition("smoky", "smoke"),
  Snow: condition("snow", "cloud.snow"),
  StrongStorms: condition("strongStorms", "cloud.bolt.rain"),
  SunFlurries: condition("sunFlurries", "sun.snow", "cloud.snow"),
  SunShowers: condition("sunShowers", "cloud.sun.rain", "cloud.moon.rain"),
  Thunderstorms: condition("thunderstorms", "cloud.bolt.rain"),
  TropicalStorm: condition("tropicalStorm", "tropicalstorm"),
  Windy: condition("windy", "wind"),
  WintryMix: condition("wintryMix", "cloud.sleet"),
};

/**
 * Codes Apple's REST documentation lists under other names than the Swift enum. Each maps to the
 * Swift condition that means the same.
 */
const OTHER_NAMES: Record<string, string> = {
  Dust: "BlowingDust",
  Fog: "Foggy",
  Smoke: "Smoky",
  Thunderstorm: "Thunderstorms",
  SevereThunderstorm: "StrongStorms",
  Tornado: "StrongStorms",
  Showers: "Rain",
  ScatteredShowers: "SunShowers",
  SnowShowers: "Flurries",
  ScatteredSnowShowers: "SunFlurries",
  MixedRainAndSleet: "WintryMix",
  MixedRainAndSnow: "WintryMix",
  MixedRainfall: "WintryMix",
  MixedSnowAndSleet: "WintryMix",
};

/** A code this table does not know yet still shows its temperature, with a plain cloud. */
const UNKNOWN_SYMBOL = "cloud";

/**
 * The stored weather from WeatherKit's REST answer, or null when it holds no current weather Paeonia
 * can show.
 */
export function parseCurrentWeather(body: unknown): WeatherStatus | null {
  const current = (body as { currentWeather?: Record<string, unknown> } | null)?.currentWeather;
  if (!current) return null;
  const { temperature, conditionCode, daylight, asOf } = current;
  if (
    typeof temperature !== "number" ||
    !Number.isFinite(temperature) ||
    temperature < -90 ||
    temperature > 60 ||
    typeof conditionCode !== "string" ||
    !/^[A-Za-z]{1,40}$/.test(conditionCode) ||
    typeof asOf !== "string" ||
    Number.isNaN(Date.parse(asOf))
  ) {
    return null;
  }
  const isDaylight = daylight !== false;
  const known = CONDITIONS[OTHER_NAMES[conditionCode] ?? conditionCode];
  return {
    temperature_c: Math.round(temperature * 10) / 10,
    condition: known?.condition ?? conditionCode.charAt(0).toLowerCase() + conditionCode.slice(1),
    symbol: known ? (isDaylight ? known.day : known.night) : UNKNOWN_SYMBOL,
    is_daylight: isDaylight,
    reported_at: new Date(asOf).toISOString(),
  };
}
