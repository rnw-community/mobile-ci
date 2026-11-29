import { existsSync, readFileSync, realpathSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

/**
 * The oldest agent-device client that speaks each RPC protocol a simlock farm's agent-device proxy reports. A client
 * on another protocol is refused (simlock 0.9.0 speaks protocol 3 and needs agent-device 0.21.40, simlock's
 * MIN_AGENT_DEVICE_VERSION). Add a row when a farm moves to a new protocol.
 */
export const MIN_CLIENT_FOR_PROTOCOL: Readonly<Record<number, string>> = { 3: '0.21.40' };

/** What the farm's agent-device proxy and the daemon behind it report on `GET /v1/agent-device/health`. */
export interface FarmEnd {
    readonly service?: string;
    readonly version?: string;
    readonly protocol: number;
}

/** One agent-device copy the run loads, and the package that loads it. */
export interface ClientCopy {
    readonly user: string;
    readonly version: string;
    /** Where the copy is installed, when it was found on disk. */
    readonly path?: string;
}

/** `version` ≥ `minimum` on major.minor.patch; a prerelease sorts below its release, as simlock compares them. */
export function isAtLeast(version: string, minimum: string): boolean {
    const parse = (value: string) => /^(\d+)\.(\d+)\.(\d+)(-[^+]*)?/.exec(value.trim());
    const found = parse(version);
    const needed = parse(minimum);
    if (found === null || needed === null) {
        return false;
    }
    for (let index = 1; index <= 3; index += 1) {
        const difference = Number(found[index]) - Number(needed[index]);
        if (difference !== 0) {
            return difference > 0;
        }
    }
    return found[4] === undefined;
}

/**
 * The RPC protocols the farm's agent-device proxy, and the daemon behind it, report. Undefined when the farm does not
 * answer or names no protocol: the lease request then gets the farm's own answer, and the queue waits out a farm that
 * is down.
 */
export async function farmEnds(url: string, token: string, fetchImpl: typeof fetch = fetch): Promise<FarmEnd[] | undefined> {
    try {
        const response = await fetchImpl(`${url.replace(/\/$/, '')}/v1/agent-device/health`, {
            headers: { authorization: `Bearer ${token}` },
            signal: AbortSignal.timeout(15_000)
        });
        if (!response.ok) {
            return undefined;
        }
        const body = (await response.json()) as Record<string, unknown>;
        const ends = [body, body.upstream]
            .filter((end): end is Record<string, unknown> => typeof end === 'object' && end !== null && typeof (end as Record<string, unknown>).rpcProtocolVersion === 'number')
            .map(end => ({
                protocol: end.rpcProtocolVersion as number,
                ...(typeof end.service === 'string' ? { service: end.service } : {}),
                ...(typeof end.version === 'string' ? { version: end.version } : {})
            }));
        return ends.length === 0 ? undefined : ends;
    } catch {
        return undefined;
    }
}

/** The package directory holding `from`: the nearest one up whose package.json is named `name`. */
function packageDir(from: string, name: string): string | undefined {
    for (let dir = realpathSync(from); ; dir = dirname(dir)) {
        const manifest = join(dir, 'package.json');
        if (existsSync(manifest)) {
            try {
                if ((JSON.parse(readFileSync(manifest, 'utf8')) as { name?: unknown }).name === name) {
                    return dir;
                }
            } catch {
                // An unreadable manifest is not the package; keep looking up.
            }
        }
        if (dirname(dir) === dir) {
            return undefined;
        }
    }
}

/** The agent-device a package in `dir` imports, found the way Node resolves it: the nearest node_modules up. */
function agentDeviceFrom(dir: string): ClientCopy | undefined {
    for (let at = realpathSync(dir); ; at = dirname(at)) {
        const manifest = join(at, 'node_modules', 'agent-device', 'package.json');
        if (existsSync(manifest)) {
            const { version } = JSON.parse(readFileSync(manifest, 'utf8')) as { version?: unknown };
            return { user: '', version: typeof version === 'string' ? version : 'unknown', path: dirname(realpathSync(manifest)) };
        }
        if (dirname(at) === at) {
            return undefined;
        }
    }
}

/** The agent-device each package in `packages` (name → a directory inside it) imports. */
export function installedClients(packages: Readonly<Record<string, string | undefined>>): ClientCopy[] {
    const copies: ClientCopy[] = [];
    for (const [user, from] of Object.entries(packages)) {
        if (from === undefined) {
            continue;
        }
        const dir = packageDir(from, user);
        const copy = dir === undefined ? undefined : agentDeviceFrom(dir);
        if (copy !== undefined) {
            copies.push({ ...copy, user });
        }
    }
    return copies;
}

/** The directory of `name` as Node resolves it from `from`: the nearest node_modules up that holds it. */
function packageFrom(from: string, name: string): string | undefined {
    for (let at = realpathSync(from); ; at = dirname(at)) {
        const dir = join(at, 'node_modules', name);
        if (existsSync(join(dir, 'package.json'))) {
            return dir;
        }
        if (dirname(at) === at) {
            return undefined;
        }
    }
}

/**
 * The run's agent-device copies, as installed: the one this package (in `here`) leases with, and the one
 * `@e2e-dev/mobile` sends each device command through. Not the version `@e2e-dev/mobile` reports on a device request:
 * that is the one its package.json declares, which an override replaces.
 */
export function runClients(here = dirname(fileURLToPath(import.meta.url))): ClientCopy[] {
    return installedClients({ '@mobile-ci/e2e-simlock': here, '@e2e-dev/mobile': packageFrom(here, '@e2e-dev/mobile') });
}

/**
 * Why the run's agent-device cannot talk to the farm, or undefined when it can (or when the farm speaks a protocol
 * this table does not know: agent-device's own check then names the side to upgrade).
 */
export function incompatibility(url: string, ends: readonly FarmEnd[], clients: readonly ClientCopy[]): string | undefined {
    const known = ends.filter(end => MIN_CLIENT_FOR_PROTOCOL[end.protocol] !== undefined);
    if (known.length === 0) {
        return undefined;
    }
    const minimum = known.map(end => MIN_CLIENT_FOR_PROTOCOL[end.protocol]!).reduce((a, b) => (isAtLeast(a, b) ? a : b));
    const stale = clients.filter(copy => !isAtLeast(copy.version, minimum));
    if (stale.length === 0) {
        return undefined;
    }
    // The newest agent-device the farm runs: a gateway proxy can report an older one than the daemon behind it.
    const farm = known.filter(end => end.version !== undefined).reduce<FarmEnd | undefined>((newest, end) => (newest === undefined || isAtLeast(end.version!, newest.version!) ? end : newest), undefined) ?? known[0]!;
    const pin = farm.version !== undefined && isAtLeast(farm.version, minimum) ? farm.version : minimum;
    return [
        `simlockDevices: the farm at ${url} speaks agent-device RPC protocol ${farm.protocol}${farm.version === undefined ? '' : ` (agent-device ${farm.version})`}, which refuses agent-device clients older than ${minimum}.`,
        ...stale.map(copy => `  ${copy.user} loads agent-device ${copy.version}${copy.path === undefined ? '' : ` (${copy.path})`}.`),
        `Pin agent-device to ${pin} in the e2e project and force every copy onto it (npm and pnpm "overrides", yarn "resolutions"): @e2e-dev/mobile depends on an exact agent-device of its own.`,
        'This is the project’s dependency, not a farm failure: no device was leased.'
    ].join('\n');
}

/**
 * Fails before any lease when an agent-device copy this run loads is older than the farm accepts. Resolves to the line
 * the run logs: what the farm speaks and which copies it checked, or that the farm did not say.
 */
export async function assertFarmCompatible(url: string, token: string, clients: () => ClientCopy[], fetchImpl: typeof fetch = fetch): Promise<string> {
    const ends = await farmEnds(url, token, fetchImpl);
    if (ends === undefined) {
        return 'simlock: the farm did not report its agent-device RPC protocol; agent-device versions not checked';
    }
    const copies = clients();
    const reason = incompatibility(url, ends, copies);
    if (reason !== undefined) {
        throw new Error(reason);
    }
    const farm = ends.map(end => `${end.service ?? 'agent-device'}${end.version === undefined ? '' : ` ${end.version}`} protocol ${end.protocol}`).join(', ');
    return `simlock: farm speaks ${farm}; agent-device ${copies.map(copy => `${copy.version} (${copy.user})`).join(', ')} accepted`;
}
