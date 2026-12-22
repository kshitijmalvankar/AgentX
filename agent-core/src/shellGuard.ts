// Reading shell commands for the policy: which protected files a command names,
// whether it sweeps up a folder that holds some, and whether it can send data.
//
// A shell can spell a file in endless ways, so this can't catch everything (a
// program that puts a name together, say). It's one layer: Claude Code asks
// before anything that isn't plainly read-only, and after untrusted content
// every command that can reach the network asks.

import { readdirSync } from "node:fs";
import { homedir } from "node:os";
import { basename, join } from "node:path";
import {
  SENSITIVE_DIRS, SENSITIVE_PATH_RULES, absolutePath, displayPath, realPath, resolvedCandidates, runsByItself, secretsInside, sensitiveRule,
} from "./pathRules.ts";

type Word = { text: string; written: boolean };
/** One program with its words. `written`: the shell writes to that file (`>`). */
type Segment = Word[];

/** Split a command into its programs, the way a shell reads quotes, escapes, pipes, redirects and $(…). */
export function segments(command: string): Segment[] {
  const out: Segment[] = [];
  let segment: Segment = [], word = "", inWord = false, written = false, quote = "";
  const endWord = () => {
    if (inWord) { segment.push({ text: word, written }); written = false; }
    word = "";
    inWord = false;
  };
  const endSegment = () => {
    endWord();
    written = false;
    if (segment.length) out.push(segment);
    segment = [];
  };
  for (let i = 0; i < command.length; i++) {
    const c = command[i], next = command[i + 1];
    if (quote === "'") {
      if (c === "'") quote = ""; else word += c;
    } else if (c === "\\") {
      i++;
      if (next !== undefined && next !== "\n") { word += next; inWord = true; }
    } else if (c === "`" || (c === "$" && next === "(")) {
      endSegment();   // a command of its own
      if (c === "$") i++;
    } else if (quote === '"') {
      if (c === '"') quote = ""; else if (c === ")") endWord(); else word += c;
    } else if (c === '"' || c === "'") {
      quote = c;
      inWord = true;
    } else if (/\s/.test(c) && c !== "\n") {
      endWord();
    } else if (/[;|\n(){}]/.test(c) && !((c === "{" || c === "}") && (inWord || !/[\s;]/.test(next ?? " ")))) {
      endSegment();
    } else if (c === "&") {
      if (next === ">") continue;   // &> file
      if (command[i - 1] === ">") { word = "&"; inWord = true; continue; }   // 2>&1
      endSegment();
    } else if (c === ">" || c === "<") {
      if (/^\d$/.test(word)) { word = ""; inWord = false; }   // 2>
      endWord();
      written = c === ">";
      if (next === c) i++;
    } else {
      word += c;
      inWord = true;
    }
  }
  endSegment();
  return out;
}

/** Programs that run another one named in their own words. */
const WRAPPERS = new Set(["sudo", "env", "time", "nohup", "nice", "command", "builtin", "exec", "xargs", "timeout", "gtimeout", "caffeinate", "parallel", "find", "watch", "then", "do", "else", "if", "while", "!"]);

/** Programs that can reach the network, hand text to another app, or run any code. */
const SENDERS = new Set([
  "curl", "wget", "nc", "ncat", "netcat", "socat", "telnet", "ftp", "sftp", "tftp", "ssh", "scp", "rsync", "aria2c", "http", "https", "xh", "lynx", "w3m", "links",
  "dig", "host", "nslookup", "ping", "ping6", "traceroute", "whois", "mail", "mailx", "sendmail", "mutt", "openssl",
  "gh", "glab", "hub", "aws", "az", "gcloud", "gsutil", "kubectl", "docker", "podman", "terraform", "heroku", "vercel", "netlify", "firebase", "fly", "rclone", "s3cmd", "ngrok",
  "open", "osascript", "shortcuts", "automator", "launchctl", "crontab", "at", "networksetup", "say",
  "sh", "bash", "zsh", "dash", "ksh", "fish", "eval", "source", ".", "node", "deno", "npx", "bunx", "ruby", "perl", "php", "lua", "tclsh", "irb",
]);
const SENDING_SUBCOMMANDS: Record<string, RegExp> = {
  git: /^(push|fetch|pull|clone|ls-remote|send-email|submodule|remote-.*|archive|bundle|request-pull|svn|lfs)$/,
  npm: /^(publish|login|token|exec|x|access|deprecate|dist-tag|profile|owner|team)$/,
  yarn: /^(publish|dlx|npm|login)$/, pnpm: /^(publish|dlx|exec|login)$/, bun: /^(publish|x|run|-e)$/, uv: /^(publish|run)$/, cargo: /^(publish|login|owner)$/,
};

function isSender(program: string, words: string[]): boolean {
  const name = basename(program).toLowerCase();
  if (SENDERS.has(name) || /^(python|pip|node|ruby|perl|php)[\d.]*$/.test(name)) return true;
  const sub = SENDING_SUBCOMMANDS[name];
  return sub !== undefined && words.some((w) => sub.test(w));
}

/** The program a segment starts, after `NAME=value`, and its other words. */
function program(segment: Segment): { name: string; words: string[] } {
  const words = segment.map((w) => w.text);
  let i = 0;
  while (i < words.length && /^[A-Za-z_]\w*=/.test(words[i])) i++;
  return { name: basename(words[i] ?? ""), words: words.slice(i + 1) };
}

/** Whether a command could carry data off this Mac: it reaches the network, hands text to an app, or runs code that might. */
export function maySendData(command: string): boolean {
  if (/\/dev\/(tcp|udp)\//.test(command)) return true;
  return segments(command).some((segment) => {
    const { name, words } = program(segment);
    if (isSender(name, words)) return true;
    return WRAPPERS.has(name) && words.some((w, i) => isSender(w, words.slice(i + 1)));
  });
}

type Found = { decision: "deny" | "ask"; reason: string };
type Where = { home: string; cwd: string; exceptions?: string[] };

/** Programs that only show a file, so naming a startup file isn't changing it. */
const READERS = new Set(["cat", "head", "tail", "less", "more", "bat", "nl", "wc", "ls", "stat", "file", "grep", "egrep", "fgrep", "rg", "diff", "cmp", "find", "mdls", "plutil", "source", ".", "shasum", "md5", "cd", "echo", "printf", "git"]);
/** Programs that take a whole folder with what's inside. */
const SWEEPERS = /^(tar|bsdtar|zip|rsync|ditto|cp|gcp|scp|7z|7zz|ag|ack|rg)$/;
const LEAVES_OUT_ENV = /(--exclude(=|\s+)|--glob(=|\s+)|-g\s*)['"]?!?(\*\*\/)?\.env/;

/** One part of a path as a pattern ("id_*", ".{ssh,aws}"), against a real name. */
function partMatches(pattern: string, name: string): boolean {
  if (pattern.toLowerCase() === name.toLowerCase()) return true;
  if (!/[*?[{]/.test(pattern)) return false;
  if (pattern.length > 100) return true;
  const source = pattern.replace(/\*+/g, "*").replace(/[.+^$()|\\]/g, "\\$&").replace(/\{([^}]*)\}/g, (_, list: string) => `(${list.replace(/,/g, "|")})`)
    .replace(/[{}]/g, "\\$&").replace(/\*/g, ".*").replace(/\?/g, ".").replace(/\[!/g, "[^");
  try { return new RegExp(`^${source}$`, "i").test(name); } catch { return true; }
}

/** Places a pattern like ~/.ss* could mean. ~/.claude is fine to look around in. */
const PROTECTED = [...SENSITIVE_DIRS.filter((d) => !["~/.claude", "~/.docker", "~/.codex", "~/.cargo", "~/.gem", "~/.m2", "~/.terraform.d", "~/.cache/huggingface", "~/Library/Group Containers", "~/Library/Application Support/Claude"].includes(d)),
  "~/.netrc", "~/.npmrc", "~/.pypirc", "~/.git-credentials", "~/.claude.json", "~/.claude/.credentials.json", "~/.codex/auth.json", "~/.docker/config.json"];

/** Every protected place a pattern reaches (`inside`), or a folder it covers that holds one (`above`). */
function patternReaches(shown: string): { inside?: string; above?: string } {
  const parts = shown.split("/");
  for (const place of PROTECTED) {
    const real = place.split("/"), n = Math.min(parts.length, real.length);
    if (!parts.slice(0, n).every((p, i) => partMatches(p, real[i]))) continue;
    return parts.length >= real.length ? { inside: place } : { above: place };
  }
  return {};
}

/** Why a command must not run, or must ask first. Undefined: Claude Code's own rules decide. */
export function checkCommand(command: string, { home = homedir(), cwd, exceptions = [] }: Where): Found | undefined {
  if (/\bsecurity\s+(-\S+\s+)*(find-(generic|internet)-password|find-key|find-identity|dump-keychain|export|dump-trust-settings)\b/.test(command)) {
    return { decision: "deny", reason: "AgentX blocks commands that read credentials, keys or the Keychain." };
  }
  let base = cwd, ask: Found | undefined;
  const all = segments(command);
  const namesHome = all.flat().some((w) => displayPath(absolutePath(expand(w.text, home), home, cwd), home) === "~");
  for (const segment of all) {
    const { name, words } = program(segment);
    const quiet = name === "echo" || name === "printf";
    const places: string[] = [];
    for (const { text, written } of segment.slice(0, 400)) {
      if ((quiet && !written) || /^(!|--(exclude|exclude-dir|i?glob=!))/.test(text)) continue;   // left out, not read
      for (const raw of pathsIn(expand(text, home))) {
        const bases = namesHome && !/^[~/]/.test(raw) ? [base, home] : [base];
        for (const from of bases) {
          const abs = absolutePath(raw, home, from), shown = displayPath(abs, home);
          if (/[*?[{]/.test(raw)) {
            const { inside, above } = patternReaches(shown);
            if (inside && !sensitiveIsExcepted(inside, home, exceptions)) return deny(inside);
            if (above) places.push(absolutePath(above, home, home).split("/").slice(0, -1).join("/"));
            if (partMatches(basename(raw), ".env") && basename(raw).startsWith(".")) ask ??= askFor("an .env file", shown);
            continue;
          }
          for (const candidate of resolvedCandidates(abs)) {
            const rule = sensitiveRule(candidate, home, exceptions);
            if (rule && !rule.byName) return deny(displayPath(candidate, home), rule.label);
            if (rule) ask ??= askFor(rule.label, displayPath(candidate, home));
            if ((written || !READERS.has(name)) && runsByItself(candidate, home)) {
              ask ??= { decision: "ask", reason: `This changes what runs by itself on your Mac (${displayPath(candidate, home)}), so AgentX always asks.` };
            }
          }
          places.push(abs);
        }
      }
    }
    const recursiveGrep = /^[efz]?grep$/.test(name) && words.some((w) => /^-[a-zA-Z]*[rR]|^--(dereference-)?recursive$/.test(w));
    const searches = recursiveGrep || /^(rg|ag|ack)$/.test(name);
    const runsOnEach = name === "find" && (words.some((w) => /^-(exec|execdir|ok|okdir)$/.test(w)) || all.some((s) => program(s).name === "xargs"));
    if (searches || runsOnEach || SWEEPERS.test(name)) {
      if (searches && words.filter((w) => !w.startsWith("-")).length < 2) places.push(base);
      for (const place of places.map((p) => realPath(p))) {
        const inside = secretsInside(place, home);
        if (inside) return { decision: "deny", reason: `AgentX blocks this command because ${displayPath(place, home)} contains ${inside}, where credentials live. Use a more specific folder.` };
        const readsHidden = recursiveGrep || (searches && words.some((w) => /^(--hidden|-\.|-u+|--unrestricted)$/.test(w)));
        if (readsHidden && !LEAVES_OUT_ENV.test(command) && holdsEnv(place)) {
          return { decision: "deny", reason: `AgentX blocks this search because ${displayPath(place, home)} has an .env file. Use the Grep tool, or add --exclude='.env*'.` };
        }
      }
    }
    if (name === "cd" || name === "pushd") {
      const to = words.find((w) => !w.startsWith("-"));
      base = to ? absolutePath(expand(to, home), home, base) : home;
    }
  }
  return ask;

  function deny(shown: string, label?: string): Found {
    return { decision: "deny", reason: `AgentX blocks commands that touch ${label ?? "credentials"} (${shown}). Don't try another way to reach it.` };
  }
  function askFor(label: string, shown: string): Found {
    return { decision: "ask", reason: `This command uses ${label} (${shown}), so AgentX asks first.` };
  }
}

function sensitiveIsExcepted(place: string, home: string, exceptions: string[]): boolean {
  return sensitiveRule(absolutePath(place, home, home), home, exceptions) === undefined;
}

function expand(word: string, home: string): string {
  return word.replace(/\$\{HOME\}|\$HOME\b/g, home);
}

/** The paths a word can hold: itself, or what follows in `--file=…`, `if=…`, `@…`, `file://…`, `-f~/…`. */
function pathsIn(word: string): string[] {
  if (!word || word.length > 4096) return [];
  const out = [word];
  const value = /^[^=/~]*=(.+)$/.exec(word)?.[1];
  if (value) out.push(value);
  const attached = /^(?:@|-\w@?|file:\/\/(?:localhost)?)([~/].*)$/i.exec(word)?.[1];
  if (attached) out.push(attached);
  return out;
}

function holdsEnv(folder: string): boolean {
  const rule = SENSITIVE_PATH_RULES.find((r) => r.label === "an .env file")!;
  try { return readdirSync(folder).some((name) => rule.pattern.test(join("/", name))); } catch { return false; }
}
