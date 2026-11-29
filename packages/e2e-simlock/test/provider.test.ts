import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createServer } from 'node:http';
import { afterEach, beforeEach, describe, it, mock } from 'node:test';

import { createProvider, simlockDevices, type SimlockOptions } from '../src/provider.ts';
import { transfer } from '../src/transfers.ts';

import type { DeviceLease, DeviceRequest } from '@e2e-dev/mobile';
import type { AddressInfo } from 'node:net';

type Params = Record<string, unknown>;

/** A fake agent-device client: each allocate grants the next device key, and installs fail as scripted. */
function fakeFarm(deviceKeys: (string | undefined)[], installErrors: (string | undefined)[] = [], settingsErrors: (string | undefined)[] = []) {
    const calls = { allocate: [] as Params[], install: [] as Params[], settings: [] as Params[], release: [] as Params[], heartbeat: [] as Params[], sessions: [] as string[], allocateUrls: [] as string[], otherUrls: [] as string[] };
    let releaseError: Error | undefined;
    let heartbeatError: Error | undefined;
    const factory = (config: Params) => {
        calls.sessions.push(String(config.session));
        const url = String(config.daemonBaseUrl);
        return {
            leases: {
                allocate: async (params: Params) => {
                    calls.allocate.push(params);
                    calls.allocateUrls.push(url);
                    const deviceKey = deviceKeys.shift();
                    return { leaseId: params.leaseId, clientId: params.clientId, ...(deviceKey === undefined ? {} : { deviceKey }) };
                },
                heartbeat: async (params: Params) => {
                    calls.heartbeat.push(params);
                    calls.otherUrls.push(url);
                    if (heartbeatError) throw heartbeatError;
                },
                release: async (params: Params) => {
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
    // The farm reports no free count: every slot asks at once. The relay check above uses Node's own fetch.
    globalThis.fetch = (async (input: string | URL | Request, init?: RequestInit) =>
        /^https:\/\/farm[-.]/.test(String(input)) ? new Response('', { status: 503 }) : realFetch(input, init)) as typeof fetch;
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
        const checks: string[] = [];
        const provider = createProvider(android, farm.load, undefined, async engineVersion => {
            checks.push(engineVersion);
            throw new Error('simlockDevices: the farm at https://farm.test speaks agent-device RPC protocol 3');
        });
        for (const slot of [0, 1]) {
            await assert.rejects(provider.acquire(request('android', { slot }).req), /RPC protocol 3/);
        }
        assert.deepEqual(checks, ['0.21.36']);
        assert.equal(farm.calls.allocate.length, 0);
    });

    it('leases an Android emulator from the android-instance backend and installs the APK on its serial', async () => {
        const farm = fakeFarm(['android:mobile:emulator-5586']);
        const provider = createProvider(android, farm.load);
        const { req, logs } = request('android');
        const lease = await provider.acquire(req);

        const allocate = farm.calls.allocate[0]!;
        assert.match(String(allocate.leaseId), /^[0-9a-f]{32}$/);
        assert.deepEqual({ ...allocate, leaseId: 'L', clientId: 'C' }, {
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
            imageTag: 'aosp_atd'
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

    it("queues on the farm's free count for its own platform, and fails closed at the queue deadline", async () => {
        const asked: string[] = [];
        globalThis.fetch = (async (input: string | URL | Request) => {
            asked.push(String(input));
            await new Promise(resolve => setTimeout(resolve, 5));
            return new Response(JSON.stringify({ capacity: { ios: { limit: 9, used: 0 }, android: { limit: 2, used: 2, warm: 0 } } }));
        }) as typeof fetch;
        const farm = fakeFarm(['android:mobile:e-1']);
        await assert.rejects(createProvider({ ...android, queueMs: 1 }, farm.load).acquire(request('android').req), {
            message: 'simlock: no free android device on the farm within the 0 min queue'
        });
        assert.deepEqual(asked, ['https://farm.test/v1/status']);
        assert.equal(farm.calls.allocate.length, 0);
    });

    it('sends only the allocate through the relay, which carries deviceMode; renewals and releases go to the farm', async () => {
        const farm = fakeFarm(['ios:mobile:A1B2']);
        const provider = createProvider({ ...ios, deviceMode: 'full' }, farm.load);
        const lease = await provider.acquire(request('ios').req);
        assert.deepEqual(farm.calls.allocateUrls, [lease.daemon!.baseUrl]);
        assert.ok(!('deviceMode' in farm.calls.allocate[0]!), 'the client call itself never names it: the relay puts it on the wire');
        await provider.release(lease, releaseContext);
        assert.deepEqual(farm.calls.otherUrls, ['https://farm.test/v1/agent-device']);
    });

    it("an iOS target with iosScreenshotBackend: 'runner' gets runner screenshots through its lease's relay", async () => {
        const bodies: string[] = [];
        const gateway = createServer(async (req, res) => {
            const chunks: Buffer[] = [];
            for await (const chunk of req) chunks.push(chunk as Buffer);
            bodies.push(Buffer.concat(chunks).toString('utf8'));
            res.writeHead(req.url === '/v1/status' ? 503 : 200, { connection: 'close' }).end('{}');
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

    it('closes the relay once every acquire has failed, so nothing keeps the run alive', async () => {
        const farm = fakeFarm([undefined]);
        const provider = createProvider(android, farm.load);
        await assert.rejects(provider.acquire(request('android').req));
        const relayUrl = farm.calls.allocateUrls[0]!;
        assert.match(relayUrl, /^http:\/\/127\.0\.0\.1:\d+$/);
        await assert.rejects(realFetch(`${relayUrl}/rpc`, { method: 'POST', body: '{}' }));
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
        const provider = createProvider({ ...android, ttlMs: 60_000 }, farm.load);
        const { req, logs } = request('android');
        const lease = await provider.acquire(req);
        mock.timers.tick(20_000);
        await new Promise(setImmediate);
        assert.equal(farm.calls.heartbeat.length, 1);
        assert.equal(farm.calls.heartbeat[0]!.ttlMs, 60_000);
        assert.equal(farm.calls.heartbeat[0]!.leaseId, lease.id);
        farm.failHeartbeat(new Error('LEASE_EXPIRED'));
        mock.timers.tick(20_000);
        await new Promise(setImmediate);
        mock.timers.tick(20_000);
        await new Promise(setImmediate);
        assert.ok(logs.includes('simlock heartbeat failed: Error: LEASE_EXPIRED'));
        assert.ok(logs.some(line => line.startsWith(`simlock lease ${lease.id} missed 2 heartbeats`)));
        await provider.release(lease, releaseContext);
        mock.timers.tick(60_000);
        await new Promise(setImmediate);
        assert.equal(farm.calls.heartbeat.length, 3, 'a released lease is no longer renewed');
    });
});
