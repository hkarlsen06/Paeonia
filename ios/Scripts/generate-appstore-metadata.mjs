#!/usr/bin/env bun

import fs from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";

import { compareVersions, seedVersionMetadata } from "./appstore-metadata-files.mjs";

const __dirname = path.dirname(fileURLToPath(import.meta.url));

const METADATA_SOURCE_PATH = path.join(__dirname, "appstore-metadata-source.json");
const METADATA_OUTPUT_PATH = path.join(__dirname, "../app-store/metadata");

const versionConfig = await fs.readFile(path.join(__dirname, "../Version.xcconfig"), "utf8");
const VERSION = versionConfig.match(/^MARKETING_VERSION\s*=\s*(\S+)/m)?.[1];
if (!/^\d+(?:\.\d+){1,2}$/.test(VERSION ?? "")) throw new Error("MARKETING_VERSION must be a numeric App Store version");
const APP_INFO_FIELDS = { name: "name", subtitle: "subtitle" };
const VERSION_FIELDS = {
  description: "description", keywords: "keywords", promotional_text: "promotionalText", release_notes: "whatsNew",
};

const args = process.argv.slice(2);
const validateOnly = args.includes("--validate-only");
const sourceOnly = args.includes("--source-only");

// en-GB lists only its own keywords and takes every other field from en. Norway's
// storefront searches Norwegian and British English, so en-GB adds a second keyword
// field there, and Apple does not combine words across locales.
const SOURCE_LOCALES = ["en", "en-GB", "nb"];

const ASC_FOLDER_MAP = { en: "en-US", "en-GB": "en-GB", nb: "no" };

const FIELD_LIMITS = {
  name: 30,
  subtitle: 30,
  promotional_text: 170,
  description: 4000,
  keywords: 100,
  release_notes: 4000
};

// App Store Connect refuses What's New on an app's first version, so it is written only
// once an earlier version's metadata exists.
const IS_FIRST_VERSION = !(await fs.readdir(path.join(METADATA_OUTPUT_PATH, "version")).catch(() => []))
  .some((name) => /^\d+(?:\.\d+){1,2}$/.test(name) && compareVersions(name, VERSION) < 0);
const FIELDS = ["name", "subtitle", "promotional_text", "description", "keywords", ...(IS_FIRST_VERSION ? [] : ["release_notes"])];

function validateMetadata(metadata, locale, fields = FIELDS) {
  const errors = [];

  for (const field of fields) {
    const value = metadata[field];
    const limit = FIELD_LIMITS[field];

    if (value === undefined || value === null || value === "") {
      errors.push(`[${locale}] Missing required field: ${field}`);
      continue;
    }

    // Apple counts the keyword field in bytes, so æ, ø and å cost two each.
    const size = field === "keywords" ? Buffer.byteLength(value, "utf8") : value.length;
    if (size > limit) {
      const unit = field === "keywords" ? "bytes" : "characters";
      errors.push(`[${locale}] ${field} exceeds limit: ${size}/${limit} ${unit}`);
    }
  }

  // Apple already searches the words in the name and subtitle, so a keyword that repeats one is wasted.
  if (metadata.keywords && metadata.name && metadata.subtitle) {
    const shown = new Set(`${metadata.name} ${metadata.subtitle}`.toLowerCase().match(/[\p{L}\p{N}]+/gu));
    const repeated = metadata.keywords.split(",").filter((keyword) => shown.has(keyword.trim().toLowerCase()));
    if (repeated.length > 0) {
      errors.push(`[${locale}] keywords repeat words from the name or subtitle: ${repeated.join(", ")}`);
    }
  }

  return errors;
}

function keywordOverlap(first, second) {
  const words = new Set(first.split(","));
  return second.split(",").filter((keyword) => words.has(keyword));
}

async function readMetadataJSON(file) {
  try {
    return JSON.parse(await fs.readFile(file, "utf8"));
  } catch (error) {
    if (error.code === "ENOENT") return {};
    throw error;
  }
}

/**
 * Write metadata files for a locale
 * Only writes fields present in the metadata object (skips missing keys)
 */
async function writeMetadataFiles(folderName, metadata) {
  for (const [scope, mapping] of [["app-info", APP_INFO_FIELDS], [`version/${VERSION}`, VERSION_FIELDS]]) {
    const file = path.join(METADATA_OUTPUT_PATH, scope, `${folderName}.json`);
    const data = await readMetadataJSON(file);
    for (const [field, key] of Object.entries(mapping)) {
      if (field === "release_notes" && IS_FIRST_VERSION) delete data[key];
      else if (field in metadata) data[key] = metadata[field] || "";
    }
    await fs.mkdir(path.dirname(file), { recursive: true });
    await fs.writeFile(file, JSON.stringify(data, null, 2) + "\n", "utf8");
  }
}

async function main() {
  console.log("App Store Metadata Generator");
  console.log("============================\n");

  const sourceData = JSON.parse(await fs.readFile(METADATA_SOURCE_PATH, "utf-8"));
  const metadata = {
    ...sourceData.metadata,
    "en-GB": { ...sourceData.metadata.en, ...sourceData.metadata["en-GB"] }
  };
  const validationErrors = [];

  for (const locale of SOURCE_LOCALES) {
    if (!metadata[locale]) {
      validationErrors.push(`Missing source metadata for locale: ${locale}`);
      continue;
    }
    validationErrors.push(...validateMetadata(metadata[locale], locale));
  }
  const sharedKeywords = keywordOverlap(metadata.en.keywords, metadata["en-GB"].keywords);
  if (sharedKeywords.length > 0) {
    validationErrors.push(`[en-GB] keywords repeat en keywords: ${sharedKeywords.join(", ")}`);
  }

  if (validationErrors.length > 0) {
    console.error("Validation errors:");
    validationErrors.forEach((error) => console.error(`  - ${error}`));
    process.exit(1);
  }

  if (validateOnly) {
    console.log("Source metadata validation passed.");
    return;
  }

  await seedVersionMetadata(METADATA_OUTPUT_PATH, VERSION);

  console.log("Writing source locale metadata...");
  for (const locale of SOURCE_LOCALES) {
    const folderName = ASC_FOLDER_MAP[locale];
    await writeMetadataFiles(folderName, metadata[locale]);
    console.log(`  ${folderName}`);
  }

  if (sourceOnly) console.log("\nSource-only metadata generation complete.");
}

main().catch((error) => {
  console.error("Fatal error:", error.message);
  process.exit(1);
});
