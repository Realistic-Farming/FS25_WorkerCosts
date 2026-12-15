// l10n-debt-keys.mjs: the unpaid-wage debt texts (WC-166) are in all 26 languages, and every
// language keeps the placeholders its English text has.
//
// WorkerCosts keeps its strings inline in modDesc.xml (see l10n-once.mjs). The debt notices
// pass through string.format in WorkerWageDebt.lua, so a language that dropped a %s or %d,
// swapped their order, or wrote a bare % would raise at the moment the player is refused.
// The repo's language list is the 26 translation files in translations/.
//
// Exit 0 when every key has all languages with the English placeholders; 1 otherwise.
// Usage: node tools/test/l10n-debt-keys.mjs [repo root]
import { readFileSync, readdirSync } from "node:fs";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";

const root = process.argv[2] || join(dirname(fileURLToPath(import.meta.url)), "..", "..");
const modDesc = readFileSync(join(root, "modDesc.xml"), "utf8");
const langs = readdirSync(join(root, "translations"))
  .map((n) => n.match(/^translation_(\w+)\.xml$/)).filter(Boolean).map((m) => m[1]).sort();

// key -> true when the text goes through string.format (a bare % must be %%).
const KEYS = {
  wc_debt_started: true, wc_debt_warn_tomorrow: true, wc_debt_blocked: true, wc_debt_paid: true,
  wc_debt_no_funds: true, wc_debt_line: true, wc_debt_decline_button: false, wc_debt_pay_button: false,
};
const problems = [];
const unescape = (s) => s.replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&amp;/g, "&");
for (const [key, formatted] of Object.entries(KEYS)) {
  const m = modDesc.match(new RegExp(`<text\\s+name="${key}">([\\s\\S]*?)</text>`));
  if (!m) { problems.push(`${key}: not declared inline`); continue; }
  const text = {};
  for (const lm of m[1].matchAll(/<(\w+)>([\s\S]*?)<\/\1>/g)) text[lm[1]] = unescape(lm[2]);
  const specs = (s) => (s.match(/%[sd]/g) || []).join(",");
  for (const lang of langs) {
    if (!(lang in text) || text[lang].trim() === "") { problems.push(`${key}: no ${lang} text`); continue; }
    if (formatted) {
      if (specs(text[lang]) !== specs(text.en)) problems.push(`${key}.${lang}: placeholders "${specs(text[lang])}" differ from en "${specs(text.en)}"`);
      const stray = text[lang].replace(/%[sd]/g, "").includes("%");
      if (stray) problems.push(`${key}.${lang}: a bare % in a formatted text`);
    }
    if (/^\[EN\]/.test(text[lang]) && lang !== "en") problems.push(`${key}.${lang}: untranslated placeholder`);
  }
  for (const lang of Object.keys(text)) if (!langs.includes(lang)) problems.push(`${key}: ${lang} is not a repo language`);
}
if (problems.length) {
  console.error(`  x l10n debt keys (${problems.length}):`);
  for (const p of problems) console.error("    " + p);
  process.exit(1);
}
console.log(`  ✓ l10n debt keys - ${Object.keys(KEYS).length} keys x ${langs.length} languages, placeholders match English`);
