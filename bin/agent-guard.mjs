#!/usr/bin/env node

// agent-guard: a Claude Code PreToolUse hook for the shell tools.
//
// Reads the hook's JSON on stdin and answers on stdout, or prints nothing to let the call through:
//
//   - refuses a Bash command that writes a file or a script through a heredoc, or edits a file in
//     place with `perl -i` or `sed -i`. Quotes and backslashes in the body break on the way
//     through Git Bash, and a broken `\n` has left source files unparseable. Edit and Write do
//     the same job without the shell in between.
//   - asks before a pull request is merged with `gh pr merge`, `gh stack merge` or `gh api`, from
//     either shell. Merging is the human's call.
//   - refuses an elevated step taken any way but through the elevated-runs runner's client,
//     `elevate`, from either shell: `Start-Process -Verb RunAs` (and `saps`, `start`), `runas`,
//     `gsudo`, `sudo.exe`, and `sudo` on Windows; running or changing the `Elevated runs`
//     scheduled task, through schtasks, the *-ScheduledTask cmdlets, Task Scheduler's COM object
//     or its CIM classes; `ssh` to this machine's own names or addresses on Windows, where an admin
//     signing in over ssh gets a full token without a UAC prompt; and writes into
//     `C:\ProgramData\ElevatedRuns`. Commands handed to `powershell`, `pwsh`, `cmd /c`, `bash -c`
//     and `Invoke-Expression`, encoded ones included, those `Start-Process`, `xargs`, `find -exec`,
//     `rundll32`'s ShellExec_RunDLL and `wmic process call create` launch, those a PowerShell call
//     launches or runs through .NET's Process.Start, WScript.Shell's Run or Exec,
//     Shell.Application's ShellExecute, Win32_Process's Create, VisualBasic's Interaction.Shell or
//     a script block made from a string, and those in script blocks, groups and double-quoted
//     `$(…)`, are judged as well.
//   - asks before `elevate enable`, which turns a disabled runner back on.
//
// Only commands are judged, never what they carry: heredoc bodies and quoted strings are taken
// out first, so a commit message or a PR body that mentions `sed -i` passes. The elevation rules
// read a quoted string, or a PowerShell here-string, as one word, so a quoted path or task name
// still counts as an argument and a message never reads as a command. The one exception is a
// PowerShell call that launches a program or runs code by a method: there its strings are read as
// what it may launch, so a message in the same call that quotes a refused command is refused too.
//
// It is a soft control. It sees only the commands Claude Code's Bash and PowerShell tools are
// given: not the Write and Edit tools, not what a script they run does, nor a path or a host name
// built up at run time. The runner's own approval is the gate; this steers an agent to it.
//
// ai/claude/settings.json registers it as `node agent-guard.mjs` in exec form, blocking the call
// if it cannot run, and ai/install.sh writes this checkout's absolute path to it into each live
// settings.json, so it is found whatever PATH the agent was started with. `node` still is not.

import { readFileSync, realpathSync } from 'node:fs';
import { hostname, networkInterfaces } from 'node:os';
import { fileURLToPath } from 'node:url';

const heredocOpener = /(?<!<)<<(?!<)-?\s*(['"]?)([\w.-]+)\1/g;
const interpreter = /^(\S*\/)?(python3?|py|node|perl|ruby|bash|sh)\b/;
const fileRedirect = /(^|\s)\d?>{1,2}\s*(?!&|\/dev\/null\b)\S/;
// perl's -i counts only among perl's own switches, which run until the script or the first word
// that is not one; an -e or -E takes the next word as its code, and switches may follow it.
const inPlaceEdit = /^(sed\b.*\s(-[a-zA-Z]*i|--in-place)|perl(\s+(-[a-zA-Z]*[eE]\s+\S+|-\S+))*?\s+-[a-zA-Z]*i)/;
const ghMerge = /^gh\s+(pr|stack)\s+merge\b/;
const ghApiMerge = /^gh\s+api\b(?=.*\/pulls\/[^/\s]+\/merge\b)(?=.*(-X\s*|--method[\s=]+)PUT\b)/;
const ghGraphqlMerge = /^gh\s+api\s+graphql\b.*\b(mergePullRequest|enablePullRequestAutoMerge)\b/;

const writeThroughShell = 'Write files and scripts with the Write tool and edit them with Edit, then run them. '
    + 'A heredoc or an in-place perl/sed edit loses quotes and backslashes on the way through Git Bash.';
const mergeIsHuman = 'Merging a pull request is the human\'s call. Go ahead only if they named this PR for merging in this session.';

const quoted = /'[^']*'|"(?:[^"\\]|\\.)*"/g;

// withoutQuotes(text): each quoted string blanked, except a single word, which is unwrapped so a
// quoted command word (`gh "pr" merge`) is still read as one.
const withoutQuotes = (text) => text.replace(quoted, (q) => (/^.[\w.-]*.$/.test(q) ? q.slice(1, -1) : '""'));

// withoutHeredocBodies(command): the command with every heredoc's body and closing marker removed.
// Openers are looked for outside quoted strings, but a quoted marker straight after `<<` counts.
function withoutHeredocBodies(command) {
    const kept = [];
    let markers = [];
    for (const line of command.split('\n')) {
        if (markers.length) {
            if (line.trim() === markers[0]) markers.shift();
            continue;
        }
        kept.push(line);
        const unquoted = line.replace(/(<<-?\s*)?('[^']*'|"(?:[^"\\]|\\.)*")/g, (m, opener) => (opener ? m : '""'));
        markers = [...unquoted.matchAll(heredocOpener)].map((m) => m[2]);
    }
    return kept.join('\n');
}

// pipelines(text): each pipeline, trimmed. commands(pipeline): its commands, trimmed, so a pattern
// anchored with ^ is in command position.
const pipelines = (text) => text.split(/\n|;|&&|\|\||\$\(|\(|`/).map((s) => s.trim()).filter(Boolean);
const commands = (pipeline) => pipeline.split('|').map((s) => s.trim()).filter(Boolean);

// writesThroughShell(pipeline): a heredoc that ends in a file or an interpreter, or an in-place edit.
function writesThroughShell(pipeline) {
    const parts = commands(pipeline);
    if (/(?<!<)<<(?!<)/.test(pipeline)
        && (fileRedirect.test(pipeline) || parts.some((c) => interpreter.test(c) || /^tee\b/.test(c)))) {
        return true;
    }
    return parts.some((c) => inPlaceEdit.test(c));
}

const elevatedThroughRunner = 'Elevated steps go through the hf-elevate skill (`elevate request`).';
const enableIsHuman = '`elevate enable` turns a disabled elevated-runs runner back on, which is the human\'s call. '
    + 'Go ahead only if they asked for it in this session.';

// thisMachine(): what the sudo and self-ssh rules need to know about the machine the hook runs on.
// A name or address list the OS will not give is left out rather than thrown: the hook blocks
// every shell call when it fails, and the rest of the rules do not need either.
const orEmpty = (read) => {
    try {
        return read();
    } catch {
        return [];
    }
};
function thisMachine() {
    const names = [process.env.COMPUTERNAME, ...orEmpty(() => [hostname()])].filter(Boolean).map((n) => n.toLowerCase());
    const addresses = orEmpty(() => Object.values(networkInterfaces()).flat())
        .map((a) => a.address.toLowerCase().replace(/%.*$/, ''));
    return { platform: process.platform, names, addresses };
}

// shellWords(text, tool): the commands in text, as pipelines of argument lists, read in the syntax
// of tool: 'Bash', 'PowerShell', or 'Cmd' for code handed to cmd. A quoted string, and in
// PowerShell a here-string, is one word with its quotes and escapes taken off; cmd quotes only
// with double quotes and escapes with `^`. A space escaped with a backslash, or a backtick in
// PowerShell, stays inside its word. A `$(…)` inside double quotes runs, so its commands are added
// at the end. Line continuations are joined first: a backtick in PowerShell, a caret in cmd, a
// backslash elsewhere. Script blocks, groups and a lone `&` (PowerShell's call operator, or a
// background job) end a pipeline, and what can stand before a command word is dropped: a POSIX
// assignment, `env`, `command`, `exec`, `nohup`, `time`, `timeout`, `nice`, `builtin`, `busybox`
// (with their options, and the values prefixValued names), cmd's `call`, `if <condition>` and `@`,
// a shell keyword such as `then` or `do`, and a dot-source.
// PowerShell takes typographic dashes and quotes as plain ones, and quoted strings joined by `+`
// as one string as well as each. An array literal is one word of its items joined by commas
// (collapsedArrays), as `'a','b'` is. In Bash and PowerShell `{}` is a word, as find and xargs
// take it. In PowerShell, a call that launches a program or runs code by a method (launches) has its
// quoted strings read as the commands it may run too, also added at the end (launchedReadings).
const placeholder = /\u0001(\d+)\u0002/g;
const powerShellQuoted = /@'[ \t]*\r?\n[\s\S]*?\r?\n'@|@"[ \t]*\r?\n[\s\S]*?\r?\n"@|'(?:[^']|'')*'|"(?:[^"`]|`[\s\S]|"")*"/g;
const cmdQuoted = /"[^"]*"/g;
// collapsedArrays(text): each innermost `@(…)`, `$(…)` or `(…)`, a type cast before it dropped,
// whose items are quoted strings (as placeholders), at least one, and variables, as one word of
// them joined by commas. A `(…)` straight after a word is a method's arguments and is left alone,
// unless the word is a parameter (`-ArgumentList(…)`), which PowerShell binds the array to; the
// word then gets a space before it. No pattern here backtracks, so a long or deeply nested array
// cannot hang the hook.
const arrayLiteral = /((?:\[[\w.]+(?:\[\])?\])*)([@$]?)\(([^()]*)\)/g;
const arrayItem = /^(\u0001\d+\u0002|\$[\w:]+)$/;
const collapsedArrays = (text) => text.replace(arrayLiteral, (whole, cast, sigil, inner, at) => {
    const items = inner.split(/[\s,;]+/).filter(Boolean);
    const before = text.slice(Math.max(0, at - 64), at);
    const glued = !cast && !sigil && /[\w.\])}]$/.test(before);
    if (glued && !/(^|[\s:])-[a-z][\w-]*$/i.test(before)) return whole;
    if (!items.every((item) => arrayItem.test(item)) || !items.some((item) => item.startsWith('\u0001'))) return whole;
    return (glued ? ' ' : '') + items.join(',');
});
const prefixCommands = new Set(['env', 'command', 'exec', 'nohup', 'time', 'timeout', 'nice', 'builtin', 'call',
    'busybox', 'if', 'then', 'do', 'else', 'elif', 'while', 'until', '!']);
// The options of a prefix command that take the next word as their value.
const prefixValued = { nice: /^-n$/, timeout: /^(-s|-k|--signal|--kill-after)$/, env: /^(-u|--unset|-C|--chdir)$/ };
// unquoted(q, tool): a quoted string's text, its escapes taken as the shell takes them.
function unquoted(q, tool) {
    if (q.startsWith('@')) return q.slice(2, -2);
    const inner = q.slice(1, -1);
    if (tool === 'Cmd') return inner;
    if (q.startsWith('\'')) return tool === 'PowerShell' ? inner.replace(/''/g, '\'') : inner;
    return tool === 'PowerShell' ? inner.replace(/`([\s\S])/g, '$1').replace(/""/g, '"') : inner.replace(/\\([\\"$`])/g, '$1');
}
const uncareted = (text) => text.replace(/\^([\s\S])/g, '$1');
function shellWords(text, tool) {
    const powerShell = tool === 'PowerShell';
    const cmd = tool === 'Cmd';
    const source = powerShell
        ? text.replace(/[–—―]/g, '-').replace(/[‘’‚‛]/g, '\'')
            .replace(/[“”„]/g, '"').replace(/`\r?\n/g, ' ')
        : text.replace(cmd ? /\^\r?\n/g : /\\\r?\n/g, ' ');
    const strings = [];
    const literals = [];
    const substituted = [];
    const keep = (s) => `\u0001${strings.push(s) - 1}\u0002`;
    let hidden = source
        .replace(powerShell ? powerShellQuoted : cmd ? cmdQuoted : quoted, (q) => {
            if (!cmd && /^@?"/.test(q)) substituted.push(...subexpressions(q));
            literals.push(unquoted(q, tool));
            return keep(literals.at(-1));
        })
        .replace(/\$\{[^{}\s]*\}/g, keep);
    const joined = /\u0001(\d+)\u0002\s*\+\s*\u0001(\d+)\u0002/;
    while (powerShell && joined.test(hidden)) {
        hidden = hidden.replace(joined, (_, a, b) => {
            literals.push(strings[a] + strings[b]);
            return keep(literals.at(-1));
        });
    }
    for (let pass = 0; powerShell && pass < 16; pass++) {
        const collapsed = collapsedArrays(hidden);
        if (collapsed === hidden) break;
        hidden = collapsed;
    }
    if (!cmd) hidden = hidden.replace(/\{\}/g, keep);
    hidden = cmd ? uncareted(hidden) : hidden.replace(powerShell ? /`([ \t])/g : /\\([ \t])/g, (_, space) => keep(space));
    const words = (c) => withoutPrefixes(c.split(/\s+/).filter(Boolean).map((w) => w.replace(placeholder, (_, i) => strings[i])), tool);
    const pipes = [
        ...pipelines(hidden.replace(/[{})]/g, '\n')).flatMap((p) => p.split('&'))
            .map((p) => commands(p).map(words).filter((argv) => argv.length)).filter((p) => p.length),
        ...substituted.flatMap((s) => shellWords(s, tool)),
    ];
    const kinds = powerShell ? launches(pipes.flat()) : {};
    return Object.values(kinds).some(Boolean) ? [...pipes, ...launchedReadings(kinds, literals, pipes.flat())] : pipes;
}

// subexpressions(q): the code of each `$(…)` in a double-quoted string, its parentheses balanced.
function subexpressions(q) {
    const found = [];
    for (let i = q.indexOf('$('); i >= 0;) {
        let depth = 0;
        let j = i + 1;
        for (; j < q.length; j++) {
            if (q[j] === '(') depth += 1;
            else if (q[j] === ')' && --depth === 0) break;
        }
        found.push(q.slice(i + 2, j));
        i = q.indexOf('$(', j);
    }
    return found;
}

// launches(argvs): how a PowerShell call launches a program or runs code by a method, each kind
// with the object or type it belongs to in the call. `programs`: .NET's Process.Start, static or a
// Process object's `.Start()`, and Shell.Application's ShellExecute, which take a program and its
// arguments apart. `commandLines`: WScript.Shell's Run and Exec, Win32_Process's Create (a WMI
// class's, or Invoke-CimMethod's or Invoke-WmiMethod's), and VisualBasic's Interaction.Shell,
// which take one command line. `code`: a script block made from a string ([scriptblock]::Create,
// NewScriptBlock), PowerShell's AddScript and InvokeScript. A method may be called directly,
// statically, through `.Invoke`, `PSObject.Methods[…]`, ForEach-Object, or InvokeMember naming it.
const launchMember = (word = '') => (/\[(\w+)\]\.invoke$/i.exec(word) ?? /(?:\.|::)(\w+)(\.invoke)?$/i.exec(word))?.[1].toLowerCase() ?? '';
function launches(argvs) {
    const words = argvs.flat();
    const names = new Set(argvs.flatMap((argv) => [launchMember(argv[0]),
        ...(['foreach-object', '%', 'foreach'].includes(commandName(argv[0])) ? argv.slice(1).map((w) => w.toLowerCase()) : [])]));
    if (names.has('invokemember')) words.forEach((w) => w.split(',').forEach((piece) => names.add(piece.trim().toLowerCase())));
    const mentions = (pattern) => words.some((w) => pattern.test(w));
    const statically = (pattern) => argvs.some((argv) => pattern.test(argv[0]));
    return {
        programs: (names.has('start') && mentions(/(diagnostics\.|\[)process(startinfo)?\b/i)) || names.has('shellexecute'),
        commandLines: ((names.has('run') || names.has('exec')) && mentions(/wscript\.shell/i))
            || (mentions(/win32_process/i) && (names.has('create') || mentions(/^create$/i)))
            || statically(/interaction\]::shell$/i),
        code: names.has('addscript') || names.has('invokescript') || names.has('newscriptblock')
            || statically(/scriptblock\]::create$/i),
    };
}
// launchedReadings(kinds, strings, argvs): the commands a launching call's quoted strings may make,
// as pipelines, since its program and arguments may be given in any of them, or kept in variables
// or a ProcessStartInfo's properties, in any order. For command lines, each string. For programs,
// each string (up to 32, the programs agent-guard has rules for first) followed by all the others,
// joined into one command line and as words of their own; `$env:ComSpec` counts as the string
// `cmd`, and a string that is only a path in the runner's root is left out, since in a call of
// several commands it is more likely another command's (a listing) than the program's. In a
// command line `%COMSPEC%` reads as cmd. For code, each string as PowerShell. Command lines are read in Bash's syntax, as
// launched() reads an -ArgumentList. A `runas` or `runasuser` string is read as that verb given to
// Start-Process, since it is ShellExecute's verb or a ProcessStartInfo's.
const ruledPrograms = new Set(['schtasks', 'cmd', 'powershell', 'pwsh', 'bash', 'sh', 'runas', 'gsudo', 'sudo', 'ssh',
    'scp', 'sftp', 'wmic', 'xargs', 'find', 'busybox', 'elevate', 'env', 'timeout', 'nice', 'node', 'python', 'python3',
    'py', 'perl', 'ruby', 'deno']);
const comSpec = /^\$\{?env:comspec\}?,?$/i;
function launchedReadings(kinds, literals, argvs) {
    const strings = [...literals, ...(argvs.flat().some((w) => comSpec.test(w)) ? ['cmd'] : [])]
        .map((s) => (comSpec.test(s) ? 'cmd' : s));
    const rootPath = (s) => /^\S+$/.test(s) && isRunnerRootPath(s);
    const programs = kinds.programs
        ? [...strings.keys()].filter((i) => !rootPath(strings[i]))
            .sort((a, b) => ruledPrograms.has(commandName(strings[b])) - ruledPrograms.has(commandName(strings[a]))).slice(0, 32)
        : [];
    return [
        ...(kinds.commandLines ? strings.flatMap((s) => shellWords(s.replace(/%comspec%/gi, 'cmd'), 'Bash')) : []),
        ...programs.flatMap((i) => {
            const rest = strings.filter((s, j) => j !== i && !rootPath(s));
            const program = /\s/.test(strings[i]) && !strings[i].includes('\'') ? `'${strings[i]}'` : strings[i];
            return [...shellWords([program, ...rest].join(' '), 'Bash'), [withoutPrefixes([strings[i], ...rest])]];
        }),
        ...(kinds.code ? strings.flatMap((s) => shellWords(s, 'PowerShell')) : []),
        ...strings.filter((s) => /^runas(user)?$/i.test(s)).map((verb) => [['Start-Process', '-Verb', verb]]),
    ].filter((pipe) => pipe.every((argv) => argv.length));
}
// A POSIX assignment before a command is dropped, but not in PowerShell or cmd, which have none:
// there a word such as `TaskName='x'` is a hashtable entry and is kept, as data (see isData).
const cmdCondition = /^(exist|defined|errorlevel|cmdextversion)$/i;
const cmdComparison = /^(equ|neq|lss|leq|gtr|geq)$/i;
function withoutPrefixes(argv, tool = 'Bash') {
    let words = argv;
    for (;;) {
        const [first = '', second = ''] = words;
        if (first === 'command' && /^-[vV]$/.test(second)) return [];
        if (tool === 'Cmd' && /^[@,;=]/.test(first)) words = [first.replace(/^[@,;=]+/, ''), ...words.slice(1)].filter(Boolean);
        else if (tool === 'Cmd' && /^if$/i.test(first)) {
            words = words.slice(1);
            while (/^(\/i|not)$/i.test(words[0] ?? '')) words = words.slice(1);
            if (cmdCondition.test(words[0] ?? '')) words = words.slice(2);
            else if (cmdComparison.test(words[1] ?? '')) words = words.slice(3);
            else words = words.slice(1);
        } else if (first === '.') words = words.slice(1);
        else if (/^\$[\w:]+$/.test(first) && second === '=') words = words.slice(2);
        else if (/^\$[\w:]+=/.test(first)) words = [first.replace(/^\$[\w:]+=/, ''), ...words.slice(1)].filter(Boolean);
        else if (tool === 'Bash' && /^[A-Za-z_]\w*=/.test(first)) words = words.slice(1);
        else if (prefixCommands.has(first.toLowerCase())) {
            const valued = prefixValued[first.toLowerCase()];
            words = words.slice(1);
            while (words[0]?.startsWith('-')) words = words.slice(valued?.test(words[0]) ? 2 : 1);
            if (first === 'timeout' && /^\d/.test(words[0] ?? '')) words = words.slice(1);
        } else return words;
    }
}

// commandName(word): the command a word runs, lower case, without its folder or extension.
const commandName = (word = '') => word.split(/[\\/]/).pop().toLowerCase().replace(/\.(exe|ps1|cmd|bat|com)$/, '');
// abbreviates(word, name): word is `-name`, or `/name`, or a prefix of it, as powershell.exe takes.
const abbreviates = (word, name) => /^[-/]./.test(word) && name.startsWith(word.slice(1).toLowerCase());

// handedCode(argv): the code a shell is handed to run, as texts to read as commands in tool's
// syntax and argvs already split, or null when argv hands none. powershell.exe runs a bare first
// word as -Command; these are the options that take a value before it. Code handed as several
// words is read both ways: joined into one text, which is how a single quoted command arrives, and
// as the words themselves, since joining them drops the quotes around a name such as `Elevated
// runs` that the calling shell took off. cmd takes `/r` as `/c`, its switches run together
// (`/q/c`), and the command glued to the last of them.
const valuedPowerShellOption = /^[-/](ex\w*|ep|w\w*|v\w*|psc\w*|inp\w*|if|o\w*|con\w*|wd|cus\w*|set\w*)$/i;
const cmdRuns = /^(?:\/{1,2}[a-z](?::\w*)?)*?\/{1,2}[ckr]/i;
const code = (tool, texts, argvs = []) => ({ tool, texts, argvs });
const asText = (tool, words) => code(tool, [words.join(' ')],
    [withoutPrefixes(tool === 'Cmd' ? words.map(uncareted) : words, tool)]);
function handedCode(argv) {
    const name = commandName(argv[0]);
    const rest = argv.slice(1);
    if (name === 'powershell' || name === 'pwsh') {
        for (let i = 0; i < rest.length; i++) {
            const word = rest[i];
            if (abbreviates(word, 'command')) return asText('PowerShell', rest.slice(i + 1));
            if (abbreviates(word, 'file')) return code('PowerShell', [], [rest.slice(i + 1)]);
            if (abbreviates(word, 'encodedcommand') || /^[-/]ec$/i.test(word)) {
                return code('PowerShell', [Buffer.from(rest[i + 1] ?? '', 'base64').toString('utf16le')]);
            }
            if (!/^[-/]/.test(word)) return asText('PowerShell', rest.slice(i));
            if (valuedPowerShellOption.test(word)) i += 1;
        }
        return null;
    }
    if (/^(bash|sh|zsh|dash|ksh)$/.test(name)) {
        const i = rest.findIndex((w) => /^-[a-zA-Z]*c[a-zA-Z]*$/.test(w));
        return i < 0 ? null : code('Bash', [rest[i + 1] ?? '']);
    }
    if (name === 'cmd') {
        const i = rest.findIndex((w) => cmdRuns.test(w));
        if (i < 0) return null;
        const glued = rest[i].replace(cmdRuns, '');
        return asText('Cmd', [...(glued ? [glued] : []), ...rest.slice(i + 1)]);
    }
    if (name === 'invoke-expression' || name === 'iex') {
        return code('PowerShell', [rest.filter((w) => !abbreviates(w, 'command')).join(' ')]);
    }
    return null;
}

// launched(argv): the commands Start-Process, its aliases, or cmd's `start` may run, as argvs,
// none for another command. Its program is -FilePath or the first word that is not an option; the
// rest of its words are its arguments, an -ArgumentList string split as the program would split it
// and an array split at its commas. A piece is kept whole as well, since PowerShell 7 quotes an
// array element with a space in it. An array's items are also joined with spaces and split again,
// since Windows PowerShell joins them so, and a quoted name may span items. cmd's `start` takes its own /switches before the program, /d,
// /node and /affinity with a value, and a first quoted word as the window's title; with the quotes
// already gone, the words after the first are read as a `start` of their own too, its /switches
// and all.
const starters = ['start-process', 'saps', 'start'];
const startOptions = {
    switches: ['wait', 'nonewwindow', 'passthru', 'usenewenvironment', 'loaduserprofile'],
    file: ['filepath', 'pspath', 'path'],
    args: ['argumentlist', 'args'],
    valued: ['verb', 'workingdirectory', 'windowstyle', 'redirectstandardinput', 'redirectstandardoutput',
        'redirectstandarderror', 'credential'],
};
const isOption = (name, names) => names.some((n) => n.startsWith(name));
const reparsed = (text) => shellWords(text.replace(/`([\s\S])/g, '$1'), 'Bash').flat(2);
const argumentWords = (word) => word.split(',').flatMap((piece) => [piece, ...(/[\s"']/.test(piece) ? reparsed(piece) : [])]);
const joinedItems = (args) => (args.some((a) => a.includes(','))
    ? reparsed(args.flatMap((a) => a.split(',')).filter(Boolean).join(' '))
    : []);
function launched(argv, titled = true) {
    if (!starters.includes(commandName(argv[0]))) return [];
    let file = null;
    const args = [];
    for (let i = 1; i < argv.length; i++) {
        const word = argv[i];
        const option = /^-([a-z][\w-]*)(?::([\s\S]*))?$/i.exec(word);
        const name = option?.[1].toLowerCase();
        const value = () => option[2] ?? argv[++i] ?? '';
        if (option && isOption(name, startOptions.switches)) continue;
        if (option && isOption(name, startOptions.file)) file = value();
        else if (option && isOption(name, startOptions.args)) args.push(value());
        else if (option && isOption(name, startOptions.valued)) value();
        else if (file) args.push(word);
        else if (/^\/(d|node|affinity)$/i.test(word)) i += 1;
        else if (word !== '' && !/^\/\w+$/.test(word)) file = word;
    }
    if (!file) return [];
    const words = [file, ...args.flatMap(argumentWords), ...joinedItems(args)];
    return titled && commandName(argv[0]) === 'start' && args.length ? [words, ...launched(['start', ...args], false)] : [words];
}

// xargsCommandAt(argv, at): where the command of the xargs at argv[at] starts. It follows xargs's
// options, and `--`; a short option that takes a value (-a -d -E -I -J -L -n -P -R -s -S) takes the
// rest of its word or the next word, -e, -i and -l only one glued on, and a long one, named in
// full or by a prefix of one name as GNU's xargs takes it, the next word unless it has `=`.
const xargsValued = 'adEIJLnPRsS';
const xargsShort = new RegExp(`^-([^${xargsValued}eil]*)([${xargsValued}]?)`);
const xargsLong = ['arg-file=', 'delimiter=', 'eof', 'exit', 'interactive', 'max-args=', 'max-chars=', 'max-lines',
    'max-procs=', 'no-run-if-empty', 'null', 'open-tty', 'process-slot-var=', 'replace', 'show-limits', 'verbose',
    'help', 'version'];
function longTakesNext(word) {
    if (word.includes('=')) return false;
    const name = word.slice(2);
    const named = xargsLong.filter((o) => o.replace('=', '') === name);
    const matches = named.length ? named : xargsLong.filter((o) => o.startsWith(name));
    return matches.length === 1 && matches[0].endsWith('=');
}
function xargsCommandAt(argv, at) {
    let i = at + 1;
    for (; i < argv.length; i++) {
        const word = argv[i];
        if (word === '--') return i + 1;
        if (!word.startsWith('-') || word === '-') break;
        const short = xargsShort.exec(word);
        if (word.startsWith('--') ? longTakesNext(word) : short[2] && short[0] === word) i += 1;
    }
    return i;
}
// xargsRun(argv): the command an xargs, or a chain of them, runs, its prefixes dropped. A command
// word `{}` is a replace string, whose command comes through the pipe, so the words after it are
// read as the command. A schtasks with no verb of its own may be handed one through the pipe, so
// it is read as a /run.
const schtasksVerb = /^(\/{1,2}|-)(run|change|delete|create|query|end|showsid)$/i;
function xargsRun(argv) {
    let words = argv;
    let i = 0;
    for (;;) {
        i = xargsCommandAt(words, i);
        if (commandName(words[i]) === 'xargs') continue;
        words = withoutPrefixes(words.slice(words[i] === '{}' ? i + 1 : i));
        if (commandName(words[0]) !== 'xargs') break;
        i = 0;
    }
    return commandName(words[0]) === 'schtasks' && !words.some((w) => schtasksVerb.test(w)) ? [...words, '/run'] : words;
}
// runs(argv): the commands argv runs in its place: xargs's, find's -exec, -execdir, -ok or -okdir
// (up to its `;` or `+`), rundll32's ShellExec_RunDLL, and wmic's `process call create` command line.
function runs(argv, depth = 0) {
    const name = commandName(argv[0]);
    const shellExec = argv.findIndex((w) => /,shellexec_rundll[aw]?$/i.test(w));
    let run = [];
    if (name === 'xargs') run = xargsRun(argv);
    else if (name === 'rundll32' && shellExec > 0) run = argv.slice(shellExec + 1);
    else if (name === 'find') {
        const at = argv.findIndex((w) => /^-(exec|execdir|ok|okdir)$/.test(w));
        const end = argv.findIndex((w, j) => j > at && /^(\\|\\?;|\+)$/.test(w));
        if (at >= 0) run = withoutPrefixes(argv.slice(at + 1, end < 0 ? undefined : end));
    } else if (name === 'wmic' && argv.some((w) => /^(process|win32_process)$/i.test(w))) {
        const at = argv.findIndex((w, j) => /^create$/i.test(w) && /^call$/i.test(argv[j - 1] ?? ''));
        return at < 0 ? [] : shellWords(argv.slice(at + 1).join(' '), 'Bash').flat();
    }
    return run.length && depth < 8 ? [run, ...runs(run, depth + 1)] : [];
}
// withRuns(argvs): argvs, each followed by the commands it runs in its place, so they are judged
// as the call's own: with the rest of the call, which may name the task they are handed.
const withRuns = (argvs) => argvs.flatMap((argv) => [argv, ...runs(argv)]);

// startsElevated(argv): Start-Process, or its aliases, with -Verb RunAs or RunAsUser (another
// user, such as an admin, given a credential prompt).
function startsElevated(argv) {
    if (!starters.includes(commandName(argv[0]))) return false;
    return argv.some((word, i) => {
        const verb = /^-verb(?::(.*))?$/i.exec(word);
        return verb && /^runas(user)?$/i.test(verb[1] || argv[i + 1] || '');
    });
}

// runsAsAdmin(argv, machine): runas, gsudo, Windows' sudo.exe, or sudo on Windows. sudo on macOS
// and Linux is the ordinary way to an admin step, and there is no runner there to send it to.
function runsAsAdmin(argv, machine) {
    const name = commandName(argv[0]);
    return name === 'runas' || name === 'gsudo' || /(^|[\\/])sudo\.exe$/i.test(argv[0])
        || (name === 'sudo' && machine.platform === 'win32');
}

// sshToSelf(argv, machine): ssh, scp or sftp, on Windows, whose destination, remote or jump host
// (-J, -o ProxyJump, -o HostName) is this machine: a loopback name or address, one of its own
// addresses, its own name or a name under it. An admin signing in over ssh gets a full token,
// which no UAC prompt stands in front of. A Host alias in ~/.ssh/config is not resolved.
const sshValued = { ssh: 'BbcDEeFIiJLlmOoPpQRSWw', scp: 'cDFiJloPSX', sftp: 'BbcDFiJloPRSs' };
const loopback = /^(localhost|.+\.localhost|127(\.\d+){1,3}|0\.0\.0\.0|::1|(0{1,4}:){7}0{0,3}1|::ffff:127(\.\d+){3})$/;
function hostName(destination) {
    let host = destination.replace(/^[a-z]+:\/\//i, '').replace(/\/.*$/, '');
    host = host.slice(host.lastIndexOf('@') + 1);
    if (host.startsWith('[')) host = host.slice(1).replace(/\].*$/, '');
    else if (host.split(':').length === 2) host = host.split(':')[0];
    return host.toLowerCase().replace(/\.$/, '');
}
function sshHosts(argv) {
    const command = commandName(argv[0]);
    const valued = sshValued[command];
    if (!valued) return [];
    const hosts = [];
    for (let i = 1; i < argv.length; i++) {
        const word = argv[i];
        if (word.startsWith('-') && word !== '-') {
            for (let j = 1; j < word.length; j++) {
                if (!valued.includes(word[j])) continue;
                const value = word.slice(j + 1) || argv[++i] || '';
                const option = /^(?:proxyjump|hostname)\s*=?\s*(.+)$/i.exec(value);
                if (word[j] === 'J') hosts.push(...value.split(','));
                else if (word[j] === 'o' && option) hosts.push(...option[1].split(','));
                break;
            }
        } else if (command === 'scp') {
            // A remote is [user@]host:path; a single letter before the colon is a Windows drive.
            const remote = /^(?:scp:\/\/)?(?:[^@/\\]*@)?(\[[^\]]*\]|[^:/\\]{2,}):/i.exec(word);
            if (remote) hosts.push(remote[1]);
        } else {
            hosts.push(command === 'sftp' && !/^\w+:\/\//.test(word) ? word.replace(/^(\[[^\]]*\]|[^:]*):.*$/, '$1') : word);
            break;
        }
    }
    return hosts.map(hostName);
}
function sshToSelf(argv, machine) {
    return machine.platform === 'win32' && sshHosts(argv).some((host) => loopback.test(host)
        || machine.addresses.includes(host) || machine.names.some((name) => host === name || host.startsWith(`${name}.`)));
}

// writesRunnerRoot(argv): a command given a path in C:\ProgramData\ElevatedRuns, in any of the
// ways the shells spell it, other than elevate and other than one that only reads: a reader, a
// copy whose destination is elsewhere, or icacls without a switch that changes access. An
// interpreter counts when its code or arguments name the root anywhere. Moving into the root
// with cd counts, since what follows would write there by a relative path.
// ProgramData is also reached through its short name and the `All Users` and `Application Data`
// junctions, and a path may carry the `\\?\` or `\\.\` prefix.
const programData = String.raw`(?:programdata(?:[\\/]+application data)?|progra~\d|users[\\/]+all users)`;
const rootPattern = String.raw`(?:(?:\\\\[?.]\\)?[a-z]:[\\/]+${programData}`
    + String.raw`|\/(?:mnt\/|cygdrive\/)?[a-z]\/+${programData}|%(?:programdata|allusersprofile)%`
    + String.raw`|\$(?:env:|\{env:|\{|\(\$env:)?(?:programdata|allusersprofile)[})]?)[\\/]+(?:elevatedruns|elevat~\d)(?![\w.-])`;
const runnerRoot = new RegExp(`^${rootPattern}`, 'i');
const runnerRootAnywhere = new RegExp(`(?<!\\w)${rootPattern}`, 'i');
const isRunnerRootPath = (word) => runnerRoot.test(word.replace(/^(?:-{1,2}[\w-]+[:=]|\w+=)/, ''));
// namesRunnerRoot(word): word, or one of its comma-separated pieces (an array's items, which
// shellWords joins by commas), is a path in the runner's root.
const namesRunnerRoot = (word) => [word, ...word.split(',').map((piece) => piece.trim())].some(isRunnerRootPath);
const readsOnly = new Set(['get-content', 'gc', 'cat', 'type', 'more', 'less', 'head', 'tail', 'ls', 'dir',
    'gci', 'get-childitem', 'get-item', 'gi', 'get-itemproperty', 'gp', 'get-itempropertyvalue', 'gpv',
    'test-path', 'resolve-path', 'rvpa', 'get-acl', 'select-string', 'sls', 'grep', 'rg', 'findstr', 'wc',
    'stat', 'get-filehash', 'md5sum', 'sha1sum', 'sha256sum', 'jq', 'diff', 'cmp', 'import-csv', 'ipcsv',
    'convertfrom-json', 'echo', 'write-output', 'write-host', 'split-path', 'join-path', 'tree', 'du', 'explorer']);
const copiers = new Set(['copy-item', 'cpi', 'copy', 'cp', 'xcopy']);
const interpreters = /^(node|python3?|py|perl|ruby|deno)$/;
const changesAccess = /^\/(grant|deny|remove|setowner|reset|inheritance|restore|setintegritylevel|substitute)/i;
function copyDestination(argv) {
    for (let i = 1; i < argv.length; i++) {
        const option = /^(?:-des\w*|-t|--target-directory)(?:[:=](.*))?$/i.exec(argv[i]);
        if (option) return option[1] ?? argv[i + 1] ?? '';
    }
    return argv.slice(1).filter((w) => !w.startsWith('-') && !/^\/[a-z?]{1,2}$/i.test(w)).pop() ?? '';
}
const redirectsIntoRoot = (argv) => argv.some((word, i) => word.includes('>')
    && namesRunnerRoot(word.slice(word.lastIndexOf('>') + 1) || argv[i + 1] || ''));
function writesRunnerRoot(argv) {
    if (redirectsIntoRoot(argv)) return true;
    const name = commandName(argv[0]);
    if (interpreters.test(name)) return argv.some((w) => runnerRootAnywhere.test(w));
    if (copiers.has(name)) return namesRunnerRoot(copyDestination(argv));
    if (name === 'elevate' || readsOnly.has(name) || (name === 'icacls' && !argv.some((w) => changesAccess.test(w)))) return false;
    return argv.some(namesRunnerRoot);
}

// pipesOutOfRoot(argvs): a command naming the root, followed in the same call by one that acts on
// the paths it is handed (`| Remove-Item`, `| ForEach-Object { Remove-Item $_ }`, `| xargs rm`).
const pathTakers = new Set(['remove-item', 'rm', 'ri', 'del', 'erase', 'rd', 'rmdir', 'move-item', 'mv', 'mi',
    'move', 'rename-item', 'ren', 'rni', 'clear-item', 'cli', 'set-item', 'si', 'set-itemproperty', 'sp',
    'clear-content', 'clc', 'set-acl']);
const takesPipedPath = (argv) => commandName(argv[0]) === 'xargs' || (pathTakers.has(commandName(argv[0]))
    && argv.slice(1).filter((w) => !w.startsWith('-')).every((w) => /^\$(_|psitem)\b/i.test(w)));
function pipesOutOfRoot(argvs) {
    const first = argvs.findIndex((argv) => argv.some(namesRunnerRoot));
    return first >= 0 && argvs.slice(first + 1).some(takesPipedPath);
}

// changesRunnerTask(argvs): a call that runs, changes, replaces or removes a scheduled task and
// names the `Elevated runs` task anywhere in it: by name, path or wildcard to a task command, as
// the value of an assignment, or as a word anywhere else in the call, so a task piped in, kept in a
// variable or picked out by Where-Object in the same call counts. Reading it, and ending a run,
// are allowed. The objects' routes follow the task commands.
const taskCmdlet = /^(get|start|set|register|unregister|enable|disable)-scheduledtask$/;
// An array handed to a native program arrives as its items (`schtasks @('/run','/tn','x')`), which
// shellWords joined by commas, so the words of schtasks and the task cmdlets are read split at
// their commas as well.
const withArrayItems = (argv) => argv.flatMap((w) => (w.includes(',') ? [w, ...w.split(',')] : [w]));
const changesTask = (argv) => {
    const name = commandName(argv[0]);
    if (name === 'schtasks') {
        return withArrayItems(argv).some((w) => /^(\/{1,2}|-)(run|change|delete|create)$/i.test(w));
    }
    return taskCmdlet.test(name) && name !== 'get-scheduledtask';
};
// wildcardParts(pattern, wql): pattern as parts, each { many } for any run of characters (`*`, and
// WQL's `%` when wql), { one } for any single character (`?`, and WQL's `_`), or { test } of one
// character: a literal, or a bracket set as PowerShell's wildcards and WQL's LIKE take it (`[E]`,
// `[a-f]`, and in WQL `[^x]`). A `[` with no `]` after it is a literal. Case is ignored, as Task
// Scheduler and WQL ignore it.
function bracketSet(body, wql) {
    const negated = wql && body.length > 1 && body.startsWith('^');
    const chars = negated ? body.slice(1) : body;
    const ranges = [];
    for (let i = 0; i < chars.length; i++) {
        const ranged = chars[i + 1] === '-' && i + 2 < chars.length;
        ranges.push([chars[i], ranged ? chars[i + 2] : chars[i]]);
        if (ranged) i += 2;
    }
    const inSet = (c) => [c.toLowerCase(), c.toUpperCase()]
        .some((x) => ranges.some(([low, high]) => x >= low && x <= high));
    return { set: true, test: (c) => inSet(c) !== negated };
}
function wildcardParts(pattern, wql) {
    const parts = [];
    for (let i = 0; i < pattern.length; i++) {
        const c = pattern[i];
        const close = c === '[' ? pattern.indexOf(']', i + 2) : -1;
        if (c === '*' || (wql && c === '%')) parts.push({ many: true });
        else if (c === '?' || (wql && c === '_')) parts.push({ one: true });
        else if (close > 0) {
            parts.push(bracketSet(pattern.slice(i + 1, close), wql));
            i = close;
        } else parts.push({ literal: c, test: (t) => t === c.toLowerCase() });
    }
    return parts;
}
// matchesWildcards(parts, text): the parts of a pattern match all of text, which is lower case.
// Linear in both, so a word made of wildcards cannot hang the hook the way a backtracking RegExp
// would.
function matchesWildcards(parts, text) {
    let row = [true, ...Array(text.length).fill(false)];
    for (const part of parts) {
        const next = [Boolean(part.many) && row[0]];
        for (let j = 1; j <= text.length; j++) {
            next[j] = part.many ? next[j - 1] || row[j] : row[j - 1] && (Boolean(part.one) || part.test(text[j - 1]));
        }
        row = next;
    }
    return row[text.length];
}
// isRunnerTaskName(text, { wql, letter }): text, after its last backslash, is `Elevated runs` or
// a wildcard for it: `*`, `?` and bracket sets, and WQL's `%` and `_` when wql. A wildcard needs a
// letter of its own, outside a bracket set, when letter, so a bare `*` or `%` (ForEach-Object's
// alias) or a regex such as `[a-z]*` is not taken for the task.
const isRunnerTaskName = (text, { wql = false, letter = false } = {}) => {
    const task = text.trim().split('\\').pop();
    if (task.length > 260) return false;
    const parts = wildcardParts(task, wql);
    if (!parts.some((p) => p.many || p.one || p.set)) return task.toLowerCase() === 'elevated runs';
    return (!letter || parts.some((p) => /[a-z]/i.test(p.literal ?? ''))) && matchesWildcards(parts, 'elevated runs');
};
const namesRunnerTask = (argv) => {
    const name = commandName(argv[0]);
    if (argv.length === 1 && isRunnerTaskName(argv[0])) return true;
    return (name === 'schtasks' || taskCmdlet.test(name))
        && withArrayItems(argv.slice(1)).some((word) => isRunnerTaskName(word.replace(/^-[\w-]+:/, '')));
};
// mentionsRunnerTask(word): any word naming the task, its comma-separated pieces included, and a
// quoted value inside it or an assignment's value, read with WQL's wildcards as a filter's are.
const mentionsRunnerTask = (word) => [word, ...word.split(',')].some((w) => isRunnerTaskName(w, { letter: true }))
    || [word.replace(/^[^=]*=+/, ''), ...[...word.matchAll(/'([^']*)'|"([^"]*)"/g)].map((m) => m[1] ?? m[2])]
        .some((w) => isRunnerTaskName(w, { wql: true, letter: true }));
// selectsRunnerTask(argv): a value compared with a task's TaskName, TaskPath or URI, by `=`, WQL's
// LIKE or PowerShell's -like or -eq, that may select the task, its wildcards read as WQL's: a
// TaskName matching it with no letter needed (so `LIKE '%'` counts), or a TaskPath or URI wildcard
// matching the root folder `\` or the task's URI. PowerShell's -eq compares as text, so its value
// counts only when it is the task's name. The comparison may be inside a word (a WQL filter, whose
// `\\` is one backslash, or a hashtable entry `TaskName='*'`) or spread over words
// (`TaskName = '*'`, `Where-Object TaskName -like *`).
const selectorProperty = String.raw`\b(task(?:name|path)|uri)`;
const selectorOperator = String.raw`(=|-[ic]?(?:like|eq)\b|like\b)`;
const selectorInWord = new RegExp(
    String.raw`${selectorProperty}\s*${selectorOperator}\s*(?:'([^']*)'|"([^"]*)"|([^\s'"]+))`, 'gi');
const selectorWords = new RegExp(String.raw`^(?:\$_\.)?${selectorProperty}$`, 'i');
const selectorOperatorWord = new RegExp(`^${selectorOperator}$`, 'i');
function selectorMatches(property, operator, value) {
    if (value.length > 260) return false;
    const equality = /^-[ic]?eq$/i.test(operator);
    if (/^taskname$/i.test(property)) {
        return equality ? value.trim().toLowerCase() === 'elevated runs' : isRunnerTaskName(value, { wql: true });
    }
    if (equality) return false;
    const parts = wildcardParts(value, true);
    const target = /^taskpath$/i.test(property) ? '\\' : '\\elevated runs';
    return parts.some((p) => p.many || p.one || p.set) && matchesWildcards(parts, target);
}
const selectsRunnerTask = (argv) => argv.some((word, i) => {
    const spread = selectorWords.exec(word);
    if (spread && selectorOperatorWord.test(argv[i + 1] ?? '') && i + 2 < argv.length) {
        return selectorMatches(spread[1], argv[i + 1], argv[i + 2]);
    }
    return [...word.matchAll(selectorInWord)].some(([, property, operator, single, double, bare]) => selectorMatches(property,
        operator, bare ?? (single ?? double).replace(/\\\\/g, '\\')));
});
const namesRunnerTaskAnywhere = (argvs) => argvs.some(namesRunnerTask)
    || argvs.some((argv) => argv.some(mentionsRunnerTask)) || argvs.some(selectsRunnerTask);

// The same through Task Scheduler's objects. COM: Schedule.Service, by ProgID or CLSID, in the call
// with a method that runs, registers or deletes a task, or sets its Enabled, called on an object
// (`.Run(`, `.Run.Invoke(`, `.PSObject.Methods['Run'].Invoke(`, `| % RunEx`) or by InvokeMember.
// CIM and WMI: a command that invokes a method other than a Stop or a Get, or sets, creates or
// removes an instance, or a method that starts, enables, disables, registers, deletes or puts
// called on an object, in the call with MSFT_ScheduledTask or PS_ScheduledTask or a
// *-ScheduledTask cmdlet, whose instances are of that class. Either way the call must name the
// task, as changesRunnerTask says.
const scheduleService = /^(schedule\.service(\.\d+)?|\{?0f87369f-a4e5-4cfc-bd3e-73e6154572dd\}?)$/i;
const comChange = /^(run|runex|registertask|registertaskdefinition|deletetask|setsecuritydescriptor|invokemember)$/i;
const usesScheduleService = (argv) => argv.some((w) => w.replace(/^-[\w-]+:/, '').replace(/^\[[^\]]*\]/, '')
    .split(',').some((piece) => scheduleService.test(piece.trim())));
const memberCalled = (word) => (/\[(\w+)\]\.invoke$/i.exec(word) ?? /\.(\w+)(\.invoke)?$/i.exec(word))?.[1] ?? '';
const changesThroughCom = (argv) => {
    const member = memberCalled(argv[0]);
    if (comChange.test(member)) return true;
    if (/\.enabled\s*=|\.enabled$/i.test(argv[0]) && (argv[0].includes('=') || argv[1]?.startsWith('='))) return true;
    return ['foreach-object', '%', 'foreach'].includes(commandName(argv[0])) && argv.slice(1).some((w) => comChange.test(w));
};
const cimInvokers = new Set(['invoke-cimmethod', 'icim', 'invoke-wmimethod', 'iwmi']);
const cimChangers = new Set(['set-ciminstance', 'scim', 'new-ciminstance', 'ncim', 'remove-ciminstance', 'rcim',
    'set-wmiinstance', 'swmi', 'remove-wmiobject', 'rwmi']);
const readsOrStops = /^(stop|get)/i;
const cimMemberChange = /^(start\w*|enable\w*|disable\w*|register\w*|delete|put|invokemethod)$/i;
function changesThroughCim(argv) {
    const name = commandName(argv[0]);
    if (cimChangers.has(name) || cimMemberChange.test(memberCalled(argv[0]))) return true;
    if (name === 'wmic') {
        const call = argv.findIndex((w) => /^call$/i.test(w));
        return call >= 0 ? !readsOrStops.test(argv[call + 1] ?? '') : argv.some((w) => /^(delete|set|create)$/i.test(w));
    }
    if (!cimInvokers.has(name)) return false;
    for (let i = 1; i < argv.length; i++) {
        const option = /^-([a-z]+)(?::([\s\S]*))?$/i.exec(argv[i]);
        if (option && isOption(option[1].toLowerCase(), ['methodname', 'name'])) {
            return !readsOrStops.test(option[2] ?? argv[i + 1] ?? '');
        }
    }
    return true;
}
const taskClass = /(?<![a-z])(msft|ps)_scheduledtask(?![\w])/i;
const namesTaskClass = (argv) => taskCmdlet.test(commandName(argv[0])) || argv.some((w) => taskClass.test(w));
const changesRunnerTask = (argvs) => (argvs.some(changesTask)
    || (argvs.some(usesScheduleService) && argvs.some(changesThroughCom))
    || (argvs.some(changesThroughCim) && argvs.some(namesTaskClass))) && namesRunnerTaskAnywhere(argvs);

// isData(argv): a PowerShell hashtable entry (`Path='…'`), which runs nothing; only the shells
// with POSIX assignments drop such a word (withoutPrefixes). splatsRunnerRoot(argvs): an entry
// naming the runner's root in the call with a command, not a reader, splatted (`Set-Content @p`).
const isData = (argv) => /^[A-Za-z_]\w*=/.test(argv[0]);
const splatsRunnerRoot = (argvs) => argvs.some((argv) => isData(argv) && argv.some(namesRunnerRoot))
    && argvs.some((argv) => !isData(argv) && !readsOnly.has(commandName(argv[0])) && argv.some((w) => /^@\w+$/.test(w)));

// enablesRunner(argv): elevate, with enable among its words.
const enablesRunner = (argv) => commandName(argv[0]) === 'elevate'
    && argv.slice(1).some((w) => w.toLowerCase() === 'enable');

// elevation(pipes, machine): 'deny', 'ask' or null for these pipelines and the code their commands
// hand to another shell, which is judged in their place, the wrapper's own redirect included. A
// command Start-Process, `start`, xargs, find or wmic launches is judged as well as the launcher.
function elevation(pipes, machine, depth = 0) {
    const argvs = withRuns(pipes.flat());
    const answers = argvs.map((argv) => {
        if (isData(argv)) return null;
        const handed = depth < 4 && handedCode(argv);
        if (handed) {
            if (redirectsIntoRoot(argv)) return 'deny';
            return elevation([...handed.texts.flatMap((t) => shellWords(t, handed.tool)), ...handed.argvs.map((a) => [a])],
                machine, depth + 1);
        }
        const launches = (depth < 4 ? launched(argv) : []).map((program) => elevation([[program]], machine, depth + 1));
        if (launches.includes('deny')) return 'deny';
        if (startsElevated(argv) || runsAsAdmin(argv, machine) || sshToSelf(argv, machine) || writesRunnerRoot(argv)) return 'deny';
        return enablesRunner(argv) || launches.includes('ask') ? 'ask' : null;
    });
    if (changesRunnerTask(argvs) || pipesOutOfRoot(argvs) || splatsRunnerRoot(argvs) || answers.includes('deny')) return 'deny';
    return answers.includes('ask') ? 'ask' : null;
}

// verdict(tool, command, machine): { decision: 'deny' | 'ask', reason } or null to let the call
// through. A refusal wins over a question, so approving a merge cannot carry a refused write with
// it. machine is this one unless a test says otherwise.
export function verdict(tool, command, machine = thisMachine()) {
    if (typeof command !== 'string') return null;
    const bodiless = withoutHeredocBodies(command);
    const stripped = pipelines(withoutQuotes(bodiless));
    if (tool === 'Bash' && stripped.some(writesThroughShell)) return { decision: 'deny', reason: writeThroughShell };
    const elevated = elevation(shellWords(bodiless, tool), machine);
    if (elevated === 'deny') return { decision: 'deny', reason: elevatedThroughRunner };
    // gh api's path and a graphql query are quoted strings, so those are read with quotes in.
    const raw = pipelines(bodiless).flatMap(commands);
    const merges = stripped.flatMap(commands).some((c) => ghMerge.test(c))
        || raw.some((c) => ghApiMerge.test(c) || ghGraphqlMerge.test(c));
    const asks = [merges && mergeIsHuman, elevated === 'ask' && enableIsHuman].filter(Boolean);
    return asks.length ? { decision: 'ask', reason: asks.join(' ') } : null;
}

if (process.argv[1] && realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) {
    // Defensive: a hand-run test from Windows PowerShell 5.1 pipes a byte-order mark first.
    const input = JSON.parse(readFileSync(0, 'utf8').replace(/^﻿/, ''));
    const answer = verdict(input.tool_name, input.tool_input?.command);
    if (answer) {
        process.stdout.write(JSON.stringify({
            hookSpecificOutput: {
                hookEventName: 'PreToolUse',
                permissionDecision: answer.decision,
                permissionDecisionReason: answer.reason,
            },
        }));
    }
}
