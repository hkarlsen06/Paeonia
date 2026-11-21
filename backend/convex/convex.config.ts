import presence from "@convex-dev/presence/convex.config.js";
import rateLimiter from "@convex-dev/rate-limiter/convex.config.js";
import workpool from "@convex-dev/workpool/convex.config.js";
import { defineApp } from "convex/server";

const app = defineApp();
// Sends APNs pushes. See push.ts.
app.use(workpool, { name: "pushWorkpool" });
// Report snapshot copies, media blob deletes, and Clerk account deletes.
app.use(workpool, { name: "backgroundWorkpool" });
// PostHog deletes when someone stops sharing usage statistics. See analytics.ts.
app.use(workpool, { name: "analyticsWorkpool" });
// "Download my data" builds, one step at a time. See lib/dataExportWorkpool.ts.
app.use(workpool, { name: "dataExportWorkpool" });
app.use(rateLimiter);
app.use(presence);

export default app;
