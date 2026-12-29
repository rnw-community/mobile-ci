import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createServer } from 'node:http';
import { afterEach, beforeEach, describe, it, mock } from 'node:test';

import { mobile } from '@e2e-dev/mobile';
import { isEngineHandle } from 'e2e/engine';

import { leaseFirst } from '../src/lease-first.ts';
import { createProvider, simlockDevices, type SimlockOptions } from '../src/provider.ts';
import { transfer } from '../src/transfers.ts';

import type { DeviceLease, DeviceRequest } from '@e2e-dev/mobile';
import type { AddressInfo } from 'node:net';

type Params = Record<string, unknown>;

/** What simlock's own release by lease id does on the farm of the running test. */
let endedById: (leaseId: string) => void;

/** A fake agent-device client: each allocate grants the next device key, and installs fail as scripted. */
function fakeFarm(deviceKeys: (string | undefined)[], installErrors: (string | undefined)[] = [], settingsErrors: (string | undefined)[] = []) {
    const calls = { allocate: [] as Params[], install: [] as Params[], settings: [] as Params[], release: [] as Params[], heartbeat: [] as Params[], sessions: [] as string[], allocateUrls: [] as string[], otherUrls: [] as string[] };
    let releaseError: Error | undefined;
    let heartbeatError: Error | undefined;
    const granted = new Map<string, string | undefined>();
    const factory = (config: Params) => {
        calls.sessions.push(String(config.session));
        const url = String(config.daemonBaseUrl);
        return {
            leases: {
                allocate: async (params: Params) => {
                    calls.allocate.push(params);
                    calls.allocateUrls.push(url);
                    if (deviceKeys.length === 0) {
                        // A full farm: the request waits in its queue until the client gives up.
                        await new Promise((_, reject) => (params.signal as AbortSignal).addEventListener('abort', () => reject(new Error('request canceled'))));
                    }
                    const deviceKey = deviceKeys.shift();
                    granted.set(String(params.leaseId), deviceKey);
                    return { leaseId: params.leaseId, clientId: params.clientId, ...(deviceKey === undefined ? {} : { deviceKey }) };
                },
                heartbeat: async (params: Params) => {
                    calls.heartbeat.push(params);
                    calls.otherUrls.push(url);
                    if (heartbeatError) throw heartbeatError;
                },
                release: async (params: Params) => {
                    if (params.deviceKey === undefined) throw new Error('Lease owner scope is required');
                    calls.release.push(params);
                    calls.otherUrls.push(url);
                    if (releaseError) throw releaseError;
                }
            },
            settings: {
                update: async (params: Params) => {
                    calls.settings.push(params);
                    const error = settingsErrors.shift();
                    if (error !== undefined) throw new Error(error);
                }
            },
            apps: {
                install: async (params: Params) => {
                    calls.install.push(params);
                    const error = installErrors.shift();
                    if (error !== undefined) throw new Error(error);
                }
            }
        };
    };
    endedById = leaseId => calls.release.push({ leaseId, deviceKey: granted.get(leaseId) });
    return {
        calls,
        load: async () => factory as never,
        failRelease: (error: Error) => (releaseError = error),
        failHeartbeat: (error: Error) => (heartbeatError = error)
    };
}

const android: SimlockOptions = { url: 'https://farm.test', token: 'tok', platform: 'android', device: 'Pixel 6', osVersion: '34', imageTag: 'aosp_atd', tenant: 'suuudokuuu' };
const ios: SimlockOptions = { url: 'https://farm.test/', token: 'tok', platform: 'ios', device: 'iPhone 17 Pro' };

function request(platform: 'ios' | 'android', overrides: Partial<DeviceRequest> = {}) {
    const logs: string[] = [];
    const req: DeviceRequest = {
        platform,
        runId: 'run-0123456789abcdef',
        targetName: platform,
        slot: 0,
        slots: 1,
        agentDeviceVersion: '0.21.36',
        app: 'com.example.app',
        appPath: platform === 'android' ? '/build/app.apk' : '/build/App.app',
        projectRoot: mkdtempSync(join(tmpdir(), 'e2e-simlock-')),
        env: {},
        signal: new AbortController().signal,
        log: line => logs.push(line),
        ...overrides
    };
    return { req, logs };
}

const releaseContext = { runId: 'r', targetName: 't', env: {}, signal: new AbortController().signal, log: () => undefined };

const relayAnswers = async (lease: DeviceLease): Promise<boolean> =>
    fetch(`${lease.daemon!.baseUrl}/rpc`, { method: 'POST', body: JSON.stringify({ id: 1, params: { command: 'boot', flags: { serial: 's' } } }) }).then(
        r => r.ok,
        () => false
    );

let realFetch: typeof fetch;
beforeEach(() => {
    realFetch = globalThis.fetch;
    globalThis.fetch = (async (input: string | URL | Request, init?: RequestInit) =>
        init?.method === 'DELETE' && String(input).startsWith('https://farm.test/v1/leases/')
            ? (endedById(String(input).split('/').pop()!), new Response('{}', { status: 202 }))
            : /^https:\/\/farm[-.]/.test(String(input)) ? assert.fail(`asked the farm for ${String(input)}`) : realFetch(input, init)) as typeof fetch;
});
afterEach(() => {
    globalThis.fetch = realFetch;
    mock.timers.reset();
});

describe('simlockDevices options', () => {
    it('fails closed on every malformed option, naming it', () => {
        const cases: [Partial<SimlockOptions>, string][] = [
            [{ url: 'farm.test' }, 'simlockDevices: url must be an http(s) URL of the simlock gateway or worker; got "farm.test"'],
            [{ token: '' }, 'simlockDevices: token is required (the simlock agent token, e.g. process.env.SIMLOCK_TOKEN)'],
            [{ platform: 'tvos' as never }, `simlockDevices: platform must be 'ios' or 'android'; got "tvos"`],
            [{ device: '' }, 'simlockDevices: device is required (a model from the farm catalog)'],
            [{ ttlMs: 0 }, 'simlockDevices: ttlMs must be a positive number; got 0'],
            [{ queueMs: Number.NaN }, 'simlockDevices: queueMs must be a positive number; got NaN'],
            [{ restMs: -1 }, 'simlockDevices: restMs must be a positive number; got -1'],
            [{ installConcurrency: -1 }, 'simlockDevices: installConcurrency must be a whole number of at least 1; got -1'],
            [{ installConcurrency: 0.5 }, 'simlockDevices: installConcurrency must be a whole number of at least 1; got 0.5'],
            [{ deviceMode: 'mode-full' as never }, `simlockDevices: deviceMode must be 'slim' or 'full'; got "mode-full"`],
            [{ platform: 'ios', iosScreenshotBackend: 'simctl' as never }, `simlockDevices: iosScreenshotBackend must be 'runner'; got "simctl"`],
            [{ iosScreenshotBackend: 'runner' }, "simlockDevices: iosScreenshotBackend applies to iOS only; this target's platform is 'android'"],
            [{ animations: 'slow' as never }, `simlockDevices: animations must be 'off' or 'on'; got "slow"`],
            [{ platform: 'ios', animations: 'off' }, "simlockDevices: animations applies to Android only (agent-device has no iOS equivalent); this target's platform is 'ios'"]
        ];
        for (const [override, message] of cases) {
            assert.throws(() => simlockDevices({ ...android, ...override }), { message });
        }
    });
});

describe('acquire and release', () => {
    it('checks the farm once, before the first lease, and a failed check leases nothing on any slot', async () => {
        const farm = fakeFarm(['android:mobile:e-1', 'android:mobile:e-2']);
        let checks = 0;
        const provider = createProvider(android, farm.load, undefined, async () => {
            checks += 1;
            throw new Error('simlockDevices: the farm at https://farm.test speaks agent-device RPC protocol 3');
        });
        for (const slot of [0, 1]) {
            await assert.rejects(provider.acquire(request('android', { slot }).req), /RPC protocol 3/);
        }
        assert.equal(checks, 1);
        assert.equal(farm.calls.allocate.length, 0);
    });

    it('leases an Android emulator from the android-instance backend and installs the APK on its serial', async () => {
        const farm = fakeFarm(['android:mobile:emulator-5586']);
        const provider = createProvider(android, farm.load);
        const { req, logs } = request('android');
        const lease = await provider.acquire(req);

        const allocate = farm.calls.allocate[0]!;
        assert.match(String(allocate.leaseId), /^[0-9a-f]{32}$/);
        assert.deepEqual({ ...allocate, leaseId: 'L', clientId: 'C', signal: undefined }, {
            tenant: 'suuudokuuu',
            runId: 'run-0123456789abcdef',
            leaseBackend: 'android-instance',
            leaseProvider: 'proxy',
            clientId: 'C',
            leaseId: 'L',
            ttlMs: 180_000,
            platform: 'android',
            target: 'mobile',
            device: 'Pixel 6',
            osVersion: '34',
            imageTag: 'aosp_atd',
            signal: undefined
        });
        assert.deepEqual(farm.calls.install, [{ platform: 'android', serial: 'emulator-5586', appPath: '/build/app.apk', app: 'com.example.app' }]);
        assert.equal(lease.deviceId, 'emulator-5586');
        assert.equal(lease.installedApp, 'com.example.app');
        assert.deepEqual(lease.client, {
            tenant: 'suuudokuuu',
            runId: 'run-0123456789abcdef',
            leaseBackend: 'android-instance',
            leaseProvider: 'proxy',
            clientId: allocate.clientId,
            leaseId: allocate.leaseId,
            deviceKey: 'android:mobile:emulator-5586'
        });
        assert.equal(lease.daemon?.authToken, 'tok');
        assert.match(lease.daemon!.baseUrl, /^http:\/\/127\.0\.0\.1:\d+$/);
        assert.deepEqual(JSON.parse(readFileSync(join(req.projectRoot, '.e2e', 'simlock-leases.json'), 'utf8')), [lease.id]);
        assert.match(logs[0]!, /^simlock lease [0-9a-f]{32} granted in \d+ ms \(Pixel 6 emulator-5586\)$/);
        assert.ok(await relayAnswers(lease));

        await provider.release(lease, releaseContext);
        assert.equal(farm.calls.release.length, 1);
        assert.equal(farm.calls.release[0]!.leaseId, lease.id);
        assert.equal(await relayAnswers(lease), false, 'the relay closes with the last lease');
    });

    it('leases an iOS simulator by UDID, under the default tenant, with no OS pin', async () => {
        const farm = fakeFarm(['ios:mobile:A1B2']);
        const provider = createProvider(ios, farm.load);
        const lease = await provider.acquire(request('ios').req);
        const allocate = farm.calls.allocate[0]!;
        assert.equal(allocate.tenant, 'mobile-ci-e2e');
        assert.equal(allocate.leaseBackend, 'ios-instance');
        assert.ok(!('osVersion' in allocate) && !('imageTag' in allocate));
        assert.deepEqual(farm.calls.install[0], { platform: 'ios', udid: 'A1B2', appPath: '/build/App.app', app: 'com.example.app' });
        assert.equal(lease.deviceId, 'A1B2');
        assert.equal(farm.calls.sessions[0], 'e2e-run-01234567-0');
        await provider.release(lease, releaseContext);
    });

    it('installs extra apps after the app under test, and reports no installed app without an appPath', async () => {
        const farm = fakeFarm(['ios:mobile:A1B2']);
        const provider = createProvider({ ...ios, extraApps: ['/support/E2EDrop.app'] }, farm.load);
        const lease = await provider.acquire(request('ios', { appPath: undefined }).req);
        assert.deepEqual(farm.calls.install, [{ platform: 'ios', udid: 'A1B2', appPath: '/support/E2EDrop.app' }]);
        assert.equal(lease.installedApp, undefined);
        await provider.release(lease, releaseContext);
    });

    it('sends deviceMode with the lease request, straight to the farm', async () => {
        const farm = fakeFarm(['ios:mobile:A1B2']);
        const provider = createProvider({ ...ios, deviceMode: 'full' }, farm.load);
        const { req } = request('ios');
        const lease = await provider.acquire(req);
        assert.deepEqual(farm.calls.allocateUrls, ['https://farm.test/v1/agent-device'], 'the relay would not pass a cancelled request on');
        assert.equal(farm.calls.allocate[0]!.deviceMode, 'full');
        await provider.release(lease, releaseContext);
    });

    it("an iOS target with iosScreenshotBackend: 'runner' gets runner screenshots through its lease's relay", async () => {
        const bodies: string[] = [];
        const gateway = createServer(async (req, res) => {
            const chunks: Buffer[] = [];
            for await (const chunk of req) chunks.push(chunk as Buffer);
            bodies.push(Buffer.concat(chunks).toString('utf8'));
            res.writeHead(200, { connection: 'close' }).end('{}');
        });
        await new Promise<void>(resolve => gateway.listen(0, '127.0.0.1', resolve));
        try {
            const url = `http://127.0.0.1:${(gateway.address() as AddressInfo).port}`;
            globalThis.fetch = realFetch;
            const farm = fakeFarm(['ios:mobile:A1B2']);
            const provider = createProvider({ ...ios, url, iosScreenshotBackend: 'runner' }, farm.load);
            const lease = await provider.acquire(request('ios').req);
            await realFetch(`${lease.daemon!.baseUrl}/rpc`, {
                method: 'POST',
                body: JSON.stringify({ id: 1, method: 'agent_device.command', params: { command: 'screenshot', flags: { screenshotPixelDensity: 3 } } })
            });
            assert.deepEqual(JSON.parse(bodies.at(-1)!).params.flags, { screenshotCaptureBackend: 'runner' });
            await provider.release(lease, releaseContext);
        } finally {
            await new Promise(resolve => gateway.close(resolve));
        }
    });

    it("uploads the app only in a free transfer slot, shared machine-wide with every worker's large drops", async () => {
        const farm = fakeFarm(['android:mobile:e-1']);
        const url = `https://farm-${Date.now()}.test`;
        const provider = createProvider({ ...android, url, installConcurrency: 1 }, farm.load);
        let release!: () => void;
        const holding = transfer(url, () => new Promise<void>(resolve => (release = resolve)));
        const acquiring = provider.acquire(request('android').req);
        await new Promise(resolve => setTimeout(resolve, 400));
        assert.equal(farm.calls.install.length, 0, 'the install waits while the only slot is held');
        release();
        await holding;
        const lease = await acquiring;
        assert.equal(farm.calls.install.length, 1);
        await provider.release(lease, releaseContext);
    });

    it("turns an Android lease's animations off once, after the app is installed", async () => {
        const farm = fakeFarm(['android:mobile:emulator-5586']);
        const provider = createProvider(android, farm.load);
        const lease = await provider.acquire(request('android').req);
        assert.deepEqual(farm.calls.settings, [{ platform: 'android', serial: 'emulator-5586', setting: 'animations', state: 'off' }]);
        await provider.release(lease, releaseContext);
        assert.equal(farm.calls.settings.length, 1);
    });

    it("leaves animations as they are with animations: 'on', and on iOS", async () => {
        const farm = fakeFarm(['android:mobile:e-1', 'ios:mobile:U-1']);
        const on = createProvider({ ...android, animations: 'on' }, farm.load);
        const lease = await on.acquire(request('android').req);
        const iosProvider = createProvider(ios, farm.load);
        const iosLease = await iosProvider.acquire(request('ios').req);
        assert.deepEqual(farm.calls.settings, []);
        await on.release(lease, releaseContext);
        await iosProvider.release(iosLease, releaseContext);
    });

    it('swaps a device whose animations cannot be turned off, and fails closed when the next one cannot either', async () => {
        const farm = fakeFarm(['android:mobile:e-1', 'android:mobile:e-2'], [], ['settings put failed', 'settings put failed again']);
        await assert.rejects(createProvider(android, farm.load).acquire(request('android').req), { message: 'settings put failed again (e-2)' });
        assert.deepEqual([farm.calls.allocate.length, farm.calls.release.length, farm.calls.settings.length], [2, 2, 2]);
    });

    it('refuses a target of the other platform', async () => {
        const provider = createProvider(android, fakeFarm([]).load);
        await assert.rejects(provider.acquire(request('ios').req), { message: 'simlockDevices leases android devices; the target asked for ios' });
    });

    it('swaps a device whose app install failed, once, after releasing it', async () => {
        const farm = fakeFarm(['android:mobile:emulator-1', 'android:mobile:emulator-2'], ['adb: INSTALL_FAILED_INSUFFICIENT_STORAGE']);
        const provider = createProvider(android, farm.load);
        const { req, logs } = request('android');
        const lease = await provider.acquire(req);
        assert.equal(lease.deviceId, 'emulator-2');
        assert.equal(farm.calls.allocate.length, 2);
        assert.equal(farm.calls.release.length, 1);
        assert.equal(farm.calls.release[0]!.deviceKey, 'android:mobile:emulator-1');
        assert.deepEqual(farm.calls.sessions.slice(0, 1), ['e2e-run-01234567-0']);
        assert.ok(farm.calls.sessions.includes('e2e-run-01234567-0-r1'));
        assert.ok(logs.includes('simlock: adb: INSTALL_FAILED_INSUFFICIENT_STORAGE (emulator-1); leasing another device'));
        await provider.release(lease, releaseContext);
    });

    it('fails after the one swap when the second device fails too, releasing both', async () => {
        const farm = fakeFarm(['android:mobile:e-1', 'android:mobile:e-2'], ['install failed', 'install failed again']);
        await assert.rejects(createProvider(android, farm.load).acquire(request('android').req), { message: 'install failed again (e-2)' });
        assert.equal(farm.calls.allocate.length, 2);
        assert.equal(farm.calls.release.length, 2);
    });

    it('never swaps when the farm itself is down', async () => {
        const farm = fakeFarm(['android:mobile:e-1', 'android:mobile:e-2'], ['Remote daemon is unavailable']);
        await assert.rejects(createProvider(android, farm.load).acquire(request('android').req), { message: 'Remote daemon is unavailable (e-1)' });
        assert.equal(farm.calls.allocate.length, 1);
        assert.equal(farm.calls.release.length, 1);
    });

    const UPLOAD_524 = 'Invalid upload response: error code: 524';

    it('sends an upload the tunnel cut off again, to the same device (budgie-at/budgie run 41799163541)', async () => {
        const farm = fakeFarm(['android:mobile:e-1', 'android:mobile:e-2'], [UPLOAD_524, UPLOAD_524]);
        const provider = createProvider(android, farm.load, 1);
        const { req, logs } = request('android');
        const lease = await provider.acquire(req);
        assert.equal(lease.deviceId, 'e-1');
        assert.equal(farm.calls.install.length, 3);
        assert.equal(farm.calls.allocate.length, 1, 'no swap: the device was fine');
        assert.equal(logs.filter(line => line === `simlock: the tunnel cut off the upload to e-1 (Error: ${UPLOAD_524}); sending it again`).length, 2);
        await provider.release(lease, releaseContext);
    });

    it('gives the transfer slot back while an upload waits to be sent again', async () => {
        const farm = fakeFarm(['android:mobile:e-1'], [UPLOAD_524]);
        const url = `https://farm-${Date.now()}-backoff.test`;
        const provider = createProvider({ ...android, url, installConcurrency: 1 }, farm.load, 300);
        const acquiring = provider.acquire(request('android').req);
        while (farm.calls.install.length === 0) {
            await new Promise(resolve => setTimeout(resolve, 5));
        }
        await transfer(url, async () => assert.equal(farm.calls.install.length, 1, 'another transfer runs during the backoff'));
        await provider.release(await acquiring, releaseContext);
        assert.equal(farm.calls.install.length, 2);
    });

    it('fails with no swap when every upload is cut off: the tunnel is down, not the device', async () => {
        const farm = fakeFarm(['android:mobile:e-1', 'android:mobile:e-2'], [UPLOAD_524, UPLOAD_524, UPLOAD_524]);
        await assert.rejects(createProvider(android, farm.load, 1).acquire(request('android').req), { message: `${UPLOAD_524} (e-1)` });
        assert.equal(farm.calls.install.length, 3);
        assert.equal(farm.calls.allocate.length, 1);
        assert.equal(farm.calls.release.length, 1);
    });

    it('never sends an upload again once the run is interrupted', async () => {
        const farm = fakeFarm(['android:mobile:e-1'], [UPLOAD_524]);
        const abort = new AbortController();
        const acquiring = createProvider(android, farm.load, 50).acquire(request('android', { signal: abort.signal }).req);
        while (farm.calls.install.length === 0) {
            await new Promise(resolve => setTimeout(resolve, 5));
        }
        abort.abort(new Error('interrupted'));
        await assert.rejects(acquiring, { message: 'interrupted' });
        assert.equal(farm.calls.install.length, 1);
        assert.equal(farm.calls.release.length, 1);
    });

    it('never sends an install again on any other error', async () => {
        const farm = fakeFarm(['android:mobile:e-1', 'android:mobile:e-2'], ['Invalid daemon response']);
        const lease = await createProvider(android, farm.load, 1).acquire(request('android').req);
        assert.equal(lease.deviceId, 'e-2');
        assert.equal(farm.calls.install.length, 2, 'one on each device');
    });

    it('a grant that names no device is released at once, without a swap', async () => {
        const farm = fakeFarm([undefined]);
        await assert.rejects(createProvider(android, farm.load).acquire(request('android').req), { message: /^simlock lease [0-9a-f]{32} names no device \(deviceKey undefined\)$/ });
        assert.equal(farm.calls.allocate.length, 1);
        assert.equal(farm.calls.release.length, 1);
        assert.equal(farm.calls.install.length, 0);
    });

    it('releases a granted lease that cannot be recorded', async () => {
        const farm = fakeFarm(['android:mobile:e-1']);
        await assert.rejects(createProvider(android, farm.load).acquire(request('android', { projectRoot: '/dev/null' }).req), { code: 'ENOTDIR' });
        assert.equal(farm.calls.release.length, 1);
    });

    it('a failed release still closes the relay, and reports the failure', async () => {
        const farm = fakeFarm(['android:mobile:e-1']);
        const provider = createProvider(android, farm.load);
        const lease = await provider.acquire(request('android').req);
        farm.failRelease(new Error('LEASE_NOT_FOUND'));
        await assert.rejects(provider.release(lease, releaseContext), { message: 'LEASE_NOT_FOUND' });
        assert.equal(await relayAnswers(lease), false);
        await provider.release(lease, releaseContext);
        assert.equal(farm.calls.release.length, 1, 'a lease is released once');
    });

    it('renews each lease every third of its TTL, and says so once heartbeats keep failing', async () => {
        mock.timers.enable({ apis: ['setInterval'] });
        const farm = fakeFarm(['android:mobile:e-1']);
        const provider = createProvider({ ...android, ttlMs: 6_000 }, farm.load);
        const { req, logs } = request('android');
        const lease = await provider.acquire(req);
        mock.timers.tick(2_000);
        await new Promise(setImmediate);
        assert.equal(farm.calls.heartbeat.length, 1);
        assert.equal(farm.calls.heartbeat[0]!.ttlMs, 6_000);
        assert.equal(farm.calls.heartbeat[0]!.leaseId, lease.id);
        farm.failHeartbeat(new Error('LEASE_EXPIRED'));
        mock.timers.tick(2_000);
        await new Promise(setImmediate);
        mock.timers.tick(2_000);
        await new Promise(setImmediate);
        assert.ok(logs.includes('simlock heartbeat failed: Error: LEASE_EXPIRED'));
        assert.ok(logs.some(line => line.startsWith(`simlock lease ${lease.id} missed 2 heartbeats`)));
        await provider.release(lease, releaseContext);
        mock.timers.tick(6_000);
        await new Promise(setImmediate);
        assert.equal(farm.calls.heartbeat.length, 3, 'a released lease is no longer renewed');
    });
});

describe('leaseFirst', () => {
    type Handle = Parameters<typeof leaseFirst>[0];
    type Info = Parameters<NonNullable<Handle['prepare']>>[0];

    /** An engine that leases like @e2e-dev/mobile: one acquire per slot, all at once, and any rejection fails the run. */
    function engine(provider: ReturnType<typeof createProvider>, slotsSeen: number[], leases: DeviceLease[]): Handle {
        return {
            name: 'mobile',
            prepare: async (info: Info) => {
                const { runId, targetName, projectRoot, signal, log } = info;
                slotsSeen.push(info.slots);
                leases.push(...(await Promise.all(Array.from({ length: info.slots }, (_, slot) => provider.acquire({ ...request('android').req, runId, targetName, projectRoot, signal, log, slot })))));
                return { workers: leases.length };
            }
        } as unknown as Handle;
    }

    const info = (slots: number, overrides: Partial<Info> = {}) => {
        const { req, logs } = request('android');
        return { info: { runId: req.runId, targetName: 'android', projectRoot: req.projectRoot, slots, env: {}, signal: req.signal, headed: false, log: req.log, ...overrides } as Info, logs };
    };

    it('starts the run with the devices the farm granted, each leased once, and says so', async () => {
        const farm = fakeFarm(['android:mobile:e-1', 'android:mobile:e-2']);
        const provider = createProvider({ ...android, restMs: 30 }, farm.load);
        const slots: number[] = [];
        const leases: DeviceLease[] = [];
        const { info: asked, logs } = info(4);
        assert.deepEqual(await leaseFirst(engine(provider, slots, leases), provider).prepare!(asked), { workers: 2 });
        assert.deepEqual(slots, [2]);
        assert.deepEqual(leases.map(lease => lease.deviceId).sort(), ['e-1', 'e-2']);
        assert.equal(farm.calls.allocate.length, 4, 'the engine leases nothing a second time');
        assert.equal(farm.calls.install.length, 2);
        assert.ok(logs.includes('simlock: leased 2 of 4 android devices; starting with those'));
        const granted = new Set(leases.map(lease => lease.id));
        assert.equal(farm.calls.release.length, 2);
        assert.ok(farm.calls.release.every(({ leaseId }) => !granted.has(String(leaseId))), 'only the cancelled requests were given back');
        for (const lease of leases) {
            await provider.release(lease, releaseContext);
        }
    });

    it('takes any positive time, also one Node timers refuse or fire at once', async () => {
        for (const ms of [4.35 * 60_000, Number.MAX_SAFE_INTEGER]) {
            const farm = fakeFarm(['android:mobile:e-1', 'android:mobile:e-2']);
            const provider = createProvider({ ...android, queueMs: ms, restMs: ms }, farm.load);
            assert.equal(await provider.withDevices(info(2).info, async slots => slots), 2);
        }
    });

    it('says why a slot got no device when the run starts without it', async () => {
        const farm = fakeFarm(['android:mobile:e-1', undefined]);
        const provider = createProvider(android, farm.load);
        const { info: asked, logs } = info(2);
        assert.equal(await provider.withDevices(asked, async slots => slots), 1);
        assert.ok(logs.some(line => /^simlock: no device for slot 1: .*names no device/.test(line)), logs.join('\n'));
    });

    it('gives back the devices an engine that failed before leasing left over', async () => {
        const farm = fakeFarm(['android:mobile:e-1']);
        const provider = createProvider(android, farm.load);
        const broken = { name: 'mobile', prepare: async () => Promise.reject(new Error('broken engine')) } as unknown as Handle;
        await assert.rejects(leaseFirst(broken, provider).prepare!(info(1).info) as Promise<unknown>, { message: 'broken engine' });
        assert.deepEqual(farm.calls.release.map(({ deviceKey }) => deviceKey), ['android:mobile:e-1']);
    });

    it('gives back every device when the run is interrupted while it waits for the rest', async () => {
        const farm = fakeFarm(['android:mobile:e-1']);
        const provider = createProvider(android, farm.load);
        const abort = new AbortController();
        const slots: number[] = [];
        const preparing = leaseFirst(engine(provider, slots, []), provider).prepare!(info(2, { signal: abort.signal }).info) as Promise<unknown>;
        setTimeout(() => abort.abort(new Error('interrupted')), 30);
        await assert.rejects(preparing, { message: 'interrupted' });
        assert.deepEqual(slots, [], 'the engine never starts');
        assert.ok(farm.calls.release.some(({ deviceKey }) => deviceKey === 'android:mobile:e-1'));
    });

    it('is still an engine to the runner', () => {
        const provider = createProvider(android, fakeFarm([]).load);
        const handle = mobile({ platform: 'android', device: provider });
        assert.ok(isEngineHandle(leaseFirst(handle, provider)));
    });

    it('leases nothing for a target nothing runs on, and keeps the rest of the engine', async () => {
        const farm = fakeFarm([]);
        const provider = createProvider(android, farm.load);
        const slots: number[] = [];
        const wrapped = leaseFirst(engine(provider, slots, []), provider);
        assert.equal(wrapped.name, 'mobile');
        await wrapped.prepare!(info(0).info);
        assert.deepEqual([slots, farm.calls.allocate.length], [[0], 0]);
    });
});
