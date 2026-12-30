import { randomBytes } from 'node:crypto';

import { assertFarmCompatible, runClients } from './compatibility.ts';
import { endLease } from './exec.ts';
import { allocateQueued, FARM_DOWN, gather, recordLease, UPLOAD_CUT, type Platform } from './farm.ts';
import { startBootRelay, type BootRelay } from './relay.ts';
import { configureTransfers, transfer } from './transfers.ts';
import { acrossTunnel } from './tunnel.ts';

import type { DeviceLease, DeviceProvider, DeviceRequest } from '@e2e-dev/mobile';
import type { createAgentDeviceClient } from 'agent-device';

export type DeviceMode = 'slim' | 'full';

/** Where the farm answers, what to lease from it, and how the run treats the lease. */
export interface SimlockOptions {
    /** The simlock gateway or worker, without `/v1`: `https://simlock.example.com`. */
    readonly url: string;
    /** The simlock agent token the run leases with. */
    readonly token: string;
    readonly platform: Platform;
    /** A model the farm's catalog lists (`GET /v1/catalog?platform=…`): `iPhone 17 Pro`, `Pixel 6`. */
    readonly device: string;
    /** OS version (Android API level, iOS runtime) to lease; the farm's default for the model when omitted. */
    readonly osVersion?: string;
    /** Android system image tag, e.g. `aosp_atd` or `google_apis`; the farm's choice when omitted. */
    readonly imageTag?: string;
    /**
     * `'full'` leases an unslimmed device: Apple Pay and other PassKit/Wallet flows need one on
     * iOS. `'slim'` asks for a slimmed one. The farm's default (slim) when omitted.
     */
    readonly deviceMode?: DeviceMode;
    /**
     * iOS only. `'runner'` takes screenshots with the XCTest runner instead of simctl: its stills have
     * no Dynamic Island. agent-device's
     * default capture when omitted.
     */
    readonly iosScreenshotBackend?: 'runner';
    /**
     * Android only. `'off'` (default) sets the window, transition and animator scales to 0 once per lease, after the
     * install, as mobile-ci's emulator action always did: a window still sliding in when a test starts reports a
     * shifted viewport, and gestures fail as out of bounds. `'on'` keeps real animations, for lanes that record them.
     */
    readonly animations?: 'off' | 'on';
    /** Apps (`.app` or `.apk`) installed on every leased device after the app under test. */
    readonly extraApps?: readonly string[];
    /** Lease TTL, renewed every third of it. Short, so a run killed before it releases frees its device within one TTL. Default 3 min. */
    readonly ttlMs?: number;
    /**
     * Big transfers in flight at once on this machine, across the runner and all its workers: app uploads and
     * exec payloads over 1 MiB (E2EDrop files and archives). Each crosses the tunnel, where a request past 100 s
     * ends in a 524. Default 3.
     */
    readonly installConcurrency?: number;
    /** How long a slot may wait in the farm's queue before the run fails. Default 20 min. */
    readonly queueMs?: number;
    /** With `leaseFirst`: how long a run that has its first device waits for the rest before it starts without them. Default 5 min. */
    readonly restMs?: number;
    /** simlock tenant the leases are filed under; name your project. Default `mobile-ci-e2e`. */
    readonly tenant?: string;
}

type ClientFactory = typeof createAgentDeviceClient;
type Client = ReturnType<ClientFactory>;

interface Scope {
    readonly tenant: string;
    readonly runId: string;
    readonly leaseId: string;
    readonly leaseBackend: `${Platform}-instance`;
    readonly leaseProvider: 'proxy';
    readonly clientId: string;
    readonly deviceKey?: string;
}

interface Leased {
    readonly id: string;
    readonly deviceId: string;
    readonly session: string;
    readonly scope: Scope;
    /** Stops renewing the lease. */
    readonly stop: () => void;
}

interface Held extends DeviceLease {
    readonly stop: () => void;
    readonly scope: Scope;
}

/** The part of a run a lease belongs to: what `acquire` and an engine's `prepare` both are told. */
type Run = Pick<DeviceRequest, 'runId' | 'targetName' | 'projectRoot' | 'signal' | 'log'>;

/** The provider `simlockDevices` returns: a `DeviceProvider` that can lease before the engine asks, for `leaseFirst`. */
export interface SimlockDevices extends DeviceProvider {
    /** Leases up to `slots` devices for the run's target, calls `start` with how many the farm granted, and gives back those no `acquire` in it took. */
    withDevices<T>(run: Run & { readonly slots: number }, start: (slots: number) => Promise<T>): Promise<T>;
}

/** The wait before an upload the tunnel cut off is sent again, times the attempt: long enough for other uploads to finish. */
const UPLOAD_BACKOFF_MS = 15_000;

/** A leased device that could not be set up (an app install failed): another device may well succeed. */
export class DeviceSetupFailed extends Error {}

const runTarget = ({ runId, targetName }: Pick<Run, 'runId' | 'targetName'>): string => `${runId} ${targetName}`;

/** A time option in milliseconds, brought into the range of Node's timers: they refuse fractions, and past 2^31 - 1 fire at once. */
const positive = (name: string, value: number | undefined, fallback: number): number => {
    if (value === undefined) {
        return fallback;
    }
    if (!Number.isFinite(value) || value <= 0) {
        throw new Error(`simlockDevices: ${name} must be a positive number; got ${String(value)}`);
    }
    return Math.min(Math.ceil(value), 2 ** 31 - 1);
};

const whole = (name: string, value: number | undefined, fallback: number): number => {
    if (value !== undefined && (!Number.isInteger(value) || value < 1)) {
        throw new Error(`simlockDevices: ${name} must be a whole number of at least 1; got ${String(value)}`);
    }
    return value ?? fallback;
};

function validated(options: SimlockOptions) {
    if (!/^https?:\/\/[^/]/.test(options.url ?? '')) {
        throw new Error(`simlockDevices: url must be an http(s) URL of the simlock gateway or worker; got ${JSON.stringify(options.url)}`);
    }
    if (!options.token) {
        throw new Error('simlockDevices: token is required (the simlock agent token, e.g. process.env.SIMLOCK_TOKEN)');
    }
    if (options.platform !== 'ios' && options.platform !== 'android') {
        throw new Error(`simlockDevices: platform must be 'ios' or 'android'; got ${JSON.stringify(options.platform)}`);
    }
    if (!options.device) {
        throw new Error('simlockDevices: device is required (a model from the farm catalog)');
    }
    if (options.deviceMode !== undefined && options.deviceMode !== 'slim' && options.deviceMode !== 'full') {
        throw new Error(`simlockDevices: deviceMode must be 'slim' or 'full'; got ${JSON.stringify(options.deviceMode)}`);
    }
    if (options.animations !== undefined) {
        if (options.animations !== 'off' && options.animations !== 'on') {
            throw new Error(`simlockDevices: animations must be 'off' or 'on'; got ${JSON.stringify(options.animations)}`);
        }
        if (options.platform !== 'android') {
            throw new Error(`simlockDevices: animations applies to Android only (agent-device has no iOS equivalent); this target's platform is '${options.platform}'`);
        }
    }
    if (options.iosScreenshotBackend !== undefined) {
        if (options.iosScreenshotBackend !== 'runner') {
            throw new Error(`simlockDevices: iosScreenshotBackend must be 'runner'; got ${JSON.stringify(options.iosScreenshotBackend)}`);
        }
        if (options.platform !== 'ios') {
            throw new Error(`simlockDevices: iosScreenshotBackend applies to iOS only; this target's platform is '${options.platform}'`);
        }
    }
    return {
        baseUrl: `${options.url.replace(/\/$/, '')}/v1/agent-device`,
        ttlMs: positive('ttlMs', options.ttlMs, 3 * 60_000),
        installConcurrency: whole('installConcurrency', options.installConcurrency, 3),
        queueMs: positive('queueMs', options.queueMs, 20 * 60_000),
        restMs: positive('restMs', options.restMs, 5 * 60_000),
        tenant: options.tenant || 'mobile-ci-e2e'
    };
}

/**
 * A `DeviceProvider` for `@e2e-dev/mobile` that leases one iOS simulator or Android emulator per
 * worker slot from a simlock farm through its agent-device proxy (`/v1/agent-device`). The run
 * drives the device from this machine, Linux included; the app is uploaded, not copied to the
 * farm. Each slot holds its own short lease, renewed while held, recorded in
 * `.e2e/simlock-leases.json`, and released at the end of the run, when simlock wipes the device.
 */
export function simlockDevices(options: SimlockOptions): SimlockDevices {
    return createProvider(options, async () => (await import('agent-device')).createAgentDeviceClient, UPLOAD_BACKOFF_MS, () =>
        assertFarmCompatible(options.url, options.token, () => runClients())
    );
}

/**
 * `simlockDevices` with the agent-device client and the farm check injected; for tests. `preflight` runs once, before
 * the first lease, and its rejection fails every slot without asking the farm for a device.
 */
export function createProvider(
    options: SimlockOptions,
    loadClient: () => Promise<ClientFactory>,
    uploadBackoffMs = UPLOAD_BACKOFF_MS,
    preflight: () => Promise<string | undefined> = async () => undefined
): SimlockDevices {
    const { baseUrl, ttlMs, installConcurrency, queueMs, restMs, tenant } = validated(options);
    const { platform, device, token } = options;
    const leaseBackend = `${platform}-instance` as const;
    const held = new Map<string, Held>();
    const gathered = new Map<string, Leased[]>();
    configureTransfers(options.url, installConcurrency);
    let relay: Promise<BootRelay> | undefined;
    let acquiring = 0;
    let compatible: Promise<void> | undefined;

    const client = async (session: string, scope?: Scope): Promise<Client> =>
        (await loadClient())({ daemonBaseUrl: baseUrl, daemonAuthToken: token, session, ...scope });

    const startRelay = (): Promise<BootRelay> => {
        relay ??= startBootRelay(baseUrl, { runnerScreenshots: options.iosScreenshotBackend === 'runner' }).catch((cause: unknown) => {
            relay = undefined;
            throw cause;
        });
        return relay;
    };

    /** Closes the relay once no lease is held and none is being acquired; a later acquire starts a new one. */
    const closeIdleRelay = async (): Promise<void> => {
        if (held.size === 0 && acquiring === 0 && relay !== undefined) {
            const closing = relay;
            relay = undefined;
            await (await closing).close().catch(() => undefined);
        }
    };

    const checkFarm = async (log: Run['log']): Promise<void> => {
        compatible ??= preflight().then(line => {
            if (line !== undefined) {
                log(line);
            }
        });
        await compatible;
    };

    const lease = async ({ runId, projectRoot, log }: Run, signal: AbortSignal, name: string): Promise<Leased> => {
        const session = `e2e-${runId.slice(0, 12)}-${name}`;
        const started = Date.now();
        const base = { tenant, runId, leaseBackend, leaseProvider: 'proxy' as const, clientId: randomBytes(8).toString('hex') };
        const c = await client(session);
        const granted = await allocateQueued({
            platform,
            allocate: (leaseId, asking) =>
                c.leases.allocate({
                    ...base,
                    leaseId,
                    ttlMs,
                    platform,
                    target: 'mobile',
                    device,
                    signal: asking,
                    ...(options.osVersion === undefined ? {} : { osVersion: options.osVersion }),
                    ...(options.imageTag === undefined ? {} : { imageTag: options.imageTag }),
                    ...(options.deviceMode === undefined ? {} : { deviceMode: options.deviceMode })
                }),
            release: leaseId => endLease(options, leaseId),
            log,
            signal,
            queueMs
        });
        const scope: Scope = {
            ...base,
            leaseId: granted.leaseId,
            clientId: granted.clientId ?? base.clientId,
            ...(granted.deviceKey === undefined ? {} : { deviceKey: granted.deviceKey })
        };
        // A simulator by UDID (`ios:mobile:<udid>`), an emulator by adb serial (`android:mobile:<serial>`):
        // the proxy lists every device the token holds, so each command names the leased one.
        const deviceId = granted.deviceKey?.split(':').pop();
        try {
            recordLease(projectRoot, granted.leaseId);
            if (!deviceId) {
                throw new Error(`simlock lease ${granted.leaseId} names no device (deviceKey ${String(granted.deviceKey)})`);
            }
        } catch (cause) {
            await giveBack({ id: granted.leaseId, stop: () => undefined }, log);
            throw cause;
        }
        log(`simlock lease ${granted.leaseId} granted in ${Date.now() - started} ms (${device} ${deviceId})`);
        let missed = 0;
        const timer = setInterval(
            () => {
                c.leases
                    .heartbeat({ ...scope, ttlMs })
                    .then(() => {
                        missed = 0;
                    })
                    .catch((cause: unknown) => {
                        missed += 1;
                        log(
                            missed >= 2
                                ? `simlock lease ${granted.leaseId} missed ${missed} heartbeats: it may have expired, and failures on its device are infrastructure, not tests (${String(cause)})`
                                : `simlock heartbeat failed: ${String(cause)}`
                        );
                    });
            },
            // simlock never grants less than 5 s.
            Math.max(5_000, ttlMs) / 3
        );
        timer.unref();
        return { id: granted.leaseId, deviceId, session, scope, stop: () => clearInterval(timer) };
    };

    /** Ends a lease no run will drive. The engine releases only leases `acquire` returned: this one goes now, not one TTL later. */
    const giveBack = async ({ id, stop }: Pick<Leased, 'id' | 'stop'>, log: Run['log']): Promise<void> => {
        stop();
        await endLease(options, id).catch((cause: unknown) => log(`simlock: releasing unused lease ${id} failed: ${String(cause)}`));
    };

    const setUp = async (leased: Leased, request: DeviceRequest): Promise<DeviceLease> => {
        const { deviceId, scope } = leased;
        try {
            request.signal.throwIfAborted();
            const selection = platform === 'android' ? { serial: deviceId } : { udid: deviceId };
            const scoped = await client(leased.session, scope);
            const install = async (appPath: string, app?: string): Promise<void> => {
                try {
                    // Each attempt takes its own transfer slot, so other uploads run during the backoff.
                    await acrossTunnel(
                        () => {
                            request.signal.throwIfAborted();
                            return transfer(options.url, () => scoped.apps.install({ platform, ...selection, appPath, ...(app === undefined ? {} : { app }) }));
                        },
                        cause => {
                            const cut = UPLOAD_CUT.test(String(cause));
                            if (cut) {
                                request.log(`simlock: the tunnel cut off the upload to ${deviceId} (${String(cause)}); sending it again`);
                            }
                            return cut;
                        },
                        uploadBackoffMs
                    );
                } catch (cause) {
                    throw new DeviceSetupFailed(`${cause instanceof Error ? cause.message : String(cause)} (${deviceId})`, { cause });
                }
            };
            if (request.appPath !== undefined) {
                const installStarted = Date.now();
                await install(request.appPath, request.app);
                request.log(`simlock uploaded and installed ${request.app ?? request.appPath} in ${Date.now() - installStarted} ms`);
            }
            for (const extra of options.extraApps ?? []) {
                await install(extra);
            }
            if (platform === 'android' && options.animations !== 'on') {
                try {
                    await scoped.settings.update({ platform, serial: deviceId, setting: 'animations', state: 'off' });
                } catch (cause) {
                    throw new DeviceSetupFailed(`${cause instanceof Error ? cause.message : String(cause)} (${deviceId})`, { cause });
                }
            }
            const entry: Held = {
                id: leased.id,
                daemon: { baseUrl: (await startRelay()).baseUrl, authToken: token },
                client: scope,
                deviceId,
                ...(request.appPath === undefined || request.app === undefined ? {} : { installedApp: request.app }),
                stop: leased.stop,
                scope
            };
            held.set(entry.id, entry);
            return entry;
        } catch (cause) {
            await giveBack(leased, request.log);
            throw cause;
        }
    };

    return {
        name: 'simlock',
        async withDevices(run, start) {
            await checkFarm(run.log);
            const devices = await gather(run.slots, restMs, run.signal, (slot, signal) =>
                lease(run, signal, String(slot)).catch((cause: unknown) => {
                    if (!signal.aborted) {
                        run.log(`simlock: no device for slot ${slot}: ${String(cause)}`);
                    }
                    throw cause;
                })
            );
            const granted = devices.length;
            gathered.set(runTarget(run), devices);
            try {
                run.signal.throwIfAborted();
                if (granted < run.slots) {
                    run.log(`simlock: leased ${granted} of ${run.slots} ${platform} devices; starting with those`);
                }
                return await start(granted);
            } finally {
                gathered.delete(runTarget(run));
                await Promise.all(devices.map(leased => giveBack(leased, run.log)));
            }
        },
        async acquire(request: DeviceRequest): Promise<DeviceLease> {
            if (request.platform !== platform) {
                throw new Error(`simlockDevices leases ${platform} devices; the target asked for ${request.platform}`);
            }
            await checkFarm(request.log);
            acquiring += 1;
            try {
                const ready = gathered.get(runTarget(request))?.shift();
                return await setUp(ready ?? (await lease(request, request.signal, String(request.slot))), request);
            } catch (cause) {
                // One bad device must not fail the run: its lease is already released, so lease another,
                // once. A farm that is down fails every slot at once, and a swap would only add load. A slot cannot
                // be dropped instead: @e2e-dev/mobile fails the run when any acquire rejects.
                if (!(cause instanceof DeviceSetupFailed) || FARM_DOWN.test(cause.message)) {
                    throw cause;
                }
                request.signal.throwIfAborted();
                request.log(`simlock: ${cause.message}; leasing another device`);
                return await setUp(await lease(request, request.signal, `${request.slot}-r1`), request);
            } finally {
                acquiring -= 1;
                await closeIdleRelay();
            }
        },
        async release(lease: DeviceLease, context): Promise<void> {
            const entry = held.get(lease.id);
            if (entry === undefined) {
                return;
            }
            entry.stop();
            try {
                const c = await client(`release-${lease.id.slice(0, 8)}`);
                await c.leases.release({ ...entry.scope, signal: context.signal });
            } finally {
                // A failed release still frees this process: the farm reclaims the lease after one TTL.
                held.delete(lease.id);
                await closeIdleRelay();
            }
        }
    };
}
