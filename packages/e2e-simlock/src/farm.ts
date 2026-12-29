import { randomBytes } from 'node:crypto';
import { mkdirSync, readFileSync, renameSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';

export type Platform = 'ios' | 'android';

/**
 * A lease request that ended while it waited in the farm's queue: a 524 from the public tunnel (`Invalid daemon response`),
 * a dropped connection, agent-device's own limit or the gateway's. Or one the farm granted on a warm emulator that has
 * left adb, which it reclaims within a minute. The slot releases it and asks again.
 */
export const LEASE_ASK_AGAIN =
    /Invalid daemon response|error code: 524|Failed to communicate with daemon|Failed to read daemon response|Daemon request timed out|timed out waiting for a device|No Android device with serial/i;

/**
 * Errors that mean the farm, not one device, failed (simlock's gateway and agent-device wording): never worth a device swap.
 * "No worker in the fleet can currently serve" is the gateway's answer while every worker that could serve is drained,
 * as during a farm upgrade: a lease request waits it out within the queue deadline.
 */
export const FARM_DOWN =
    /not connected to the gateway|no worker connected|no worker in the fleet can currently serve|Remote daemon is unavailable|ECONNREFUSED|ETIMEDOUT|fetch failed|error code: 52\d/i;

/** The tunnel answering an upload in place of the farm (a 524 past its 100 s limit): no install was sent, so the upload can be sent again. */
export const UPLOAD_CUT = /Invalid upload response: error code: 52\d/i;

/** The pause before asking a farm that turned a request away at once: 10 s plus up to 5 s of jitter. */
const RETRY_MS = 10_000;
const RETRY_JITTER_MS = 5_000;

export type Pause = (ms: number, signal: AbortSignal) => Promise<void>;

/** Waits `ms`, or rejects with the signal's reason as soon as it aborts. */
export const pause: Pause = (ms, signal) =>
    new Promise((resolve, reject) => {
        if (signal.aborted) {
            reject(signal.reason);
            return;
        }
        const onAbort = (): void => {
            clearTimeout(timer);
            reject(signal.reason);
        };
        const timer = setTimeout(() => {
            signal.removeEventListener('abort', onAbort);
            resolve();
        }, ms);
        signal.addEventListener('abort', onAbort, { once: true });
    });

export interface QueuedAllocation<L> {
    readonly platform: Platform;
    /** Asks the farm for one lease under the given id; aborting the signal must end the request. */
    readonly allocate: (leaseId: string, signal: AbortSignal) => Promise<L>;
    /** Hands back a lease by id; a failure is ignored. */
    readonly release: (leaseId: string) => Promise<unknown>;
    readonly log: (message: string) => void;
    readonly signal: AbortSignal;
    readonly queueMs: number;
    readonly now?: () => number;
    readonly pause?: Pause;
}

/**
 * One lease through the farm's own queue. A request waits there while the farm is full, but the public Cloudflare tunnel
 * ends any request open past 100 s in a 524. One that ended that way, or was aborted, is released by its own id (the farm
 * may still have granted it), and the slot asks again at once, so it is out of the queue only for a moment. Only a farm
 * that turned the request away without letting it wait gets a pause first. Any other error fails at once; the queue
 * deadline ends whatever the slot is waiting for.
 */
export async function allocateQueued<L>(queue: QueuedAllocation<L>): Promise<L> {
    const now = queue.now ?? Date.now;
    const wait = queue.pause ?? pause;
    const deadline = AbortSignal.timeout(queue.queueMs);
    const signal = AbortSignal.any([queue.signal, deadline]);
    let said = 'every device is taken';
    queue.signal.throwIfAborted();
    for (;;) {
        const leaseId = randomBytes(16).toString('hex');
        const asked = now();
        try {
            return await queue.allocate(leaseId, signal);
        } catch (cause) {
            const message = cause instanceof Error ? cause.message : String(cause);
            if (!signal.aborted && !LEASE_ASK_AGAIN.test(message) && !FARM_DOWN.test(message)) {
                throw cause;
            }
            await queue.release(leaseId).catch(() => undefined);
            if (!signal.aborted && message !== said) {
                queue.log(`simlock: no ${queue.platform} device yet (${message}); still asking`);
                said = message;
            }
            if (!signal.aborted && now() - asked < RETRY_MS) {
                await wait(RETRY_MS + Math.floor(Math.random() * RETRY_JITTER_MS), signal).catch(() => undefined);
            }
            queue.signal.throwIfAborted();
            if (deadline.aborted) {
                throw new Error(`simlock: the farm granted no ${queue.platform} device within the ${Math.round(queue.queueMs / 60_000)} min queue (${said})`, { cause });
            }
        }
    }
}

/**
 * Leases a device for every slot at once and answers with those granted by `restMs` after the first: all of them, or
 * fewer on a busy farm, whose other requests are then cancelled. Rejects only when no slot got one.
 */
export async function gather<L>(slots: number, restMs: number, signal: AbortSignal, lease: (slot: number, signal: AbortSignal) => Promise<L>): Promise<L[]> {
    const enough = new AbortController();
    const either = AbortSignal.any([signal, enough.signal]);
    let timer: NodeJS.Timeout | undefined;
    const asks = await Promise.allSettled(
        Array.from({ length: slots }, async (_, slot) => {
            const granted = await lease(slot, either);
            timer ??= setTimeout(() => enough.abort(new Error('simlock: starting without this device')), restMs);
            return granted;
        })
    );
    clearTimeout(timer);
    const granted = asks.flatMap(ask => (ask.status === 'fulfilled' ? [ask.value] : []));
    const refused = asks.find(ask => ask.status === 'rejected');
    if (granted.length === 0 && refused !== undefined) {
        throw refused.reason;
    }
    return granted;
}

/**
 * Adds a lease id to `<projectRoot>/.e2e/simlock-leases.json`, the list mobile-ci's e2e job
 * releases in an `if: always()` step, so a run killed mid-way still frees the farm.
 */
export function recordLease(projectRoot: string, id: string): void {
    const file = join(projectRoot, '.e2e', 'simlock-leases.json');
    let ids: unknown = [];
    try {
        ids = JSON.parse(readFileSync(file, 'utf8'));
    } catch {
        ids = [];
    }
    const known = Array.isArray(ids) ? ids.filter((entry): entry is string => typeof entry === 'string') : [];
    mkdirSync(join(projectRoot, '.e2e'), { recursive: true });
    // Written whole and renamed into place, so the release step never reads a half-written list.
    const next = `${file}.${process.pid}.tmp`;
    writeFileSync(next, JSON.stringify([...new Set([...known, id])]));
    renameSync(next, file);
}
