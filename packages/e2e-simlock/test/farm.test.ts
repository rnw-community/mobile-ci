import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, writeFileSync, mkdirSync } from 'node:fs';
import { createServer, type ServerResponse } from 'node:http';
import type { AddressInfo } from 'node:net';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { describe, it } from 'node:test';
import { setTimeout as sleep } from 'node:timers/promises';

import { createAgentDeviceClient } from 'agent-device';

import { allocateQueued, FARM_DOWN, gather, LEASE_ASK_AGAIN, recordLease, UPLOAD_CUT, type QueuedAllocation } from '../src/farm.ts';

describe('LEASE_ASK_AGAIN', () => {
    it('matches only a lease request worth asking again', () => {
        assert.ok(LEASE_ASK_AGAIN.test('Invalid daemon response: <html>'));
        // A warm emulator that left adb (mobile-ci#333): the farm reclaims it within a minute.
        assert.ok(LEASE_ASK_AGAIN.test('No Android device with serial emulator-5588'));
        for (const other of ['error code: 502', 'error code: 522', 'LEASE_NOT_FOUND', 'fetch failed', 'refused: name --platform ios or android']) {
            assert.ok(!LEASE_ASK_AGAIN.test(other), other);
        }
    });
});

describe('UPLOAD_CUT', () => {
    it("matches only the tunnel's own answer to an upload", () => {
        for (const cut of ['Invalid upload response: error code: 524', 'Error: Invalid upload response: error code: 520']) {
            assert.ok(UPLOAD_CUT.test(cut), cut);
        }
        for (const other of ['error code: 524', 'Invalid daemon response', 'Upload failed: {"ok":false}', 'Invalid upload response: <html>', 'adb: failed to install app.apk']) {
            assert.ok(!UPLOAD_CUT.test(other), other);
        }
    });
});

describe('FARM_DOWN', () => {
    it('matches farm-wide failures and not a device failure', () => {
        for (const down of [
            'not connected to the gateway',
            'No worker connected',
            'refused by simlock: No worker in the fleet can currently serve this request',
            'refused by simlock: The gateway is updating',
            'refused by simlock: this daemon is updating and takes no new leases',
            'Remote daemon is unavailable',
            'connect ECONNREFUSED',
            'ETIMEDOUT',
            'fetch failed',
            'error code: 522'
        ]) {
            assert.ok(FARM_DOWN.test(down), down);
        }
        for (const device of ['adb: failed to install app.apk', 'simctl install exited 1', 'error code: 404']) {
            assert.ok(!FARM_DOWN.test(device), device);
        }
    });
});

const pause = (ms: number, signal: AbortSignal) => sleep(ms, undefined, { signal });

/** A queue with a fake clock that advances by each pause. */
function queue<L>(overrides: Partial<QueuedAllocation<L>> & Pick<QueuedAllocation<L>, 'allocate'>) {
    let clock = 0;
    const logs: string[] = [];
    const pauses: number[] = [];
    const released: string[] = [];
    const q: QueuedAllocation<L> = {
        platform: 'android',
        release: async id => {
            released.push(id);
        },
        log: line => logs.push(line),
        signal: new AbortController().signal,
        queueMs: 60_000,
        now: () => clock,
        pause: async ms => {
            pauses.push(ms);
            clock += ms;
        },
        ...overrides
    };
    return { q, logs, pauses, released, tick: (ms: number) => (clock += ms) };
}

const CUT_OFF_MS = 100_000;

describe('allocateQueued', () => {
    it("asks the farm at once, so the slot waits in the farm's own queue", async () => {
        const ids: string[] = [];
        const { q, pauses, logs } = queue({ allocate: async id => (ids.push(id), 'lease') });
        assert.equal(await allocateQueued(q), 'lease');
        assert.deepEqual([pauses, logs], [[], []]);
        assert.match(ids[0]!, /^[0-9a-f]{32}$/);
    });

    it('releases a request the tunnel cut off by its own id and is back in the queue without a pause', async () => {
        const ids: string[] = [];
        const state = queue<string>({
            queueMs: 20 * 60_000,
            allocate: async id => {
                ids.push(id);
                if (ids.length < 4) {
                    state.tick(CUT_OFF_MS);
                    throw new Error('error code: 524');
                }
                return 'lease';
            }
        });
        assert.equal(await allocateQueued(state.q), 'lease');
        assert.equal(new Set(ids).size, 4, 'each request has an id of its own');
        assert.deepEqual(state.released, ids.slice(0, 3));
        assert.deepEqual(state.pauses, []);
        assert.deepEqual(state.logs, ['simlock: no android device yet (error code: 524); still asking'], 'said once, not every 100 s');
    });

    it('pauses before asking again when the farm turned the request away at once', async () => {
        for (const refusal of ['Failed to communicate with daemon', 'Remote daemon is unavailable', 'refused by simlock: No worker in the fleet can currently serve this request']) {
            let calls = 0;
            const { q, pauses } = queue({
                allocate: async () => {
                    calls += 1;
                    if (calls === 1) {
                        throw new Error(refusal);
                    }
                    return 'lease';
                }
            });
            assert.equal(await allocateQueued(q), 'lease');
            assert.equal(pauses.length, 1, refusal);
            assert.ok(pauses[0]! >= 10_000 && pauses[0]! < 15_000);
        }
    });

    it('asks again after every way the farm or the tunnel ends a request, as the real client reports it', async () => {
        const refusal = { code: -32000, message: 'refused by simlock: Daemon connection closed', data: { code: 'COMMAND_FAILED', message: 'refused by simlock: Daemon connection closed', retriable: true } };
        const endings: ((response: ServerResponse) => void)[] = [
            response => response.writeHead(502).end(JSON.stringify({ jsonrpc: '2.0', id: 1, error: refusal })),
            response => response.writeHead(524).end('error code: 524'),
            response => response.socket?.destroy(),
            response => response.writeHead(200, { 'content-length': '9' }).write('{', () => response.socket?.destroy())
        ];
        for (const end of endings) {
            const farm = createServer((request, response) => (request.method === 'GET' ? void response.end('{"ok":true,"rpcProtocolVersion":3}') : end(response)));
            await new Promise<void>(resolve => farm.listen(0, '127.0.0.1', resolve));
            const client = createAgentDeviceClient({ daemonBaseUrl: `http://127.0.0.1:${(farm.address() as AddressInfo).port}`, daemonAuthToken: 'tok', session: 's' });
            let calls = 0;
            const { q, released } = queue<unknown>({
                allocate: async leaseId => {
                    calls += 1;
                    return calls > 1 ? 'lease' : client.leases.allocate({ tenant: 't', runId: 'r', leaseId, leaseProvider: 'proxy', platform: 'android', target: 'mobile' });
                }
            });
            assert.equal(await allocateQueued(q), 'lease');
            assert.equal(released.length, 1);
            farm.closeAllConnections();
            farm.close();
        }
    });

    it('a cut-off whose release fails still asks again', async () => {
        let calls = 0;
        const { q } = queue({
            release: async () => {
                throw new Error('release failed');
            },
            allocate: async () => {
                calls += 1;
                if (calls === 1) {
                    throw new Error('Invalid daemon response');
                }
                return 'lease';
            }
        });
        assert.equal(await allocateQueued(q), 'lease');
    });

    it('fails at once on any other error, and gives back what the farm may have granted', async () => {
        const refused = new Error('refused: simlock leases only plain devices');
        let calls = 0;
        const { q, released } = queue({
            allocate: async () => {
                calls += 1;
                throw refused;
            }
        });
        await assert.rejects(allocateQueued(q), refused);
        assert.equal(calls, 1);
        assert.equal(released.length, 1);
    });

    it('fails closed at the queue deadline, naming the last answer', async () => {
        const { q, released } = queue({
            queueMs: 30,
            allocate: async () => {
                throw new Error('error code: 524');
            },
            pause
        });
        await assert.rejects(allocateQueued(q), { message: 'simlock: the farm granted no android device within the 0 min queue (error code: 524)' });
        assert.equal(released.length, 1, 'and asks nothing more, although the pause crossed the deadline');
    });

    it('ends a request that still waits at the queue deadline, and gives it back', async () => {
        const asked: string[] = [];
        const { q, released } = queue({
            queueMs: 30,
            allocate: async (id, signal) => {
                asked.push(id);
                return pause(60_000, signal).then(() => 'lease');
            }
        });
        await assert.rejects(allocateQueued(q), { message: 'simlock: the farm granted no android device within the 0 min queue (every device is taken)' });
        assert.equal(asked.length, 1);
        assert.deepEqual(released, asked);
    });

    it('asks nothing after an abort, and gives back a request it was cancelled in', async () => {
        const aborted = new AbortController();
        aborted.abort(new Error('interrupted'));
        const before = queue({ signal: aborted.signal, allocate: async () => assert.fail('must not ask after an abort') });
        await assert.rejects(allocateQueued(before.q), { message: 'interrupted' });

        const during = new AbortController();
        const asked: string[] = [];
        const waiting = queue({
            signal: during.signal,
            allocate: async id => {
                asked.push(id);
                during.abort(new Error('enough devices'));
                throw new Error('request canceled');
            }
        });
        await assert.rejects(allocateQueued(waiting.q), { message: 'enough devices' });
        assert.deepEqual(waiting.released, asked, 'the farm may have granted it just before');
    });
});

/** A lease per slot, granted after `delays[slot]` ms; undefined waits until it is cancelled. */
const after = (delays: (number | undefined)[]) => async (slot: number, signal: AbortSignal) => {
    await pause(delays[slot] ?? 60_000, signal);
    return `lease-${slot}`;
};

describe('gather', () => {
    const running = new AbortController().signal;

    it('answers as soon as every slot has its device', async () => {
        assert.deepEqual(await gather(3, 60_000, running, after([5, 1, 3])), ['lease-0', 'lease-1', 'lease-2']);
    });

    it('starts with the devices granted once the wait for the rest ends, and cancels the others', async () => {
        const cancelled: number[] = [];
        const lease = after([5, undefined, 1, undefined]);
        const granted = await gather(4, 40, running, (slot, signal) => {
            signal.addEventListener('abort', () => cancelled.push(slot));
            return lease(slot, signal);
        });
        assert.deepEqual(granted, ['lease-0', 'lease-2']);
        assert.deepEqual(cancelled.sort(), [0, 1, 2, 3]);
    });

    it('waits for the first device however long it takes: only a grant starts the wait for the rest', async () => {
        assert.deepEqual(await gather(2, 5, running, after([undefined, 60])), ['lease-1']);
    });

    it('starts without a slot the farm turned down, and fails with its reason when it turned them all down', async () => {
        const lease = async (slot: number) => {
            if (slot > 0) {
                throw new Error(`refused ${slot}`);
            }
            return 'lease-0';
        };
        assert.deepEqual(await gather(3, 60_000, running, lease), ['lease-0']);
        await assert.rejects(
            gather(2, 60_000, running, async slot => {
                throw new Error(`refused ${slot}`);
            }),
            { message: 'refused 0' }
        );
    });
});

describe('recordLease', () => {
    it('keeps every lease id once, and recovers from a file that is not a list of ids', () => {
        const root = mkdtempSync(join(tmpdir(), 'e2e-simlock-'));
        const file = join(root, '.e2e', 'simlock-leases.json');
        recordLease(root, 'a');
        recordLease(root, 'b');
        recordLease(root, 'a');
        assert.deepEqual(JSON.parse(readFileSync(file, 'utf8')), ['a', 'b']);
        writeFileSync(file, 'not json');
        recordLease(root, 'c');
        assert.deepEqual(JSON.parse(readFileSync(file, 'utf8')), ['c']);
        mkdirSync(join(root, '.e2e'), { recursive: true });
        writeFileSync(file, JSON.stringify(['d', 42, { id: 'x' }]));
        recordLease(root, 'e');
        assert.deepEqual(JSON.parse(readFileSync(file, 'utf8')), ['d', 'e']);
    });
});
