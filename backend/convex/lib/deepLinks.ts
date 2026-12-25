import type { GameKind } from "./games";

/**
 * The `deeplink` of a push that opens one memory, one story, one letter, a recap or the couple chat. The app reads these in
 * `PaeoniaDeepLink` (ios/PaeoniaApp/Services/Notifications/PaeoniaDeepLink.swift), so change the
 * two together. A push about a comment or a reply passes the flag that opens the conversation too.
 */

/** Opens the memory. With `comments`, also its comments. */
export function memoryDeepLink(memoryId: string, options: { comments?: boolean } = {}): string {
  return `paeonia://memories/memory?memoryId=${memoryId}${options.comments ? "&comments=1" : ""}`;
}

/** Opens the story in the viewer. With `replies`, also its replies. */
export function storyDeepLink(storyId: string, options: { replies?: boolean } = {}): string {
  return `paeonia://stories/story?storyId=${storyId}${options.replies ? "&replies=1" : ""}`;
}

/** Opens the letter in Mail: an unopened one on its envelope, an opened one to read. */
export function letterDeepLink(letterId: string): string {
  return `paeonia://mail/${letterId}`;
}

export function recapDeepLink(anniversaryDate: string): string {
  return `paeonia://recap/${anniversaryDate}`;
}

/** Opens the couple chat, the one chat a couple has that is not about anything in particular. */
export const coupleChatDeepLink = "paeonia://chat";

/** Opens Report a problem in the You tab, where the person's reports and the developer's replies are. */
export const problemReportsDeepLink = "paeonia://settings/problem-reports";

/** The link a game push opens: `paeonia://games/draw-and-guess`, `paeonia://games/mind-meld`, and so on. */
export function gameDeepLink(kind: GameKind): string {
  return `paeonia://games/${kind.replaceAll("_", "-")}`;
}
