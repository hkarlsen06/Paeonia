/* eslint-disable */
/**
 * Generated `api` utility.
 *
 * THIS CODE IS AUTOMATICALLY GENERATED.
 *
 * To regenerate, run `npx convex dev`.
 * @module
 */

import type * as access from "../access.js";
import type * as accountDeletion from "../accountDeletion.js";
import type * as admin from "../admin.js";
import type * as analytics from "../analytics.js";
import type * as appPresence from "../appPresence.js";
import type * as avatarDecorations from "../avatarDecorations.js";
import type * as backup from "../backup.js";
import type * as badges from "../badges.js";
import type * as boardGames from "../boardGames.js";
import type * as calls from "../calls.js";
import type * as catalog from "../catalog.js";
import type * as chatPresence from "../chatPresence.js";
import type * as consensio from "../consensio.js";
import type * as countdowns from "../countdowns.js";
import type * as crons from "../crons.js";
import type * as daily from "../daily.js";
import type * as dailyQuestionChat from "../dailyQuestionChat.js";
import type * as dataExport from "../dataExport.js";
import type * as dataExportBuild from "../dataExportBuild.js";
import type * as dataExportStatus from "../dataExportStatus.js";
import type * as dateReminders from "../dateReminders.js";
import type * as drawAndGuess from "../drawAndGuess.js";
import type * as entitlementGrants from "../entitlementGrants.js";
import type * as exquisiteCorpse from "../exquisiteCorpse.js";
import type * as favorites from "../favorites.js";
import type * as firstDay from "../firstDay.js";
import type * as gameConversations from "../gameConversations.js";
import type * as gameHooks from "../gameHooks.js";
import type * as games from "../games.js";
import type * as guessMySpot from "../guessMySpot.js";
import type * as hearts from "../hearts.js";
import type * as http from "../http.js";
import type * as identity from "../identity.js";
import type * as letters from "../letters.js";
import type * as lib_access from "../lib/access.js";
import type * as lib_accessSnapshot from "../lib/accessSnapshot.js";
import type * as lib_accountDeletion from "../lib/accountDeletion.js";
import type * as lib_accountDeletionProviders from "../lib/accountDeletionProviders.js";
import type * as lib_adminAlerts from "../lib/adminAlerts.js";
import type * as lib_admins from "../lib/admins.js";
import type * as lib_analyticsDeletions from "../lib/analyticsDeletions.js";
import type * as lib_apns from "../lib/apns.js";
import type * as lib_appleNotificationVerifier from "../lib/appleNotificationVerifier.js";
import type * as lib_appleStoreKit from "../lib/appleStoreKit.js";
import type * as lib_auth from "../lib/auth.js";
import type * as lib_backgroundWorkpool from "../lib/backgroundWorkpool.js";
import type * as lib_badges from "../lib/badges.js";
import type * as lib_bans from "../lib/bans.js";
import type * as lib_boardGameBackend from "../lib/boardGameBackend.js";
import type * as lib_boardGameRules from "../lib/boardGameRules.js";
import type * as lib_boardGameStore from "../lib/boardGameStore.js";
import type * as lib_boardGames from "../lib/boardGames.js";
import type * as lib_calls from "../lib/calls.js";
import type * as lib_clientOperationArgs from "../lib/clientOperationArgs.js";
import type * as lib_clientOperations from "../lib/clientOperations.js";
import type * as lib_connectFour from "../lib/connectFour.js";
import type * as lib_consensio from "../lib/consensio.js";
import type * as lib_coupleDates from "../lib/coupleDates.js";
import type * as lib_coupleDays from "../lib/coupleDays.js";
import type * as lib_crypto from "../lib/crypto.js";
import type * as lib_dailyAnswers from "../lib/dailyAnswers.js";
import type * as lib_dailyPartnerPush from "../lib/dailyPartnerPush.js";
import type * as lib_dailyQuestionRounds from "../lib/dailyQuestionRounds.js";
import type * as lib_dailyQuestions from "../lib/dailyQuestions.js";
import type * as lib_dataExportFiles from "../lib/dataExportFiles.js";
import type * as lib_dataExportPlan from "../lib/dataExportPlan.js";
import type * as lib_dataExportReadme from "../lib/dataExportReadme.js";
import type * as lib_dataExportRegistry from "../lib/dataExportRegistry.js";
import type * as lib_dateReminders from "../lib/dateReminders.js";
import type * as lib_db from "../lib/db.js";
import type * as lib_deepLinks from "../lib/deepLinks.js";
import type * as lib_dotsAndBoxes from "../lib/dotsAndBoxes.js";
import type * as lib_drawAndGuess from "../lib/drawAndGuess.js";
import type * as lib_entitlements from "../lib/entitlements.js";
import type * as lib_errors from "../lib/errors.js";
import type * as lib_exquisiteCorpse from "../lib/exquisiteCorpse.js";
import type * as lib_exquisiteCorpseIdeas from "../lib/exquisiteCorpseIdeas.js";
import type * as lib_favoriteRows from "../lib/favoriteRows.js";
import type * as lib_favorites from "../lib/favorites.js";
import type * as lib_firstDay from "../lib/firstDay.js";
import type * as lib_gameChatSubjects from "../lib/gameChatSubjects.js";
import type * as lib_gameChatTimeline from "../lib/gameChatTimeline.js";
import type * as lib_gameDrawingDescriptions from "../lib/gameDrawingDescriptions.js";
import type * as lib_gameMediaReferences from "../lib/gameMediaReferences.js";
import type * as lib_gamePlayDays from "../lib/gamePlayDays.js";
import type * as lib_gameRegistry from "../lib/gameRegistry.js";
import type * as lib_gameWords from "../lib/gameWords.js";
import type * as lib_games from "../lib/games.js";
import type * as lib_guessMySpot from "../lib/guessMySpot.js";
import type * as lib_hearts from "../lib/hearts.js";
import type * as lib_ids from "../lib/ids.js";
import type * as lib_inviteCodes from "../lib/inviteCodes.js";
import type * as lib_json from "../lib/json.js";
import type * as lib_letters from "../lib/letters.js";
import type * as lib_liveActivities from "../lib/liveActivities.js";
import type * as lib_liveTicket from "../lib/liveTicket.js";
import type * as lib_locationPause from "../lib/locationPause.js";
import type * as lib_lockScreenState from "../lib/lockScreenState.js";
import type * as lib_lookBack from "../lib/lookBack.js";
import type * as lib_ludo from "../lib/ludo.js";
import type * as lib_mediaAlternatives from "../lib/mediaAlternatives.js";
import type * as lib_mediaAssetState from "../lib/mediaAssetState.js";
import type * as lib_mediaAssets from "../lib/mediaAssets.js";
import type * as lib_mediaOrphans from "../lib/mediaOrphans.js";
import type * as lib_mindMeld from "../lib/mindMeld.js";
import type * as lib_notificationCopy from "../lib/notificationCopy.js";
import type * as lib_notificationState from "../lib/notificationState.js";
import type * as lib_notifications from "../lib/notifications.js";
import type * as lib_pairingInviteReminder from "../lib/pairingInviteReminder.js";
import type * as lib_partnerNames from "../lib/partnerNames.js";
import type * as lib_piccante from "../lib/piccante.js";
import type * as lib_places from "../lib/places.js";
import type * as lib_presence from "../lib/presence.js";
import type * as lib_privateTopics from "../lib/privateTopics.js";
import type * as lib_profiles from "../lib/profiles.js";
import type * as lib_pushStatus from "../lib/pushStatus.js";
import type * as lib_questionTime from "../lib/questionTime.js";
import type * as lib_questionTimeStatus from "../lib/questionTimeStatus.js";
import type * as lib_rateLimits from "../lib/rateLimits.js";
import type * as lib_reactions from "../lib/reactions.js";
import type * as lib_recap from "../lib/recap.js";
import type * as lib_relationshipBlock from "../lib/relationshipBlock.js";
import type * as lib_relationshipCleanup from "../lib/relationshipCleanup.js";
import type * as lib_relationshipEnd from "../lib/relationshipEnd.js";
import type * as lib_relationshipRecords from "../lib/relationshipRecords.js";
import type * as lib_relationshipRestore from "../lib/relationshipRestore.js";
import type * as lib_relationshipState from "../lib/relationshipState.js";
import type * as lib_reportTargets from "../lib/reportTargets.js";
import type * as lib_reports from "../lib/reports.js";
import type * as lib_reviewAccess from "../lib/reviewAccess.js";
import type * as lib_search from "../lib/search.js";
import type * as lib_storekit from "../lib/storekit.js";
import type * as lib_storyChain from "../lib/storyChain.js";
import type * as lib_streakDeadlines from "../lib/streakDeadlines.js";
import type * as lib_streaks from "../lib/streaks.js";
import type * as lib_subscriptionNotices from "../lib/subscriptionNotices.js";
import type * as lib_syncEvents from "../lib/syncEvents.js";
import type * as lib_terms from "../lib/terms.js";
import type * as lib_text from "../lib/text.js";
import type * as lib_threadMessageProjection from "../lib/threadMessageProjection.js";
import type * as lib_threadSubjects from "../lib/threadSubjects.js";
import type * as lib_threadUnread from "../lib/threadUnread.js";
import type * as lib_time from "../lib/time.js";
import type * as lib_together from "../lib/together.js";
import type * as lib_topicCatalog from "../lib/topicCatalog.js";
import type * as lib_topics from "../lib/topics.js";
import type * as lib_ultimateTicTacToe from "../lib/ultimateTicTacToe.js";
import type * as lib_validators from "../lib/validators.js";
import type * as lib_visits from "../lib/visits.js";
import type * as lib_widgetDrawings from "../lib/widgetDrawings.js";
import type * as lib_zip from "../lib/zip.js";
import type * as liveActivities from "../liveActivities.js";
import type * as location from "../location.js";
import type * as lookBack from "../lookBack.js";
import type * as media from "../media.js";
import type * as memories from "../memories.js";
import type * as mindMeld from "../mindMeld.js";
import type * as moderation from "../moderation.js";
import type * as notificationState from "../notificationState.js";
import type * as pairing from "../pairing.js";
import type * as pairingReminders from "../pairingReminders.js";
import type * as partnerNickname from "../partnerNickname.js";
import type * as piccante from "../piccante.js";
import type * as push from "../push.js";
import type * as pushQueue from "../pushQueue.js";
import type * as questionTime from "../questionTime.js";
import type * as reactions from "../reactions.js";
import type * as recap from "../recap.js";
import type * as relationship from "../relationship.js";
import type * as relationshipJobs from "../relationshipJobs.js";
import type * as reports from "../reports.js";
import type * as retention from "../retention.js";
import type * as review from "../review.js";
import type * as search from "../search.js";
import type * as storekit from "../storekit.js";
import type * as storekitNode from "../storekitNode.js";
import type * as stories from "../stories.js";
import type * as storyChain from "../storyChain.js";
import type * as streaks from "../streaks.js";
import type * as threads from "../threads.js";
import type * as topics from "../topics.js";
import type * as visits from "../visits.js";
import type * as widget from "../widget.js";

import type {
  ApiFromModules,
  FilterApi,
  FunctionReference,
} from "convex/server";

declare const fullApi: ApiFromModules<{
  access: typeof access;
  accountDeletion: typeof accountDeletion;
  admin: typeof admin;
  analytics: typeof analytics;
  appPresence: typeof appPresence;
  avatarDecorations: typeof avatarDecorations;
  backup: typeof backup;
  badges: typeof badges;
  boardGames: typeof boardGames;
  calls: typeof calls;
  catalog: typeof catalog;
  chatPresence: typeof chatPresence;
  consensio: typeof consensio;
  countdowns: typeof countdowns;
  crons: typeof crons;
  daily: typeof daily;
  dailyQuestionChat: typeof dailyQuestionChat;
  dataExport: typeof dataExport;
  dataExportBuild: typeof dataExportBuild;
  dataExportStatus: typeof dataExportStatus;
  dateReminders: typeof dateReminders;
  drawAndGuess: typeof drawAndGuess;
  entitlementGrants: typeof entitlementGrants;
  exquisiteCorpse: typeof exquisiteCorpse;
  favorites: typeof favorites;
  firstDay: typeof firstDay;
  gameConversations: typeof gameConversations;
  gameHooks: typeof gameHooks;
  games: typeof games;
  guessMySpot: typeof guessMySpot;
  hearts: typeof hearts;
  http: typeof http;
  identity: typeof identity;
  letters: typeof letters;
  "lib/access": typeof lib_access;
  "lib/accessSnapshot": typeof lib_accessSnapshot;
  "lib/accountDeletion": typeof lib_accountDeletion;
  "lib/accountDeletionProviders": typeof lib_accountDeletionProviders;
  "lib/adminAlerts": typeof lib_adminAlerts;
  "lib/admins": typeof lib_admins;
  "lib/analyticsDeletions": typeof lib_analyticsDeletions;
  "lib/apns": typeof lib_apns;
  "lib/appleNotificationVerifier": typeof lib_appleNotificationVerifier;
  "lib/appleStoreKit": typeof lib_appleStoreKit;
  "lib/auth": typeof lib_auth;
  "lib/backgroundWorkpool": typeof lib_backgroundWorkpool;
  "lib/badges": typeof lib_badges;
  "lib/bans": typeof lib_bans;
  "lib/boardGameBackend": typeof lib_boardGameBackend;
  "lib/boardGameRules": typeof lib_boardGameRules;
  "lib/boardGameStore": typeof lib_boardGameStore;
  "lib/boardGames": typeof lib_boardGames;
  "lib/calls": typeof lib_calls;
  "lib/clientOperationArgs": typeof lib_clientOperationArgs;
  "lib/clientOperations": typeof lib_clientOperations;
  "lib/connectFour": typeof lib_connectFour;
  "lib/consensio": typeof lib_consensio;
  "lib/coupleDates": typeof lib_coupleDates;
  "lib/coupleDays": typeof lib_coupleDays;
  "lib/crypto": typeof lib_crypto;
  "lib/dailyAnswers": typeof lib_dailyAnswers;
  "lib/dailyPartnerPush": typeof lib_dailyPartnerPush;
  "lib/dailyQuestionRounds": typeof lib_dailyQuestionRounds;
  "lib/dailyQuestions": typeof lib_dailyQuestions;
  "lib/dataExportFiles": typeof lib_dataExportFiles;
  "lib/dataExportPlan": typeof lib_dataExportPlan;
  "lib/dataExportReadme": typeof lib_dataExportReadme;
  "lib/dataExportRegistry": typeof lib_dataExportRegistry;
  "lib/dateReminders": typeof lib_dateReminders;
  "lib/db": typeof lib_db;
  "lib/deepLinks": typeof lib_deepLinks;
  "lib/dotsAndBoxes": typeof lib_dotsAndBoxes;
  "lib/drawAndGuess": typeof lib_drawAndGuess;
  "lib/entitlements": typeof lib_entitlements;
  "lib/errors": typeof lib_errors;
  "lib/exquisiteCorpse": typeof lib_exquisiteCorpse;
  "lib/exquisiteCorpseIdeas": typeof lib_exquisiteCorpseIdeas;
  "lib/favoriteRows": typeof lib_favoriteRows;
  "lib/favorites": typeof lib_favorites;
  "lib/firstDay": typeof lib_firstDay;
  "lib/gameChatSubjects": typeof lib_gameChatSubjects;
  "lib/gameChatTimeline": typeof lib_gameChatTimeline;
  "lib/gameDrawingDescriptions": typeof lib_gameDrawingDescriptions;
  "lib/gameMediaReferences": typeof lib_gameMediaReferences;
  "lib/gamePlayDays": typeof lib_gamePlayDays;
  "lib/gameRegistry": typeof lib_gameRegistry;
  "lib/gameWords": typeof lib_gameWords;
  "lib/games": typeof lib_games;
  "lib/guessMySpot": typeof lib_guessMySpot;
  "lib/hearts": typeof lib_hearts;
  "lib/ids": typeof lib_ids;
  "lib/inviteCodes": typeof lib_inviteCodes;
  "lib/json": typeof lib_json;
  "lib/letters": typeof lib_letters;
  "lib/liveActivities": typeof lib_liveActivities;
  "lib/liveTicket": typeof lib_liveTicket;
  "lib/locationPause": typeof lib_locationPause;
  "lib/lockScreenState": typeof lib_lockScreenState;
  "lib/lookBack": typeof lib_lookBack;
  "lib/ludo": typeof lib_ludo;
  "lib/mediaAlternatives": typeof lib_mediaAlternatives;
  "lib/mediaAssetState": typeof lib_mediaAssetState;
  "lib/mediaAssets": typeof lib_mediaAssets;
  "lib/mediaOrphans": typeof lib_mediaOrphans;
  "lib/mindMeld": typeof lib_mindMeld;
  "lib/notificationCopy": typeof lib_notificationCopy;
  "lib/notificationState": typeof lib_notificationState;
  "lib/notifications": typeof lib_notifications;
  "lib/pairingInviteReminder": typeof lib_pairingInviteReminder;
  "lib/partnerNames": typeof lib_partnerNames;
  "lib/piccante": typeof lib_piccante;
  "lib/places": typeof lib_places;
  "lib/presence": typeof lib_presence;
  "lib/privateTopics": typeof lib_privateTopics;
  "lib/profiles": typeof lib_profiles;
  "lib/pushStatus": typeof lib_pushStatus;
  "lib/questionTime": typeof lib_questionTime;
  "lib/questionTimeStatus": typeof lib_questionTimeStatus;
  "lib/rateLimits": typeof lib_rateLimits;
  "lib/reactions": typeof lib_reactions;
  "lib/recap": typeof lib_recap;
  "lib/relationshipBlock": typeof lib_relationshipBlock;
  "lib/relationshipCleanup": typeof lib_relationshipCleanup;
  "lib/relationshipEnd": typeof lib_relationshipEnd;
  "lib/relationshipRecords": typeof lib_relationshipRecords;
  "lib/relationshipRestore": typeof lib_relationshipRestore;
  "lib/relationshipState": typeof lib_relationshipState;
  "lib/reportTargets": typeof lib_reportTargets;
  "lib/reports": typeof lib_reports;
  "lib/reviewAccess": typeof lib_reviewAccess;
  "lib/search": typeof lib_search;
  "lib/storekit": typeof lib_storekit;
  "lib/storyChain": typeof lib_storyChain;
  "lib/streakDeadlines": typeof lib_streakDeadlines;
  "lib/streaks": typeof lib_streaks;
  "lib/subscriptionNotices": typeof lib_subscriptionNotices;
  "lib/syncEvents": typeof lib_syncEvents;
  "lib/terms": typeof lib_terms;
  "lib/text": typeof lib_text;
  "lib/threadMessageProjection": typeof lib_threadMessageProjection;
  "lib/threadSubjects": typeof lib_threadSubjects;
  "lib/threadUnread": typeof lib_threadUnread;
  "lib/time": typeof lib_time;
  "lib/together": typeof lib_together;
  "lib/topicCatalog": typeof lib_topicCatalog;
  "lib/topics": typeof lib_topics;
  "lib/ultimateTicTacToe": typeof lib_ultimateTicTacToe;
  "lib/validators": typeof lib_validators;
  "lib/visits": typeof lib_visits;
  "lib/widgetDrawings": typeof lib_widgetDrawings;
  "lib/zip": typeof lib_zip;
  liveActivities: typeof liveActivities;
  location: typeof location;
  lookBack: typeof lookBack;
  media: typeof media;
  memories: typeof memories;
  mindMeld: typeof mindMeld;
  moderation: typeof moderation;
  notificationState: typeof notificationState;
  pairing: typeof pairing;
  pairingReminders: typeof pairingReminders;
  partnerNickname: typeof partnerNickname;
  piccante: typeof piccante;
  push: typeof push;
  pushQueue: typeof pushQueue;
  questionTime: typeof questionTime;
  reactions: typeof reactions;
  recap: typeof recap;
  relationship: typeof relationship;
  relationshipJobs: typeof relationshipJobs;
  reports: typeof reports;
  retention: typeof retention;
  review: typeof review;
  search: typeof search;
  storekit: typeof storekit;
  storekitNode: typeof storekitNode;
  stories: typeof stories;
  storyChain: typeof storyChain;
  streaks: typeof streaks;
  threads: typeof threads;
  topics: typeof topics;
  visits: typeof visits;
  widget: typeof widget;
}>;

/**
 * A utility for referencing Convex functions in your app's public API.
 *
 * Usage:
 * ```js
 * const myFunctionReference = api.myModule.myFunction;
 * ```
 */
export declare const api: FilterApi<
  typeof fullApi,
  FunctionReference<any, "public">
>;

/**
 * A utility for referencing Convex functions in your app's internal API.
 *
 * Usage:
 * ```js
 * const myFunctionReference = internal.myModule.myFunction;
 * ```
 */
export declare const internal: FilterApi<
  typeof fullApi,
  FunctionReference<any, "internal">
>;

export declare const components: {
  pushWorkpool: import("@convex-dev/workpool/_generated/component.js").ComponentApi<"pushWorkpool">;
  backgroundWorkpool: import("@convex-dev/workpool/_generated/component.js").ComponentApi<"backgroundWorkpool">;
  rateLimiter: import("@convex-dev/rate-limiter/_generated/component.js").ComponentApi<"rateLimiter">;
  presence: import("@convex-dev/presence/_generated/component.js").ComponentApi<"presence">;
};
