import type { SimlockDevices } from './provider.ts';
import type { mobile } from '@e2e-dev/mobile';

type EngineHandle = ReturnType<typeof mobile>;

/**
 * The `mobile()` engine, started with the devices the farm grants instead of only with all of them: `farm` leases first,
 * then the engine prepares that many slots and reports them to the runner as its worker cap. `@e2e-dev/mobile` alone
 * fails the run unless every slot gets a device. `mobileTools()` takes the engine itself, not this handle.
 */
export function leaseFirst(engine: EngineHandle, farm: SimlockDevices): EngineHandle {
    return Object.freeze({
        ...engine,
        prepare: async (info: Parameters<NonNullable<EngineHandle['prepare']>>[0]) => {
            const slots = info.slots === 0 ? 0 : await farm.gather(info);
            try {
                return await engine.prepare?.({ ...info, slots });
            } finally {
                await farm.giveBackUnused(info);
            }
        }
    });
}
