import { listActiveMembers } from "./access";
import { withTouch, type WriterCtx } from "./db";
import { choiceMetadata, nextChoice } from "./locationConsent";
import { locationPreference } from "./locationPause";
import { latestPosition } from "./locationProtection";
import { findMemberStatus } from "./memberStatus";
import { findProfile } from "./profiles";

/** Run in the mutual acceptance transaction. A retired fix cannot authorize weather or
 * a meeting, even if both people retained the key. Never carry a lost owner's opt-in
 * across a fresh start, including a paused grant or a choice still queued on a phone. */
export async function resumeLocation(ctx: WriterCtx, couple: string, lost: Set<string>, now: string): Promise<void> {
  for (const { user_id: owner } of await listActiveMembers(ctx, couple)) {
    const [fix, choice, status, profile] = await Promise.all([
      latestPosition(ctx, couple, owner), locationPreference(ctx, couple, owner),
      findMemberStatus(ctx, couple, owner), findProfile(ctx, owner),
    ]);
    const reset = lost.has(owner);
    if (fix) await ctx.db.delete(fix._id);
    if (reset || (choice?.is_enabled && (!choice.choice_at || choice.consent_version !== "location-sharing-v4"))) {
      const off = {
        ...choiceMetadata(choice, false, undefined, now, fix?.captured_at),
        is_enabled: false, enabled_at: undefined, disabled_at: now, paused_until: undefined,
        updates_while_closed: false, consent_version: undefined,
        location_permission: undefined, device_state_reported_at: undefined, updated_at: now,
      };
      if (choice) await ctx.db.patch(choice._id, off);
      else await ctx.db.insert("location_sharing_preferences", {
        ...off, couple_id: couple, user_id: owner, source: "foreground_open", created_at: now,
      });
    } else if (choice && (fix || choice.is_enabled)) {
      // A queued fix could be signed again. Keep both a fast clock's high-water mark
      // and the full exclusion interval of any ongoing pause.
      const rejected_through = [choice.rejected_through, fix?.captured_at]
        .reduce<string>((latest, time) => time && time > latest ? time : latest, now);
      await ctx.db.patch(choice._id, { rejected_through, updated_at: now });
    }

    if (status) {
      // Busy time belongs to the author. Keep their signed override and push schedule
      // while they still have its key. Other readers may lack the earlier shared key.
      const sealed_talk = reset ? undefined : status.sealed_talk;
      if (!sealed_talk && !status.left_app_at) await ctx.db.delete(status._id);
      else await ctx.db.patch(status._id, {
        sealed_talk, sealed_battery: undefined, battery: undefined, weather: undefined, updated_at: now,
      });
    }
    if (!profile || profile.deleted_at) continue;
    const resetBattery = reset || !profile.battery_choice_at || profile.shares_battery === undefined;
    if (resetBattery || profile.talk_status || status?.sealed_battery) {
      const prior = profile.battery_choice_at;
      const reading = status?.sealed_battery?.reported_at;
      const boundary = reading && (!prior || reading > prior) ? reading : prior;
      await ctx.db.patch(profile._id, withTouch(profile, {
        talk_status: undefined,
        ...(resetBattery && { shares_battery: false }),
        battery_choice_at: nextChoice(boundary, now),
      }));
    }
  }
}
