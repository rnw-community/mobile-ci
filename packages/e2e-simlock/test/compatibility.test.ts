import assert from 'node:assert/strict';
import { mkdirSync, mkdtempSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { after, describe, it } from 'node:test';

import { assertFarmCompatible, farmEnds, incompatibility, installedClients, isAtLeast, runClients } from '../src/compatibility.ts';

const URL_ = 'https://farm.test';
const health = (body: unknown, status = 200): typeof fetch => (async () => new Response(JSON.stringify(body), { status })) as typeof fetch;

describe('isAtLeast', () => {
    it('compares major.minor.patch numerically and ranks a prerelease below its release', () => {
        assert.equal(isAtLeast('0.21.43', '0.21.40'), true);
        assert.equal(isAtLeast('0.21.40', '0.21.40'), true);
        assert.equal(isAtLeast('0.21.39', '0.21.40'), false);
        assert.equal(isAtLeast('0.21.100', '0.21.40'), true);
        assert.equal(isAtLeast('0.22.0', '0.21.40'), true);
        assert.equal(isAtLeast('0.21.40-nightly.1', '0.21.40'), false);
        assert.equal(isAtLeast('unknown', '0.21.40'), false);
    });
});

describe('farmEnds', () => {
    it('reads the proxy and the daemon behind it from /v1/agent-device/health, with the bearer token', async () => {
        let seen: { url: string; auth: string | null } | undefined;
        const fetchImpl = (async (input: string, init: RequestInit) => {
            seen = { url: input, auth: new Headers(init.headers).get('authorization') };
            return new Response(JSON.stringify({ ok: true, service: 'simlock', rpcProtocolVersion: 3, upstream: { service: 'agent-device-daemon', version: '0.21.43', rpcProtocolVersion: 3 } }));
        }) as unknown as typeof fetch;
        assert.deepEqual(await farmEnds(`${URL_}/`, 'tok', fetchImpl), [
            { protocol: 3, service: 'simlock' },
            { protocol: 3, service: 'agent-device-daemon', version: '0.21.43' }
        ]);
        assert.deepEqual(seen, { url: `${URL_}/v1/agent-device/health`, auth: 'Bearer tok' });
    });

    it('is undefined when the farm refuses, is down, or names no protocol', async () => {
        assert.equal(await farmEnds(URL_, 't', health({ error: 'no' }, 401)), undefined);
        assert.equal(await farmEnds(URL_, 't', (async () => Promise.reject(new Error('fetch failed'))) as typeof fetch), undefined);
        assert.equal(await farmEnds(URL_, 't', health({ ok: true })), undefined);
    });

    it('fails when the farm answers 200 with a body that is not JSON, rather than skip the check', async () => {
        const garbled = (async () => new Response('<html>gateway</html>', { status: 200 })) as typeof fetch;
        await assert.rejects(farmEnds(URL_, 't', garbled), /simlock: the farm's agent-device health answered 200 with a body that is not JSON/);
    });
});

describe('installedClients', () => {
    const root = mkdtempSync(join(tmpdir(), 'e2e-simlock-compat-'));
    after(() => rmSync(root, { recursive: true, force: true }));
    const pkg = (dir: string, name: string, version = '1.0.0'): string => {
        mkdirSync(join(dir, 'src'), { recursive: true });
        writeFileSync(join(dir, 'package.json'), JSON.stringify({ name, version }));
        return join(dir, 'src');
    };

    it('finds the copy each package resolves: a nested one under @e2e-dev/mobile, the hoisted one for this package', () => {
        const project = join(root, 'npm');
        const modules = join(project, 'node_modules');
        pkg(join(modules, 'agent-device'), 'agent-device', '0.21.43');
        const simlock = pkg(join(modules, '@mobile-ci', 'e2e-simlock'), '@mobile-ci/e2e-simlock');
        const mobile = pkg(join(modules, '@e2e-dev', 'mobile'), '@e2e-dev/mobile');
        pkg(join(modules, '@e2e-dev', 'mobile', 'node_modules', 'agent-device'), 'agent-device', '0.21.35');
        assert.deepEqual(
            installedClients({ '@mobile-ci/e2e-simlock': simlock, '@e2e-dev/mobile': mobile }).map(({ user, version }) => ({ user, version })),
            [
                { user: '@mobile-ci/e2e-simlock', version: '0.21.43' },
                { user: '@e2e-dev/mobile', version: '0.21.35' }
            ]
        );
    });

    it('follows a pnpm symlink to the store, where a package sees its dependencies as siblings', () => {
        const store = join(root, 'pnpm', 'node_modules', '.pnpm', '@e2e-dev+mobile@0.12.5', 'node_modules');
        pkg(join(store, '@e2e-dev', 'mobile'), '@e2e-dev/mobile');
        pkg(join(store, 'agent-device'), 'agent-device', '0.21.35');
        const linked = join(root, 'pnpm', 'node_modules', '@e2e-dev');
        mkdirSync(linked, { recursive: true });
        symlinkSync(join(store, '@e2e-dev', 'mobile'), join(linked, 'mobile'));
        const [copy] = installedClients({ '@e2e-dev/mobile': join(linked, 'mobile', 'src') });
        assert.equal(copy?.version, '0.21.35');
    });

    it('reads an unreadable agent-device version as unknown, which no farm accepts, instead of throwing', () => {
        const project = join(root, 'corrupt');
        mkdirSync(join(project, 'node_modules', 'agent-device'), { recursive: true });
        writeFileSync(join(project, 'node_modules', 'agent-device', 'package.json'), '{ not json');
        const [copy] = installedClients({ '@e2e-dev/mobile': pkg(join(project, 'node_modules', '@e2e-dev', 'mobile'), '@e2e-dev/mobile') });
        assert.equal(copy?.version, 'unknown');
        assert.equal(isAtLeast('unknown', '0.21.40'), false);
    });

    it('skips a package the project does not have', () => {
        assert.deepEqual(installedClients({ '@e2e-dev/mobile': undefined }), []);
    });
});

describe('runClients', () => {
    const root = mkdtempSync(join(tmpdir(), 'e2e-simlock-run-'));
    after(() => rmSync(root, { recursive: true, force: true }));

    it("reads the engine's copy on disk, not the version @e2e-dev/mobile declares, which an override replaces", () => {
        // suuudokuuu run 46240736206: @e2e-dev/mobile declares agent-device 0.21.35, and an override installed only 0.21.43.
        const modules = join(root, 'node_modules');
        mkdirSync(join(modules, 'agent-device'), { recursive: true });
        writeFileSync(join(modules, 'agent-device', 'package.json'), JSON.stringify({ name: 'agent-device', version: '0.21.43' }));
        mkdirSync(join(modules, '@e2e-dev', 'mobile'), { recursive: true });
        writeFileSync(join(modules, '@e2e-dev', 'mobile', 'package.json'), JSON.stringify({ name: '@e2e-dev/mobile', dependencies: { 'agent-device': '0.21.35' } }));
        const here = join(modules, '@mobile-ci', 'e2e-simlock', 'src');
        mkdirSync(here, { recursive: true });
        writeFileSync(join(modules, '@mobile-ci', 'e2e-simlock', 'package.json'), JSON.stringify({ name: '@mobile-ci/e2e-simlock' }));
        assert.deepEqual(
            runClients(here).map(({ user, version }) => ({ user, version })),
            [
                { user: '@mobile-ci/e2e-simlock', version: '0.21.43' },
                { user: '@e2e-dev/mobile', version: '0.21.43' }
            ]
        );
    });
});

describe('incompatibility', () => {
    const farm = [{ protocol: 3, service: 'agent-device-daemon', version: '0.21.43' }];

    it('names every copy older than the farm accepts, the version to pin and how to force it', () => {
        const reason = incompatibility(URL_, farm, [
            { user: '@mobile-ci/e2e-simlock', version: '0.21.43', path: '/a' },
            { user: '@e2e-dev/mobile', version: '0.21.35', path: '/b' }
        ]);
        assert.match(reason ?? '', /speaks agent-device RPC protocol 3 \(agent-device 0\.21\.43\), which refuses agent-device clients older than 0\.21\.40/);
        assert.match(reason ?? '', /@e2e-dev\/mobile loads agent-device 0\.21\.35 \(\/b\)/);
        assert.doesNotMatch(reason ?? '', /e2e-simlock loads/);
        assert.match(reason ?? '', /Pin agent-device to 0\.21\.43/);
        assert.match(reason ?? '', /overrides/);
    });

    it("names the farm's newest agent-device as the pin: the daemon behind an older gateway proxy", () => {
        const reason = incompatibility(
            URL_,
            [
                { protocol: 3, service: 'agent-device-proxy', version: '0.21.41' },
                { protocol: 3, service: 'agent-device-daemon', version: '0.21.43' }
            ],
            [{ user: '@e2e-dev/mobile', version: '0.21.35' }]
        );
        assert.match(reason ?? '', /\(agent-device 0\.21\.43\)/);
        assert.match(reason ?? '', /Pin agent-device to 0\.21\.43/);
    });

    it('passes clients the farm accepts, and a protocol the table does not know', () => {
        assert.equal(incompatibility(URL_, farm, [{ user: '@e2e-dev/mobile', version: '0.21.40', path: '/b' }]), undefined);
        assert.equal(incompatibility(URL_, [{ protocol: 4 }], [{ user: '@e2e-dev/mobile', version: '0.21.35', path: '/b' }]), undefined);
    });
});

describe('assertFarmCompatible', () => {
    it('rejects before any lease when a copy is too old for the farm', async () => {
        await assert.rejects(
            assertFarmCompatible(URL_, 't', () => [{ user: '@e2e-dev/mobile', version: '0.21.36', path: '/b' }], health({ rpcProtocolVersion: 3, version: '0.21.43' })),
            /refuses agent-device clients older than 0\.21\.40/
        );
    });

    it('says what it checked when the farm accepts every copy', async () => {
        assert.equal(
            await assertFarmCompatible(URL_, 't', () => [{ user: '@e2e-dev/mobile', version: '0.21.43' }], health({ service: 'simlock', rpcProtocolVersion: 3, upstream: { service: 'agent-device-daemon', version: '0.21.43', rpcProtocolVersion: 3 } })),
            'simlock: farm speaks simlock protocol 3, agent-device-daemon 0.21.43 protocol 3; agent-device 0.21.43 (@e2e-dev/mobile) accepted'
        );
    });

    it('says it checked nothing when no agent-device copy was found, never that one was accepted', async () => {
        assert.match(await assertFarmCompatible(URL_, 't', () => [], health({ rpcProtocolVersion: 3 })), /no agent-device copy found on disk/);
    });

    it('leaves a farm it cannot read to the lease request, without looking at the clients, and says so', async () => {
        assert.match(await assertFarmCompatible(URL_, 't', () => assert.fail('clients read for an unreadable farm'), health({}, 503)), /versions not checked/);
    });
});
