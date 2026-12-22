// Which files are off-limits, and which path a name really is. Used for tool
// arguments (policy.ts) and for words in shell commands (shellGuard.ts).
// AgentXKit's Security/PathGuard.swift has the same rules for the Mac tools:
// keep the two lists in step.

import { readlinkSync, realpathSync } from "node:fs";
import { basename, dirname, isAbsolute, join, normalize, resolve } from "node:path";

/**
 * Secrets on disk. Matched against the absolute, normalized path (with ~ for the home folder), in any
 * letter case: macOS file names don't tell them apart. `byName`: known by the file's name wherever it is.
 */
export const SENSITIVE_PATH_RULES: { pattern: RegExp; label: string; byName?: boolean }[] = [
  { pattern: /^~\/\.ssh(\/|$)/iu, label: "SSH keys" },
  { pattern: /^~\/\.aws(\/|$)/iu, label: "AWS credentials" },
  { pattern: /^~\/\.gnupg(\/|$)/iu, label: "GPG keys" },
  { pattern: /^~\/\.config\/gh(\/|$)/iu, label: "GitHub CLI login" },
  { pattern: /^~\/\.config\/gcloud(\/|$)/iu, label: "Google Cloud credentials" },
  { pattern: /^~\/\.config\/(op|rclone)(\/|$)/iu, label: "saved logins" },
  { pattern: /^~\/\.azure(\/|$)/iu, label: "Azure credentials" },
  { pattern: /^~\/\.(netrc|pgpass|vault-token)$/iu, label: "saved logins" },
  { pattern: /^~\/\.docker\/config\.json$/iu, label: "Docker login" },
  { pattern: /^~\/\.kube(\/|$)/iu, label: "Kubernetes credentials" },
  { pattern: /^~\/\.npmrc$/iu, label: "npm token" },
  { pattern: /^~\/\.pypirc$/iu, label: "PyPI token" },
  { pattern: /^~\/\.cargo\/credentials(\.toml)?$/iu, label: "Cargo token" },
  { pattern: /^~\/\.gem\/credentials$/iu, label: "RubyGems token" },
  { pattern: /^~\/\.m2\/settings(-security)?\.xml$/iu, label: "Maven logins" },
  { pattern: /^~\/\.terraform\.d\/credentials\.tfrc\.json$/iu, label: "Terraform token" },
  { pattern: /^~\/\.cache\/huggingface\/(token|stored_tokens)$/iu, label: "Hugging Face token" },
  { pattern: /^~\/\.git-credentials$/iu, label: "saved Git passwords" },
  { pattern: /^~\/\.codex\/auth\.json$/iu, label: "ChatGPT's login" },
  { pattern: /^~\/\.password-store(\/|$)/iu, label: "a password manager" },
  { pattern: /^~\/Library\/Keychains(\/|$)/iu, label: "the Keychain" },
  { pattern: /^~\/Library\/(Cookies|HTTPStorages)(\/|$)/iu, label: "browser cookies" },
  { pattern: /^~\/Library\/Messages(\/|$)/iu, label: "Messages history" },
  { pattern: /^~\/Library\/Mail(\/|$)/iu, label: "Mail's database" },
  { pattern: /^~\/Library\/Safari(\/|$)/iu, label: "Safari's data" },
  { pattern: /^~\/Library\/Application Support\/(Google\/Chrome[^/]*|Chromium|BraveSoftware|Microsoft Edge|Arc|Firefox|Vivaldi|com\.operasoftware\.[^/]*)(\/|$)/iu, label: "a browser profile" },
  { pattern: /^~\/Library\/Application Support\/(Bitwarden|1Password|KeePassXC)(\/|$)/iu, label: "a password manager" },
  { pattern: /^~\/Library\/Application Support\/Claude\/(Cookies[^/]*|Local Storage|Session Storage|IndexedDB|config\.json)(\/|$)/iu, label: "the Claude app's login" },
  { pattern: /^~\/Library\/Containers\/com\.apple\.Safari(\/|$)/iu, label: "Safari's data" },
  { pattern: /^~\/Library\/Group Containers\/[^/]*\.(1password|com\.1password)[^/]*(\/|$)/iu, label: "a password manager" },
  { pattern: /^~\/Library\/Group Containers\/group\.com\.apple\.notes(\/|$)/iu, label: "Notes' database" },
  { pattern: /^~\/\.claude\/\.credentials\.json$/iu, label: "Claude Code's login" },
  { pattern: /^~\/\.claude\.json$/iu, label: "Claude Code's account file" },
  { pattern: /^~\/Library\/Application Support\/AgentX( Dev)?\/(route-token|activity\.jsonl)$/iu, label: "AgentX's security files" },
  // Files by their number instead of their name: there's no telling which file it is.
  { pattern: /^\/\.vol(\/|$)/iu, label: "files by number" },
  // Not the examples projects share (.env.example).
  { pattern: /(^|\/)\.env(\.(?!(example|sample|template|dist|defaults?)$)[^/]*)?$/iu, label: "an .env file", byName: true },
  // Not every .key file: Keynote documents use that extension too.
  { pattern: /\.(pem|p12|pfx|keystore|jks)$/iu, label: "a private key or certificate", byName: true },
  { pattern: /(^|\/)[^/]*(private|server|tls|ssl|signing)[^/]*\.key$/iu, label: "a private key", byName: true },
  { pattern: /(^|\/)id_(rsa|dsa|ecdsa|ed25519)(\.pub)?$/iu, label: "an SSH key" },
];

/**
 * Folders full of secrets. Content searches (Grep) may not run over a folder
 * that contains one of these: searching your whole home folder for
 * "PRIVATE KEY" would otherwise read your keys line by line.
 */
export const SENSITIVE_DIRS = [
  "~/.ssh", "~/.aws", "~/.gnupg", "~/.config/gh", "~/.config/gcloud", "~/.config/op", "~/.config/rclone", "~/.azure", "~/.kube", "~/.docker",
  "~/.codex", "~/.cargo", "~/.gem", "~/.m2", "~/.password-store", "~/.terraform.d", "~/.cache/huggingface",
  "~/.claude", "~/Library/Keychains", "~/Library/Cookies", "~/Library/HTTPStorages", "~/Library/Messages", "~/Library/Mail", "~/Library/Safari",
  "~/Library/Group Containers",
  "~/Library/Application Support/Google/Chrome", "~/Library/Application Support/Firefox", "~/Library/Application Support/Claude",
  "~/Library/Application Support/Bitwarden",
];

/** What runs by itself: at login, in every new terminal, on a Git command, or in Claude Code and AgentX. */
const STARTUP_RULES: RegExp[] = [
  /^~\/Library\/LaunchAgents(\/|$)/iu,
  /^\/Library\/Launch(Agents|Daemons)(\/|$)/iu,
  /^~\/\.(zshrc|zshenv|zprofile|zlogin|zlogout|bashrc|bash_profile|bash_login|bash_logout|profile|gitconfig)$/iu,
  /^~\/\.config\/fish(\/|$)/iu,
  /(^|\/)\.git\/(hooks(\/|$)|config$)/iu,
  /(^|\/)\.claude\/(settings[^/]*\.json$|hooks(\/|$))/iu,
  /^~\/\.claude\/(CLAUDE\.md$|(commands|agents|skills|plugins)(\/|$))/iu,
  /^~\/Library\/Application Support\/AgentX( Dev)?\/(?!Assistant(\/|$))/iu,
];

/** Other names macOS has for the same files. */
const ALIASES = /^(\/System\/Volumes\/Data(?=\/|$)|\/\.nofollow(?=\/)|\/\.resolve\/[^/]+(?=\/))/i;

/** Replace the home folder with ~ so rules read the same on every Mac. */
export function displayPath(path: string, home: string): string {
  let abs = normalize(path).normalize("NFC");
  for (let alias = ALIASES.exec(abs); alias; alias = ALIASES.exec(abs)) abs = normalize("/" + abs.slice(alias[0].length));
  const h = home.normalize("NFC");
  // macOS ignores letter case in file names.
  const inHome = abs.slice(0, h.length).toLowerCase() === h.toLowerCase() && (abs.length === h.length || abs[h.length] === "/");
  return inHome ? "~" + abs.slice(h.length) : abs;
}

/** Turn a tool's path argument into an absolute path (relative ones are relative to cwd). */
export function absolutePath(raw: string, home: string, cwd: string): string {
  const expanded = raw === "~" ? home : raw.startsWith("~/") ? home + raw.slice(1) : raw;
  return isAbsolute(expanded) ? normalize(expanded) : resolve(cwd, expanded);
}

/** Where a path really is, following links. A part that doesn't exist yet is added to the folder it would be in. */
export function realPath(abs: string, links = 0): string {
  let at = abs, rest = "";
  for (;;) {
    try {
      // The native one also gives the name as it is on disk (its letter case).
      return join(realpathSync.native(at), rest);
    } catch { /* doesn't exist (yet) */ }
    try {
      // A link to something that doesn't exist yet.
      if (links < 20) return join(realPath(resolve(dirname(at), readlinkSync(at)), links + 1), rest);
    } catch { /* not a link */ }
    const up = dirname(at);
    if (up === at) return abs;
    rest = join(basename(at), rest);
    at = up;
  }
}

/**
 * The path itself plus where it really points, so a symlink like
 * ~/Desktop/keys -> ~/.ssh can't sneak past the rules.
 */
export function resolvedCandidates(abs: string): string[] {
  return [...new Set([abs, realPath(abs)])];
}

/** The rule that makes this path off-limits, or undefined if it's fine. */
export function sensitiveRule(path: string, home: string, exceptions: string[] = []): (typeof SENSITIVE_PATH_RULES)[number] | undefined {
  const shown = displayPath(path, home);
  return isException(shown, home, exceptions) ? undefined : SENSITIVE_PATH_RULES.find((r) => r.pattern.test(shown));
}

function isException(shown: string, home: string, exceptions: string[]): boolean {
  const s = shown.toLowerCase();
  return exceptions.some((exception) => {
    const e = displayPath(absolutePath(exception, home, home), home).toLowerCase();
    return s === e || s.startsWith(e.endsWith("/") ? e : e + "/");
  });
}

/** Why this path is off-limits, or undefined if it's fine. */
export function sensitivePathReason(path: string, home: string, exceptions: string[] = []): string | undefined {
  return sensitiveRule(path, home, exceptions)?.label;
}

/** Whether changing this path changes what runs by itself. */
export function runsByItself(path: string, home: string): boolean {
  const shown = displayPath(path, home);
  return STARTUP_RULES.some((r) => r.test(shown));
}

/** The folder of secrets inside `folder`, if there is one. */
export function secretsInside(folder: string, home: string): string | undefined {
  const shown = displayPath(folder, home).toLowerCase();
  if (shown === "/") return SENSITIVE_DIRS[0];
  const inHome = shown === "~" || shown.startsWith("~/");
  // A folder above your home folder.
  if (!inHome) return home.toLowerCase().startsWith(shown.endsWith("/") ? shown : shown + "/") ? "your home folder" : undefined;
  return SENSITIVE_DIRS.find((d) => d.toLowerCase().startsWith(shown.endsWith("/") ? shown : shown + "/"));
}

/** Whether `path` is `root` or inside it. */
export function isInside(path: string, root: string): boolean {
  const p = displayPath(path, "/").toLowerCase(), r = displayPath(root, "/").toLowerCase();
  return p === r || p.startsWith(r.endsWith("/") ? r : r + "/");
}
