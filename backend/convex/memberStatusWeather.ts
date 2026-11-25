import { v } from "convex/values";
import { internal } from "./_generated/api";
import { internalAction, internalMutation, internalQuery } from "./_generated/server";
import {
  findMemberStatus,
  weatherChangeIsVisible,
  weatherLookupPosition,
  writeMemberStatus,
} from "./lib/memberStatus";
import { enqueueLockScreenRefreshForPartner, LOCK_SCREEN_STATUS_DELAY_SECONDS } from "./lib/notifications";
import { nowIso } from "./lib/time";
import { currentWeatherUrl, parseCurrentWeather, readWeatherKitConfig, weatherKitJwt } from "./lib/weatherKit";

// The server looks up the current weather where a person last shared their position and stores it
// for the partner (`requestWeatherLookup` asks). The arguments carry ids only, because Convex keeps
// a scheduled function's arguments, and nothing here logs a position or the request URL.

const LOOKUP_TIMEOUT_MS = 10_000;

/** The position to look the weather up at, or null when the lookup may no longer run. */
export const weather_lookup_position = internalQuery({
  args: { couple_id: v.string(), user_id: v.string(), now: v.string() },
  handler: async (ctx, args) => {
    const position = await weatherLookupPosition(ctx, args.couple_id, args.user_id, args.now);
    return position && { latitude: position.latitude, longitude: position.longitude };
  },
});

/**
 * Stores weather a lookup found, unless sharing changed while it ran: a pause, sharing turned off,
 * the relationship ended or the position aged. A lookup older than the stored weather changes
 * nothing. Returns whether it was stored.
 */
export const store_weather = internalMutation({
  args: {
    couple_id: v.string(),
    user_id: v.string(),
    weather: v.object({
      temperature_c: v.number(),
      condition: v.string(),
      symbol: v.string(),
      is_daylight: v.boolean(),
      reported_at: v.string(),
    }),
  },
  handler: async (ctx, { couple_id: coupleId, user_id: userId, weather }) => {
    if (!(await weatherLookupPosition(ctx, coupleId, userId, nowIso()))) return false;
    const existing = await findMemberStatus(ctx, coupleId, userId);
    if (existing?.weather !== undefined && existing.weather.reported_at >= weather.reported_at) return false;
    await writeMemberStatus(ctx, coupleId, userId, existing, { weather });
    if (weatherChangeIsVisible(existing?.weather, weather)) {
      await enqueueLockScreenRefreshForPartner(ctx, {
        couple_id: coupleId,
        actor_user_id: userId,
        delay_seconds: LOCK_SCREEN_STATUS_DELAY_SECONDS,
        lane: "status",
      });
    }
    return true;
  },
});

/** Asks WeatherKit for the current weather at the person's position and stores it. */
export const look_up_weather = internalAction({
  args: { couple_id: v.string(), user_id: v.string() },
  handler: async (ctx, args): Promise<null> => {
    const { config, missing } = readWeatherKitConfig(process.env);
    if (!config) {
      // Local backends have no WeatherKit key. The weather stays as it was.
      console.error("weather lookup is not configured", { missing });
      return null;
    }
    const position = await ctx.runQuery(internal.memberStatusWeather.weather_lookup_position, {
      ...args,
      now: nowIso(),
    });
    if (!position) return null;
    let response: Response;
    try {
      response = await fetch(currentWeatherUrl(position.latitude, position.longitude), {
        headers: { Authorization: `Bearer ${await weatherKitJwt(config, Math.floor(Date.now() / 1000))}` },
        signal: AbortSignal.timeout(LOOKUP_TIMEOUT_MS),
      });
    } catch (error) {
      console.error("weather lookup failed", { error: error instanceof Error ? error.name : "unknown" });
      return null;
    }
    if (!response.ok) {
      console.error("weather lookup failed", { status: response.status });
      return null;
    }
    const weather = parseCurrentWeather(await response.json().catch(() => null));
    if (!weather) {
      console.error("weather lookup gave no current weather");
      return null;
    }
    await ctx.runMutation(internal.memberStatusWeather.store_weather, { ...args, weather });
    return null;
  },
});
