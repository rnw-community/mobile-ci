// Preloaded with NODE_OPTIONS=--import: replaces fetch with canned responses
// keyed by "METHOD decoded-url" from $FETCH_MOCK_ROUTES, and logs every request
// as a JSON line to $FETCH_MOCK_LOG. An unrouted request answers 418. A route
// given as an array answers its entries in order and repeats the last one.
import { appendFileSync, readFileSync } from 'node:fs';

const routes = JSON.parse(readFileSync(process.env.FETCH_MOCK_ROUTES, 'utf8'));
const served = new Map();

globalThis.fetch = async (input, init = {}) => {
    const method = (init.method ?? 'GET').toUpperCase();
    const url = decodeURIComponent(String(input));
    const key = `${method} ${url}`;
    appendFileSync(
        process.env.FETCH_MOCK_LOG,
        `${JSON.stringify({ key, body: init.body === undefined ? null : String(init.body), authorization: new Headers(init.headers).get('authorization') })}\n`,
    );
    const entry = routes[key];
    const calls = served.get(key) ?? 0;
    served.set(key, calls + 1);
    const route = (Array.isArray(entry) ? entry[Math.min(calls, entry.length - 1)] : entry) ?? { status: 418, body: { errors: [{ title: `unrouted request ${key}` }] } };
    const status = route.status ?? 200;
    const body = route.body === undefined || route.body === null || status === 204 ? null : JSON.stringify(route.body);
    return new Response(body, { status });
};
