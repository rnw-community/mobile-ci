import assert from 'node:assert/strict';
import { existsSync } from 'node:fs';
import { createServer, type IncomingMessage, type ServerResponse } from 'node:http';
import { fileURLToPath } from 'node:url';
import { afterEach, beforeEach, describe, it } from 'node:test';

import { randomBytes } from 'node:crypto';

import { bindingsVariable, encodeBindings } from '../node_modules/@e2e-dev/mobile/dist/bindings.js';
import { drop, E2E_DROP_APP, exec, leaseIdForUdid, mustExec, simlockApiFromEnv } from '../src/exec.ts';
import { configureTransfers, transfer } from '../src/transfers.ts';

import type { AddressInfo } from 'node:net';

const api = { url: 'https://farm.test/', token: 'tok' };
const sse = (...events: [string, unknown][]) => events.map(([event, data]) => `event: ${event}\ndata: ${JSON.stringify(data)}\n`).join('\n');

let realFetch: typeof fetch;
let answers: (() => Response)[];
let requests: { url: string; init: RequestInit }[];
beforeEach(() => {
    realFetch = globalThis.fetch;
    answers = [];
    requests = [];
    globalThis.fetch = (async (input: string | URL | Request, init: RequestInit = {}) => {
        requests.push({ url: String(input), init });
        const next = answers.shift();
        assert.ok(next, `unexpected request to ${String(input)}`);
        return next();
    }) as typeof fetch;
});
afterEach(() => {
    globalThis.fetch = realFetch;
});

describe('simlockApiFromEnv', () => {
    it('reads SIMLOCK_URL and SIMLOCK_TOKEN, and fails closed without them', () => {
        assert.deepEqual(simlockApiFromEnv({ SIMLOCK_URL: 'https://farm.test', SIMLOCK_TOKEN: 't' }), { url: 'https://farm.test', token: 't' });
        assert.throws(() => simlockApiFromEnv({ SIMLOCK_URL: 'https://farm.test' }), { message: 'SIMLOCK_URL and SIMLOCK_TOKEN are required' });
    });
});

describe('exec', () => {
    it("runs simctl on the lease's simulator and collects its output and exit status", async () => {
        answers.push(() => new Response(sse(['output', { stream: 'stdout', chunk: 'a' }], ['output', { stream: 'stderr', chunk: 'warn' }], ['output', { stream: 'stdout', chunk: 'b' }], ['exit', { exitCode: 3 }])));
        assert.deepEqual(await exec(api, 'L1', ['listapps'], 'payload', 'simctl'), { exitCode: 3, stdout: 'ab', stderr: 'warn' });
        assert.equal(requests[0]!.url, 'https://farm.test/v1/leases/L1/exec');
        assert.deepEqual(JSON.parse(String(requests[0]!.init.body)), { tool: 'simctl', args: ['listapps'], stdin: 'payload' });
        assert.equal(new Headers(requests[0]!.init.headers).get('authorization'), 'Bearer tok');
    });

    it('fails closed on a stream cut off before its exit status, and on an error event', async () => {
        answers.push(() => new Response(sse(['output', { stream: 'stdout', chunk: 'partial' }])));
        await assert.rejects(exec(api, 'L1', ['spawn', 'x'], undefined, 'simctl'), { message: 'simlock exec spawn x ended without an exit status (stream cut off)' });
        answers.push(() => new Response(sse(['error', { code: 'LEASE_EXPIRED', message: 'gone' }])));
        await assert.rejects(exec(api, 'L1', ['spawn', 'x'], undefined, 'simctl'), { message: 'simlock exec spawn x failed: LEASE_EXPIRED gone' });
    });

    it('retries only a worker that dropped its uplink, and reports any other HTTP failure', async () => {
        answers.push(() => new Response('{"code":"WORKER_UNREACHABLE"}', { status: 503 }));
        answers.push(() => new Response(sse(['exit', { exitCode: 0 }])));
        assert.equal((await exec(api, 'L1', ['getenv'], undefined, 'simctl')).exitCode, 0);
        answers.push(() => new Response('nope', { status: 403 }));
        await assert.rejects(exec(api, 'L1', ['getenv'], undefined, 'simctl'), { message: 'simlock POST /v1/leases/L1/exec answered 403: nope' });
    });

    it('asks again when a tunnel cut drops the platform lookup before or during its answer', async () => {
        answers.push(() => {
            throw new TypeError('fetch failed');
        });
        answers.push(() => {
            const body = new ReadableStream({ start: controller => controller.error(new TypeError('terminated')) });
            return new Response(body);
        });
        answers.push(() => new Response(JSON.stringify({ lease: { platform: 'android' } })));
        answers.push(() => new Response(sse(['exit', { exitCode: 0 }])));
        assert.equal((await exec(api, 'L-cut', ['shell', 'true'])).exitCode, 0);
        assert.deepEqual(requests.map(({ url }) => url), [...Array(3).fill('https://farm.test/v1/leases/L-cut'), 'https://farm.test/v1/leases/L-cut/exec']);
    });

    it("pipes a stdin over simlock's inline cap from a lease file, deleted afterwards", async () => {
        configureTransfers(api.url, 4);
        const payload = 'x'.repeat(8_388_609);
        answers.push(() => new Response('{"name":"f","size":8388609}', { status: 201 }));
        answers.push(() => new Response(sse(['exit', { exitCode: 0 }])));
        answers.push(() => new Response(null, { status: 204 }));
        assert.equal((await exec(api, 'L1', ['spawn', 'drop'], payload, 'simctl')).exitCode, 0);
        const [upload, run, remove] = requests;
        const name = upload!.url.split('/').pop()!;
        assert.match(name, /^stdin-[0-9a-f-]{36}$/);
        assert.equal(upload!.init.method, 'PUT');
        assert.equal(upload!.init.body, payload);
        assert.equal(new Headers(upload!.init.headers).get('content-type'), 'application/octet-stream');
        assert.deepEqual(JSON.parse(String(run!.init.body)), { tool: 'simctl', args: ['spawn', 'drop'], stdinFile: name });
        assert.deepEqual([remove!.init.method, remove!.url], ['DELETE', upload!.url]);
    });

    it('runs adb when asked, and keeps the stdin payload', async () => {
        answers.push(() => new Response(sse(['exit', { exitCode: 0 }])));
        await exec(api, 'L-adb', ['shell', 'cat'], 'payload', 'adb');
        assert.deepEqual(JSON.parse(String(requests[0]!.init.body)), { tool: 'adb', args: ['shell', 'cat'], stdin: 'payload' });
        assert.equal(requests.length, 1, 'a named tool asks the lease nothing');
    });

    it('defaults to the tool of the lease platform, asking the farm once per lease', async () => {
        for (const [leaseId, platform, tool] of [['L-android', 'android', 'adb'], ['L-ios', 'ios', 'simctl']] as const) {
            requests.length = 0;
            answers.push(() => new Response(JSON.stringify({ lease: { id: leaseId, platform, device: 'x', address: 'y' } })));
            answers.push(() => new Response(sse(['exit', { exitCode: 0 }])));
            answers.push(() => new Response(sse(['exit', { exitCode: 0 }])));
            await exec(api, leaseId, ['one']);
            await exec(api, leaseId, ['two']);
            assert.deepEqual(requests.map(({ url }) => url), [`https://farm.test/v1/leases/${leaseId}`, `https://farm.test/v1/leases/${leaseId}/exec`, `https://farm.test/v1/leases/${leaseId}/exec`]);
            assert.equal(JSON.parse(String(requests[2]!.init.body)).tool, tool);
        }
    });

    it('fails closed on a lease of no known platform, and asks again after a failed lookup', async () => {
        answers.push(() => new Response(JSON.stringify({ lease: { id: 'L-odd', platform: 'tvos' } })));
        await assert.rejects(exec(api, 'L-odd', ['one']), { message: "simlock lease L-odd is on platform 'tvos': exec needs a tool, 'simctl' or 'adb'" });
        answers.push(() => new Response(JSON.stringify({ lease: { id: 'L-odd', platform: 'android' } })));
        answers.push(() => new Response(sse(['exit', { exitCode: 0 }])));
        assert.equal((await exec(api, 'L-odd', ['one'])).exitCode, 0);
    });

    it('refuses a tool it does not know, before any request', async () => {
        await assert.rejects(exec(api, 'L1', ['x'], undefined, 'xcrun' as 'adb'), { message: "exec: tool must be 'simctl' or 'adb'; got 'xcrun'" });
        assert.equal(requests.length, 0);
    });

    it('mustExec names the tool that failed', async () => {
        answers.push(() => new Response(sse(['output', { stream: 'stderr', chunk: 'no device' }], ['exit', { exitCode: 1 }])));
        await assert.rejects(mustExec(api, 'L-adb', ['shell', 'pm', 'clear', 'x'], undefined, 'adb'), { message: 'adb shell pm clear exited 1: no device' });
    });

    it('mustExec fails on a non-zero exit with the command and its stderr', async () => {
        answers.push(() => new Response(sse(['output', { stream: 'stderr', chunk: ' no such app \n' }], ['exit', { exitCode: 2 }])));
        await assert.rejects(mustExec(api, 'L1', ['get_app_container', 'x', 'app', 'extra'], undefined, 'simctl'), { message: 'simctl get_app_container x app exited 2: no such app' });
    });
});

type Reply = (request: IncomingMessage, response: ServerResponse) => void;

/** A stand-in gateway answering each request with the next reply (the last one repeats), and the requests it saw. */
async function gateway(replies: readonly Reply[]): Promise<{ url: string; requests: () => number; close: () => void }> {
    let seen = 0;
    const server = createServer((request, response) => {
        const reply = replies[Math.min(seen, replies.length - 1)]!;
        seen += 1;
        request.resume();
        request.on('end', () => reply(request, response));
    });
    await new Promise<void>(resolve => server.listen(0, '127.0.0.1', resolve));
    return { url: `http://127.0.0.1:${(server.address() as AddressInfo).port}`, requests: () => seen, close: () => server.close() };
}

const reset: Reply = request => request.socket.destroy();
const cutMidStream: Reply = (_request, response) => {
    response.writeHead(200, { 'content-type': 'text/event-stream' });
    response.write('event: output\n');
    setImmediate(() => response.socket?.destroy());
};
const exitZero: Reply = (_request, response) => {
    response.writeHead(200, { 'content-type': 'text/event-stream' });
    response.end(sse(['output', { stream: 'stdout', chunk: 'ok' }], ['exit', { exitCode: 0 }]));
};
const forbidden: Reply = (_request, response) => {
    response.writeHead(403);
    response.end('{"error":"FORBIDDEN"}');
};

describe('exec over a tunnel that drops connections', () => {
    // The real transport: the stand-in gateway, not the fetch stub.
    beforeEach(() => {
        globalThis.fetch = realFetch;
    });

    it('asks again when the connection is reset before the answer', async () => {
        const farm = await gateway([reset, exitZero]);
        try {
            assert.deepEqual(await exec({ url: farm.url, token: 't' }, 'lease', ['spawn', 'true'], undefined, 'simctl'), { exitCode: 0, stdout: 'ok', stderr: '' });
            assert.equal(farm.requests(), 2);
        } finally {
            farm.close();
        }
    });

    it('asks again when the answer is cut off mid-stream', async () => {
        const farm = await gateway([cutMidStream, exitZero]);
        try {
            assert.equal((await exec({ url: farm.url, token: 't' }, 'lease', ['spawn', 'true'], undefined, 'simctl')).exitCode, 0);
            assert.equal(farm.requests(), 2);
        } finally {
            farm.close();
        }
    });

    it('fails closed after exactly three attempts when the transport keeps failing', async () => {
        const farm = await gateway([reset]);
        try {
            await assert.rejects(exec({ url: farm.url, token: 't' }, 'lease', ['spawn', 'true'], undefined, 'simctl'), /fetch failed/);
            assert.equal(farm.requests(), 3);
        } finally {
            farm.close();
        }
    });

    it('never asks again after an error the gateway answered', async () => {
        const farm = await gateway([forbidden, exitZero]);
        try {
            await assert.rejects(exec({ url: farm.url, token: 't' }, 'lease', ['spawn', 'true'], undefined, 'simctl'), { message: 'simlock POST /v1/leases/lease/exec answered 403: {"error":"FORBIDDEN"}' });
            assert.equal(farm.requests(), 1);
        } finally {
            farm.close();
        }
    });
});

describe('drop', () => {
    beforeEach(() => {
        globalThis.fetch = realFetch;
    });

    /** Answers get_app_container with a path, every spawn with exit 0, and records each spawn's arrival time. */
    async function dropGateway() {
        const spawns: number[] = [];
        const server = createServer(async (request, response) => {
            const chunks: Buffer[] = [];
            for await (const chunk of request) chunks.push(chunk as Buffer);
            const args = (JSON.parse(Buffer.concat(chunks).toString('utf8')) as { args: string[] }).args;
            if (args[0] === 'spawn') spawns.push(Date.now());
            response.writeHead(200, { 'content-type': 'text/event-stream' });
            response.end(args[0] === 'get_app_container' ? sse(['output', { stream: 'stdout', chunk: '/drop' }], ['exit', { exitCode: 0 }]) : sse(['exit', { exitCode: 0 }]));
        });
        await new Promise<void>(resolve => server.listen(0, '127.0.0.1', resolve));
        const url = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
        return { api: { url, token: 't' }, spawns, close: () => server.close() };
    }

    it("sends a large payload only in a free transfer slot, shared with the farm's app uploads", async () => {
        const farm = await dropGateway();
        try {
            configureTransfers(farm.api.url, 1);
            let release!: () => void;
            const holding = transfer(farm.api.url, () => new Promise<void>(resolve => (release = resolve)));
            await new Promise(resolve => setTimeout(resolve, 20));
            const big = drop(farm.api, 'lease-big', ['write', '/tmp/f'], randomBytes(1_200_000));
            await new Promise(resolve => setTimeout(resolve, 400));
            assert.equal(farm.spawns.length, 0, 'the large drop waits while the only slot is held');
            const released = Date.now();
            release();
            await holding;
            assert.equal((await big).exitCode, 0);
            assert.ok(farm.spawns[0]! >= released);
        } finally {
            farm.close();
        }
    });

    it("sends a large adb payload only in a free transfer slot too", async () => {
        const farm = await dropGateway();
        try {
            configureTransfers(farm.api.url, 1);
            let release!: () => void;
            const holding = transfer(farm.api.url, () => new Promise<void>(resolve => (release = resolve)));
            await new Promise(resolve => setTimeout(resolve, 20));
            let finished = false;
            const big = exec(farm.api, 'lease-adb', ['spawn', 'seed'], 'x'.repeat(1_200_000), 'adb').then(result => ((finished = true), result));
            await new Promise(resolve => setTimeout(resolve, 400));
            assert.equal(finished, false, 'the large payload waits while the only slot is held');
            release();
            await holding;
            assert.equal((await big).exitCode, 0);
        } finally {
            farm.close();
        }
    });

    it('sends a small payload at once, without a slot', async () => {
        const farm = await dropGateway();
        try {
            configureTransfers(farm.api.url, 1);
            let release!: () => void;
            const holding = transfer(farm.api.url, () => new Promise<void>(resolve => (release = resolve)));
            assert.equal((await drop(farm.api, 'lease-small', ['write', '/tmp/f'], Buffer.from('small'))).exitCode, 0);
            release();
            await holding;
        } finally {
            farm.close();
        }
    });
});

describe('leaseIdForUdid', () => {
    const android = (id: string, address: string) => () => new Response(JSON.stringify({ lease: { id, address, udid: `avd-${id}` } }));
    const ios = (id: string, udid: string) => () => new Response(JSON.stringify({ lease: { id, udid } }));
    const list = (...ids: string[]) => () => new Response(JSON.stringify({ leases: ids.map(id => ({ id })) }));
    const pool = (...bindings: Parameters<typeof encodeBindings>[0]) => ({ [bindingsVariable('android')]: encodeBindings(bindings) });

    it("takes the worker slot's own lease from the run, when two farm workers gave it emulators of the same serial", async () => {
        const env = pool({ deviceId: 'emulator-5592', leaseId: 'L1' }, { deviceId: 'emulator-5592', leaseId: 'L2' }, { deviceId: 'emulator-5594', leaseId: 'L3' });
        assert.equal(await leaseIdForUdid(api, 'emulator-5592', 'e2e-android-0', env), 'L1');
        assert.equal(await leaseIdForUdid(api, 'emulator-5592', 'e2e-android-1', env), 'L2');
        assert.equal(await leaseIdForUdid(api, 'emulator-5594', undefined, env), 'L3');
        assert.equal(requests.length, 0);
    });

    it('fails closed when the run holds the serial twice and the session does not say which', async () => {
        const env = pool({ deviceId: 'emulator-5592', leaseId: 'L1' }, { deviceId: 'emulator-5592', leaseId: 'L2' });
        await assert.rejects(leaseIdForUdid(api, 'emulator-5592', undefined, env), {
            message: '2 simlock leases hold a device called emulator-5592 (L1, L2): in a run, device.unstable_raw.session as the third argument says which is meant'
        });
        assert.equal(requests.length, 0);
    });

    it("never takes another slot's lease or asks the farm when the run did not lease the device for this slot", async () => {
        const env = pool({ deviceId: 'emulator-5592', leaseId: 'L1' }, { deviceId: 'emulator-5594', leaseId: 'L2' }, { deviceId: 'emulator-5554' });
        await assert.rejects(leaseIdForUdid(api, 'emulator-5592', 'e2e-android-1', env), { message: 'no simlock lease of this run or token holds emulator-5592 (session e2e-android-1)' });
        await assert.rejects(leaseIdForUdid(api, 'emulator-5554', undefined, env), { message: 'no simlock lease of this run or token holds emulator-5554' });
        await assert.rejects(leaseIdForUdid(api, 'emulator-5592', 'no-slot', env), { message: 'no simlock lease of this run or token holds emulator-5592 (session no-slot)' });
        assert.equal(requests.length, 0);
    });

    it('asks the farm outside a run, by the exact id, and skips a lease that ended meanwhile', async () => {
        answers.push(list('L1', 'L2', 'L3'), android('L1', 'emulator-55880'), () => new Response('{"code":"UNKNOWN_LEASE"}', { status: 404 }), android('L3', 'emulator-5588'));
        assert.equal(await leaseIdForUdid(api, 'emulator-5588', undefined, {}), 'L3');
    });

    it('fails closed when no lease, or more than one lease, of the token holds the device', async () => {
        answers.push(list());
        await assert.rejects(leaseIdForUdid(api, 'U-1', undefined, {}), { message: 'no simlock lease of this run or token holds U-1' });
        answers.push(list('L1', 'L2'), android('L1', 'emulator-5592'), android('L2', 'emulator-5592'));
        await assert.rejects(leaseIdForUdid(api, 'emulator-5592', 'e2e-android-0', {}), { message: '2 simlock leases hold a device called emulator-5592 (L1, L2)' });
    });

    it('refuses a missing device id, which an iOS lease without an address would match', async () => {
        await assert.rejects(leaseIdForUdid(api, undefined as unknown as string, undefined, {}), { message: 'leaseIdForUdid needs a device id' });
        await assert.rejects(leaseIdForUdid(api, '', undefined, {}), { message: 'leaseIdForUdid needs a device id' });
        assert.equal(requests.length, 0);
    });

    it('asks again when a tunnel cut drops the lease list or a lease read, and not on an answered error', async () => {
        answers.push(() => {
            throw new TypeError('fetch failed');
        });
        answers.push(list('L1'));
        answers.push(() => {
            throw new TypeError('terminated');
        });
        answers.push(ios('L1', 'U-1'));
        assert.equal(await leaseIdForUdid(api, 'U-1', undefined, {}), 'L1');
        assert.equal(requests.length, 4);
        answers.push(() => new Response('nope', { status: 403 }));
        await assert.rejects(leaseIdForUdid(api, 'U-1', undefined, {}), { message: 'simlock GET /v1/leases answered 403: nope' });
        assert.equal(requests.length, 5);
    });
});

describe('E2E_DROP_APP', () => {
    it("names the package's prebuilt simulator helper", () => {
        assert.ok(existsSync(fileURLToPath(new URL('Info.plist', `file://${E2E_DROP_APP}/`))));
    });
});
