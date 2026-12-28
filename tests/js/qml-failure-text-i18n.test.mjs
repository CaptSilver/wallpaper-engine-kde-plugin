// Verify that user-visible failure messages and loading hints across main.qml
// and plugin/contents/ui/backend/*.qml go through i18nc and extract completely
// via po/Messages.sh (xgettext --c++ does not join JS "+" string concatenation,
// so any split literal silently produces a truncated msgid that never matches
// at runtime).

import { test } from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import {
    copyFileSync,
    mkdirSync,
    mkdtempSync,
    readdirSync,
    readFileSync,
    rmSync,
    symlinkSync,
} from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const repoRoot = join(dirname(fileURLToPath(import.meta.url)), '..', '..');

function isCiEnv() {
    return process.env.CI === 'true' || process.env.CI === '1' || process.env.WEK_IN_CI === '1';
}

const missingXgettext = (() => {
    try {
        execFileSync('xgettext', ['--version'], { stdio: 'ignore' });
        return false;
    } catch {
        return 'xgettext not on PATH';
    }
})();
const xgettextSkip = missingXgettext && !isCiEnv() ? missingXgettext : false;

function unescapePoString(raw) {
    return raw.replace(/\\(.)/g, (_, ch) => {
        if (ch === 'n') return '\n';
        if (ch === 't') return '\t';
        if (ch === 'r') return '\r';
        return ch;
    });
}

// Parse all msgid strings (including multi-line wrapped continuations) out of
// a gettext .pot file.
function parsePotMsgids(potText) {
    const msgids = new Set();
    const lines = potText.split('\n');
    let inMsgid = false;
    let current = '';

    const flush = () => {
        if (inMsgid) {
            if (current.length > 0) msgids.add(current);
            inMsgid = false;
            current = '';
        }
    };

    for (const line of lines) {
        const start = /^msgid\s+"(.*)"\s*$/.exec(line);
        if (start) {
            flush();
            inMsgid = true;
            current = unescapePoString(start[1]);
            continue;
        }
        if (inMsgid) {
            const cont = /^"(.*)"\s*$/.exec(line);
            if (cont) {
                current += unescapePoString(cont[1]);
                continue;
            }
            flush();
        }
    }
    flush();
    return msgids;
}

// Run po/Messages.sh inside an isolated scratch tree mirroring the repo layout
// (using per-file symlinks under src/ so GNU find -maxdepth 1 descends into it).
function extractPotFromTree() {
    assert.equal(
        missingXgettext,
        false,
        'xgettext is missing under CI / WEK_IN_CI — install gettext so i18n extraction checks do not skip silently',
    );
    const work = mkdtempSync(join(tmpdir(), 'wek-qml-i18n-'));
    try {
        mkdirSync(join(work, 'po'), { recursive: true });
        mkdirSync(join(work, 'src'), { recursive: true });
        mkdirSync(join(work, 'data'), { recursive: true });
        copyFileSync(join(repoRoot, 'po', 'Messages.sh'), join(work, 'po', 'Messages.sh'));
        symlinkSync(join(repoRoot, 'plugin'), join(work, 'plugin'));
        symlinkSync(join(repoRoot, 'data', 'wek.notifyrc'), join(work, 'data', 'wek.notifyrc'));
        for (const name of readdirSync(join(repoRoot, 'src'))) {
            if (name.endsWith('.cpp') || name.endsWith('.hpp')) {
                symlinkSync(join(repoRoot, 'src', name), join(work, 'src', name));
            }
        }
        execFileSync('sh', ['Messages.sh'], { cwd: join(work, 'po'), stdio: 'pipe' });
        return readFileSync(
            join(work, 'po', 'plasma_wallpaper_com.github.captsilver.wallpaperEngineKde.pot'),
            'utf8',
        );
    } finally {
        rmSync(work, { recursive: true, force: true });
    }
}

const EXPECTED_FAILURE_AND_HINT_MSGIDS = [
    'MPV could not load this video: %1',
    'MPV produced no frame within 15s.',
    'Video failed to load: %1',
    'error %1',
    'Web wallpaper failed to load: %1',
    'The scene produced no frame within 20 seconds. It may be corrupt, or use features this renderer does not support.',
    'Loading wallpaper…',
    'Backend creation failed.',
];

const EXPECTED_MAIN_RECOVERY_MSGIDS = [
    'Open the wallpaper settings (right-click the desktop → Configure Desktop and Wallpaper… → Wallpapers tab → Library) to pick your Steam library folder, then choose a Wallpaper Engine wallpaper.',
    'No wallpaper selected. Open the wallpaper settings and pick one from the Wallpapers or Videos tab.',
    'Application wallpapers ship a native Windows .exe host and cannot be rendered by this Linux plugin. Pick a Scene, Web, or Video wallpaper instead.',
    'Preset wallpapers are configuration overlays on another workshop entry; they are not standalone. Open the Workshop page (button below) for the source wallpaper.',
];

test(
    'backend failure messages and loading hint extract completely through Messages.sh',
    { skip: xgettextSkip },
    () => {
        const msgids = parsePotMsgids(extractPotFromTree());
        for (const expected of EXPECTED_FAILURE_AND_HINT_MSGIDS) {
            assert.ok(
                msgids.has(expected),
                `expected msgid not extracted by po/Messages.sh: ${JSON.stringify(expected)}`,
            );
        }
    },
);

test(
    'main.qml recovery copy i18nc calls extract in full without + truncation',
    { skip: xgettextSkip },
    () => {
        const msgids = parsePotMsgids(extractPotFromTree());
        for (const expected of EXPECTED_MAIN_RECOVERY_MSGIDS) {
            assert.ok(
                msgids.has(expected),
                `expected complete recovery msgid not extracted by po/Messages.sh: ${JSON.stringify(expected)}`,
            );
        }
    },
);

test(
    'committed .pot template contains every backend failure, loading hint, and main recovery msgid',
    () => {
        const potText = readFileSync(
            join(repoRoot, 'po', 'plasma_wallpaper_com.github.captsilver.wallpaperEngineKde.pot'),
            'utf8',
        );
        const msgids = parsePotMsgids(potText);
        for (const expected of [
            ...EXPECTED_FAILURE_AND_HINT_MSGIDS,
            ...EXPECTED_MAIN_RECOVERY_MSGIDS,
        ]) {
            assert.ok(
                msgids.has(expected),
                `committed .pot is missing expected msgid: ${JSON.stringify(expected)}`,
            );
        }
    },
);

test('main.qml and backend QML files do not split i18n literals with + concatenation', () => {
    const uiDir = join(repoRoot, 'plugin', 'contents', 'ui');
    const backendDir = join(uiDir, 'backend');
    const files = [
        join(uiDir, 'main.qml'),
        ...readdirSync(backendDir)
            .filter((f) => f.endsWith('.qml'))
            .map((f) => join(backendDir, f)),
    ];

    const violations = [];
    for (const filePath of files) {
        const text = readFileSync(filePath, 'utf8');
        const callRe = /\bi18n[a-z]*\s*\(/g;
        let m;
        while ((m = callRe.exec(text)) !== null) {
            // Walk balanced parens for this i18n* call (respecting quoted strings).
            let depth = 1;
            let i = m.index + m[0].length;
            let quote = null;
            while (i < text.length && depth > 0) {
                const ch = text[i];
                if (quote) {
                    if (ch === '\\') {
                        i += 2;
                        continue;
                    }
                    if (ch === quote) quote = null;
                } else if (ch === '"' || ch === "'") {
                    quote = ch;
                } else if (ch === '(') {
                    depth += 1;
                } else if (ch === ')') {
                    depth -= 1;
                }
                i += 1;
            }
            const callBody = text.slice(m.index, i);
            if (/["']\s*\+\s*["']/.test(callBody)) {
                const line = text.slice(0, m.index).split('\n').length;
                violations.push(`${filePath}:${line}: ${callBody.replace(/\s+/g, ' ')}`);
            }
        }
    }
    assert.deepEqual(
        violations,
        [],
        'i18n* calls must use a single string literal (xgettext --c++ truncates JS "+" concatenation):\n' +
            violations.join('\n'),
    );
});
