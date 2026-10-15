// Consistent formatting of typed values, shared by the server (store.cjs,
// via require) and the screens (main.jsx), so data looks the same however it
// was entered. Only fields where a fixed style is right are formatted:
//   personName    "jUAN dela cruz jr."         -> "Juan Dela Cruz Jr."
//   titleText     "office of the registrar"    -> "Office of the Registrar"
//   sentence      "  faculty   load"           -> "Faculty load"
//   code          "f - aqa - ins - 6"          -> "F-AQA-INS-6"
//   email         " Ana@BISU.edu.ph "          -> "ana@bisu.edu.ph"
//   keywords      "Leave, VACATION,leave"      -> "leave, vacation"
// Words typed in mixed case on purpose ("McDonald", "DeLeon", "eSign") are
// kept as typed. Passwords, descriptions and search text are never changed.

const squash = (s) => String(s ?? "").replace(/\s+/g, " ").trim();
const isLower = (w) => w === w.toLowerCase();
const isUpper = (w) => w === w.toUpperCase();
const hasLetters = (w) => /\p{L}/u.test(w);
// Mixed case starting with a capital ("McDonald", "DeLeon") was typed on
// purpose; "jUAN" (caps lock) was not.
const deliberate = (w) => /^[^\p{L}]*\p{Lu}/u.test(w) && /\p{Ll}/u.test(w) && /\p{L}*\p{Ll}\p{L}*\p{Lu}/u.test(w);
const capital = (w) => w.charAt(0).toUpperCase() + w.slice(1).toLowerCase();
// Capitalize each part of hyphenated / apostrophe words: Mary-Ann, O'Neil.
const capitalParts = (w) => w.replace(/(^|[-'’(/])(\p{L})(\p{L}*)/gu, (m, sep, first, rest) => sep + first.toUpperCase() + rest.toLowerCase());

const SUFFIX = { jr: "Jr.", "jr.": "Jr.", sr: "Sr.", "sr.": "Sr." };
const ROMAN = /^(ii|iii|iv|vi|vii|viii|ix|xi|xii)\.?$/i;

/**
 * A person's (or account's) name: every word capitalized, suffixes and
 * initials tidied; known acronyms such as office codes stay in capitals
 * ("CCIS records clerk" -> "CCIS Records Clerk").
 */
export function personName(value, acronyms = []) {
  // Only office codes and a few BISU names: "Ma." (Maria) is not "MA".
  const known = new Set(["BISU", "DMS", "DCO", "HR", "IT", "ICT", ...acronyms.map((a) => String(a).toUpperCase())]);
  return squash(String(value ?? "").replace(/,(\S)/g, ", $1"))
    .split(" ")
    .filter(Boolean)
    .map((w) => {
      if (deliberate(w)) return w;
      const bare = w.replace(/[^\p{L}\p{N}]/gu, "").toUpperCase();
      if (bare.length > 1 && known.has(bare)) return w.toUpperCase();
      const lower = w.toLowerCase();
      if (SUFFIX[lower]) return SUFFIX[lower];
      if (ROMAN.test(w)) return w.toUpperCase();
      if (/^\p{L}\.?$/u.test(w)) return `${w.charAt(0).toUpperCase()}.`; // an initial
      return capitalParts(w);
    })
    .join(" ");
}

const SMALL = new Set(["a", "an", "and", "as", "at", "but", "by", "for", "from", "in", "into", "nor", "of", "on", "or", "per", "the", "to", "via", "vs", "with"]);
// Acronyms used across BISU; office codes are added by the caller.
const ACRONYMS = new Set([
  "BISU", "DMS", "HTE", "OJT", "ID", "HR", "HRM", "IT", "ICT", "PPMP", "APP", "DTR", "IPCR", "OPCR", "DPCR", "SPMS",
  "CHED", "DBM", "COA", "CSC", "DEPED", "TESDA", "PDS", "SALN", "TOR", "CAV", "RIS", "IAR", "PR", "PO", "MOA", "MOU",
  "QMS", "ISO", "AQA", "ADF", "RIE", "SAS", "OTP", "NSTP", "ROTC", "PE", "GAD", "BAC", "SUC", "LGU", "NGO", "COVID",
  "CCIS", "CTAS", "CCJ", "COE", "CBM", "CAS", "CTE", "CEA", "FAQ", "PDF", "AM", "PM", "AY", "SY", "BS", "MS", "MA", "PHD",
]);

/**
 * A title (office or form name): words capitalized, small words in
 * lowercase, acronyms kept. Text typed all in capitals is converted, keeping
 * known acronyms (pass office codes as `acronyms` to add them).
 */
export function titleText(value, acronyms = []) {
  const known = new Set([...ACRONYMS, ...acronyms.map((a) => String(a).toUpperCase())]);
  const text = squash(value);
  const shouting = hasLetters(text) && isUpper(text) && text.replace(/[^\p{L}]/gu, "").length > 4;
  const words = text.split(" ").filter(Boolean);
  return words
    .map((w, i) => {
      const bare = w.replace(/[^\p{L}\p{N}]/gu, "");
      const upper = bare.toUpperCase();
      if (deliberate(w)) return w;
      if (known.has(upper) && bare.length > 1) return w.toUpperCase();
      // An acronym typed in capitals inside ordinary text: keep it.
      if (!shouting && bare.length >= 2 && isUpper(w) && hasLetters(w)) return w;
      if (/\d/.test(bare) && isUpper(w)) return w; // codes like "F-AQA-1"
      const lower = w.toLowerCase();
      const last = i === words.length - 1;
      if (i > 0 && !last && SMALL.has(lower)) return lower;
      return capitalParts(w);
    })
    .join(" ");
}

/** Free text such as a document title: the first letter capitalized only. */
export function sentence(value) {
  const text = squash(value);
  return text.charAt(0).toUpperCase() + text.slice(1);
}

/** Office and form codes: capitals, no spaces around dashes. */
export function code(value) {
  return squash(value)
    .toUpperCase()
    .replace(/\s*([-‐‑‒–—_/.])\s*/g, (m, dash) => (/[‐‑‒–—]/.test(dash) ? "-" : dash))
    .replace(/\s+/g, "-");
}

export function email(value) {
  return String(value ?? "").trim().toLowerCase();
}

/** Matching keywords: lowercase, one of each, comma separated. */
export function keywords(value) {
  return [...new Set(String(value ?? "").split(/[,;\n]/).map((k) => squash(k).toLowerCase()).filter(Boolean))].join(", ");
}

/** Multi-line text (descriptions, notes): tidy spaces, keep line breaks. */
export function paragraph(value) {
  return String(value ?? "")
    .split(/\r?\n/)
    .map((l) => l.replace(/[ \t]+/g, " ").trim())
    .join("\n")
    .replace(/\n{3,}/g, "\n\n")
    .trim();
}

export const formats = { personName, titleText, sentence, code, email, keywords, paragraph };
