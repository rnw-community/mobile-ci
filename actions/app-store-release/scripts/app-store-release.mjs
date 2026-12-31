import { createPrivateKey, sign } from 'node:crypto';
import { appendFileSync, readFileSync } from 'node:fs';

const API = 'https://api.appstoreconnect.apple.com/v1';
const MAX_ATTEMPTS = 4;
const RELEASE_TYPES = new Set(['MANUAL', 'AFTER_APPROVAL', 'SCHEDULED']);
const EDITABLE_STATES = [
    'PREPARE_FOR_SUBMISSION',
    'READY_FOR_REVIEW',
    'DEVELOPER_REJECTED',
    'REJECTED',
    'METADATA_REJECTED',
    'INVALID_BINARY',
];
const REUSABLE_SUBMISSION_STATES = ['READY_FOR_REVIEW', 'UNRESOLVED_ISSUES'];
const REPLACEABLE_STATES = ['WAITING_FOR_REVIEW', 'IN_REVIEW'];

class ReleaseError extends Error {}

const fail = message => {
    throw new ReleaseError(message);
};

const readInputs = env => {
    const inputs = {
        appId: env.APP_ID ?? '',
        bundleId: env.BUNDLE_ID ?? '',
        version: env.VERSION ?? '',
        buildNumber: env.BUILD_NUMBER ?? '',
        releaseType: env.RELEASE_TYPE ?? '',
        scheduledReleaseDate: env.SCHEDULED_RELEASE_DATE ?? '',
        phasedRelease: env.PHASED_RELEASE ?? '',
        dryRun: env.DRY_RUN ?? '',
        replaceInReview: env.REPLACE_IN_REVIEW ?? '',
        pollIntervalMs: Number(env.ASC_POLL_INTERVAL_MS || 10_000),
        pollTimeoutMs: Number(env.ASC_POLL_TIMEOUT_MS || 120_000),
        keyPath: env.ASC_KEY_PATH ?? '',
        keyId: env.ASC_KEY_ID ?? '',
        issuerId: env.ASC_ISSUER_ID ?? '',
    };
    if (inputs.appId === '' && inputs.bundleId === '') {
        fail('pass app-id (numeric) or bundle-id to identify the app.');
    }
    if (inputs.appId !== '' && !/^\d+$/.test(inputs.appId)) {
        fail(`app-id '${inputs.appId}' must be the numeric App Store Connect app id (App Information > Apple ID); pass a bundle id as bundle-id.`);
    }
    if (inputs.bundleId !== '' && !/^[A-Za-z0-9.-]+$/.test(inputs.bundleId)) {
        fail(`bundle-id '${inputs.bundleId}' must be a bundle identifier such as com.example.app.`);
    }
    if (!/^\d+(\.\d+){0,2}$/.test(inputs.version)) {
        fail(`version '${inputs.version}' must be a marketing version such as 1.2.3.`);
    }
    if (inputs.buildNumber !== '' && !/^\d+(\.\d+){0,2}$/.test(inputs.buildNumber)) {
        fail(`build-number '${inputs.buildNumber}' must be a CFBundleVersion such as 42 or 1.2.3, or empty.`);
    }
    if (inputs.releaseType !== '' && !RELEASE_TYPES.has(inputs.releaseType)) {
        fail(`release-type '${inputs.releaseType}' must be MANUAL, AFTER_APPROVAL, SCHEDULED, or empty to keep the version's current one.`);
    }
    if (inputs.releaseType === 'SCHEDULED') {
        if (Number.isNaN(Date.parse(inputs.scheduledReleaseDate))) {
            fail(`release-type SCHEDULED needs scheduled-release-date as an ISO-8601 date-time, got '${inputs.scheduledReleaseDate}'.`);
        }
    } else if (inputs.scheduledReleaseDate !== '') {
        fail('scheduled-release-date is only valid with release-type SCHEDULED.');
    }
    for (const [name, value] of [['phased-release', inputs.phasedRelease], ['dry-run', inputs.dryRun], ['replace-in-review', inputs.replaceInReview]]) {
        if (value !== 'true' && value !== 'false') {
            fail(`${name} must be 'true' or 'false', got '${value}'.`);
        }
    }
    for (const [name, value] of [['ASC_POLL_INTERVAL_MS', inputs.pollIntervalMs], ['ASC_POLL_TIMEOUT_MS', inputs.pollTimeoutMs]]) {
        if (!Number.isInteger(value) || value <= 0) {
            fail(`${name} must be a positive integer number of milliseconds.`);
        }
    }
    if (inputs.keyPath === '') {
        fail('asc-key-path is empty; pass the App Store Connect API key (.p8) file.');
    }
    if (!/^[A-Za-z0-9]+$/.test(inputs.keyId)) {
        fail('asc-key-id must be a non-empty alphanumeric App Store Connect key ID.');
    }
    if (!/^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$/.test(inputs.issuerId)) {
        fail('asc-issuer-id must be a UUID.');
    }
    let key;
    try {
        key = createPrivateKey(readFileSync(inputs.keyPath, 'utf8'));
    } catch (error) {
        fail(`asc-key-path '${inputs.keyPath}' is not a readable EC private key (.p8): ${error.message}`);
    }
    return {
        ...inputs,
        key,
        phasedRelease: inputs.phasedRelease === 'true',
        dryRun: inputs.dryRun === 'true',
        replaceInReview: inputs.replaceInReview === 'true',
        scheduledReleaseDate: inputs.releaseType === 'SCHEDULED' ? new Date(inputs.scheduledReleaseDate).toISOString() : null,
    };
};

const describeErrors = body => {
    const lines = [];
    const visit = (errors, prefix) => {
        for (const error of errors ?? []) {
            const pointer = error.source?.pointer ? ` (${error.source.pointer})` : '';
            lines.push(`${prefix}${[error.code, error.title, error.detail].filter(Boolean).join(': ')}${pointer}`);
            for (const [path, nested] of Object.entries(error.meta?.associatedErrors ?? {})) {
                visit(nested, `${prefix}${path}: `);
            }
        }
    };
    visit(body?.errors, '');
    return lines.length > 0 ? lines : [JSON.stringify(body ?? null).slice(0, 2000)];
};

const createClient = inputs => {
    const token = () => {
        const now = Math.floor(Date.now() / 1000);
        const header = Buffer.from(JSON.stringify({ alg: 'ES256', kid: inputs.keyId, typ: 'JWT' })).toString('base64url');
        const payload = Buffer.from(
            JSON.stringify({ iss: inputs.issuerId, iat: now - 60, exp: now + 600, aud: 'appstoreconnect-v1' }),
        ).toString('base64url');
        const signature = sign('sha256', Buffer.from(`${header}.${payload}`), { key: inputs.key, dsaEncoding: 'ieee-p1363' });
        return `${header}.${payload}.${signature.toString('base64url')}`;
    };

    const send = async (method, path, body) => {
        let retriedUnauthorized = false;
        for (let attempt = 1; ; attempt += 1) {
            let response;
            try {
                response = await fetch(`${API}${path}`, {
                    method,
                    headers: { Authorization: `Bearer ${token()}`, 'Content-Type': 'application/json' },
                    ...(body !== undefined && { body: JSON.stringify(body) }),
                    signal: AbortSignal.timeout(60_000),
                });
            } catch (error) {
                if (attempt >= MAX_ATTEMPTS) {
                    fail(`App Store Connect '${method} ${path}' failed after ${attempt} attempts: ${error.message}`);
                }
                console.log(`::warning::App Store Connect '${method} ${path}' failed (${error.message}); retry ${attempt}/${MAX_ATTEMPTS - 1}.`);
                await new Promise(resolve => setTimeout(resolve, attempt * 10_000));
                continue;
            }
            if (response.status === 401) {
                const serverTime = Date.parse(response.headers.get('date'));
                const skew = Number.isFinite(serverTime) ? `${Math.round((Date.now() - serverTime) / 1000)}s` : 'unknown (missing or invalid Date)';
                await response.body?.cancel();
                if (method === 'GET' && !retriedUnauthorized) {
                    retriedUnauthorized = true;
                    console.log(`::warning::App Store Connect 'GET ${path}' returned HTTP 401; retrying once with a fresh token.`);
                    continue;
                }
                fail(`App Store Connect '${method} ${path}' returned HTTP 401 (runner minus server: ${skew}).`);
            }
            const retriable = response.status === 429 || (method === 'GET' && response.status >= 500);
            if (retriable && attempt < MAX_ATTEMPTS) {
                console.log(`::warning::App Store Connect '${method} ${path}' returned HTTP ${response.status}; retry ${attempt}/${MAX_ATTEMPTS - 1}.`);
                await new Promise(resolve => setTimeout(resolve, attempt * 10_000));
                continue;
            }
            const text = await response.text();
            let json = null;
            try {
                json = text === '' ? null : JSON.parse(text);
            } catch {
                json = { raw: text.slice(0, 2000) };
            }
            if (response.status === 404 && method === 'GET') {
                return null;
            }
            if (response.status < 200 || response.status > 299) {
                const details = describeErrors(json).map(line => `  ${line}`).join('\n');
                fail(`App Store Connect '${method} ${path}' returned HTTP ${response.status}:\n${details}`);
            }
            return json;
        }
    };

    return {
        get: path => send('GET', path),
        mutate: (method, path, body) => send(method, path, body),
    };
};

const query = (path, params) => `${path}?${new URLSearchParams(params)}`;

const versionState = version => version.attributes.appVersionState ?? version.attributes.appStoreState;

const describeItems = items =>
    items.length === 0
        ? 'no items'
        : items
              .map(item => {
                  const related = Object.entries(item.relationships ?? {})
                      .filter(([, relationship]) => relationship?.data?.id)
                      .map(([name, relationship]) => `${name} ${relationship.data.id}`);
                  return `${item.id} (${related.join(', ') || 'unknown resource'})`;
              })
              .join(', ');

const assertHoldsOnly = (submission, page, versionId) => {
    const items = page?.data ?? [];
    const only = items.length === 1 && !page?.links?.next && versionId !== null && items[0].relationships?.appStoreVersion?.data?.id === versionId;
    if (!only) {
        fail(
            `review submission ${submission.id} (${submission.attributes.state}) holds ${describeItems(items)}, not only the App Store version being released, so it is left untouched. Resolve it in App Store Connect (resubmit or remove the other items), then re-run.`,
        );
    }
};

const resolveBuild = async (client, inputs) => {
    const params = {
        'filter[app]': inputs.appId,
        'filter[preReleaseVersion.version]': inputs.version,
        'filter[preReleaseVersion.platform]': 'IOS',
        sort: '-uploadedDate',
        limit: '1',
    };
    if (inputs.buildNumber !== '') {
        const builds = (await client.get(query('/builds', { ...params, 'filter[version]': inputs.buildNumber })))?.data ?? [];
        const build = builds[0] ?? fail(`build ${inputs.buildNumber} of version ${inputs.version} was not found on App Store Connect.`);
        if (build.attributes.processingState !== 'VALID') {
            fail(`build ${inputs.buildNumber} of version ${inputs.version} is ${build.attributes.processingState}, not VALID; wait for processing to finish or pick another build.`);
        }
        return build;
    }
    const builds = (await client.get(query('/builds', { ...params, 'filter[processingState]': 'VALID', 'filter[expired]': 'false' })))?.data ?? [];
    return builds[0] ?? fail(`no VALID, unexpired build of version ${inputs.version} exists on App Store Connect; upload one or wait for processing to finish.`);
};

const run = async () => {
    const inputs = readInputs(process.env);
    const client = createClient(inputs);
    const rows = [];
    const step = async (what, detail, mutation) => {
        if (inputs.dryRun) {
            rows.push([what, detail, 'would do']);
            return null;
        }
        const result = await mutation();
        rows.push([what, detail, 'done']);
        return result;
    };
    const listItems = submissionId => client.get(query(`/reviewSubmissions/${submissionId}/items`, { include: 'appStoreVersion', limit: '50' }));
    const cancelSubmission = (submission, states, versionId, reason) =>
        step('Cancel review submission', `${submission.id} (${submission.attributes.state}), ${reason}`, async () => {
            const current = (await client.get(`/reviewSubmissions/${submission.id}`))?.data;
            if (!states.includes(current?.attributes?.state)) {
                fail(`review submission ${submission.id} is now ${current?.attributes?.state ?? 'gone'}, not ${submission.attributes.state} as checked; it changed during this run, so it is left untouched. Re-run.`);
            }
            assertHoldsOnly(current, await listItems(submission.id), versionId);
            return client.mutate('PATCH', `/reviewSubmissions/${submission.id}`, {
                data: { type: 'reviewSubmissions', id: submission.id, attributes: { canceled: true } },
            });
        });

    let app;
    if (inputs.appId === '') {
        const matches = ((await client.get(query('/apps', { 'filter[bundleId]': inputs.bundleId, limit: '2' })))?.data ?? []).filter(
            candidate => candidate.attributes?.bundleId === inputs.bundleId,
        );
        if (matches.length !== 1) {
            fail(`no App Store Connect app has bundle id ${inputs.bundleId}${matches.length > 1 ? ' uniquely' : ''}, or this API key cannot see it.`);
        }
        [app] = matches;
        inputs.appId = app.id;
        rows.push(['Resolve app', `${inputs.bundleId} -> ${app.id}`, 'resolved']);
    } else {
        app = (await client.get(`/apps/${inputs.appId}`))?.data ?? fail(`App Store Connect app ${inputs.appId} was not found, or this API key cannot see it.`);
        if (inputs.bundleId !== '' && app.attributes?.bundleId !== inputs.bundleId) {
            fail(`app ${inputs.appId} has bundle id ${app.attributes?.bundleId}, not ${inputs.bundleId}; app-id and bundle-id must name the same app.`);
        }
    }
    const build = await resolveBuild(client, inputs);
    const buildNumber = build.attributes.version;
    rows.push(['Resolve build', `${inputs.version} (${buildNumber})`, 'resolved']);

    const findVersions = async params =>
        (await client.get(query(`/apps/${inputs.appId}/appStoreVersions`, { 'filter[platform]': 'IOS', limit: '1', ...params })))?.data ?? [];
    const [sameVersion] = await findVersions({ 'filter[versionString]': inputs.version });
    let version = sameVersion ?? null;
    let attachedBuildId = null;
    let foundState = null;
    let needsReplace = false;
    if (version !== null) {
        attachedBuildId = (await client.get(`/appStoreVersions/${version.id}/build`))?.data?.id ?? null;
        foundState = versionState(version);
        if (!EDITABLE_STATES.includes(foundState)) {
            if (attachedBuildId === build.id) {
                rows.push(['App Store version', `${inputs.version} is already ${foundState} with build ${buildNumber}`, 'unchanged']);
                return { inputs, rows, buildNumber, result: 'already-submitted', app };
            }
            if (!inputs.replaceInReview || !REPLACEABLE_STATES.includes(foundState)) {
                fail(`version ${inputs.version} is ${foundState}${attachedBuildId === null ? ' with no build' : ' with another build'}, not build ${buildNumber}; App Store Connect only changes the build of an editable version. Remove it from review (or ship a new version, or set replace-in-review for a version waiting for or in review) first.`);
            }
            needsReplace = true;
        }
    }

    if (build.attributes.expired === true) {
        fail(`build ${buildNumber} of version ${inputs.version} is expired; upload a new build or pick another one.`);
    }
    if (build.attributes.usesNonExemptEncryption === null || build.attributes.usesNonExemptEncryption === undefined) {
        fail(`build ${buildNumber} has no export compliance answer (usesNonExemptEncryption is unset). Set ITSAppUsesNonExemptEncryption in Info.plist (expo: ios.config.usesNonExemptEncryption) or answer it for this build in App Store Connect, then re-run.`);
    }

    const [editable] = version === null ? await findVersions({ 'filter[appVersionState]': EDITABLE_STATES.join(',') }) : [];
    const [draft] =
        (
            await client.get(
                query('/reviewSubmissions', {
                    'filter[app]': inputs.appId,
                    'filter[platform]': 'IOS',
                    'filter[state]': REUSABLE_SUBMISSION_STATES.join(','),
                    limit: '1',
                }),
            )
        )?.data ?? [];
    const staleDraft = draft?.attributes.state === 'UNRESOLVED_ISSUES';
    if (staleDraft) {
        assertHoldsOnly(draft, await listItems(draft.id), version?.id ?? editable?.id ?? null);
    }

    if (needsReplace) {
        const submissions =
            (
                await client.get(
                    query('/reviewSubmissions', {
                        'filter[app]': inputs.appId,
                        'filter[platform]': 'IOS',
                        'filter[state]': REPLACEABLE_STATES.join(','),
                        limit: '10',
                    }),
                )
            )?.data ?? [];
        let owner = null;
        let ownerItems = null;
        for (const candidate of submissions) {
            const candidateItems = await listItems(candidate.id);
            if ((candidateItems?.data ?? []).some(item => item.relationships?.appStoreVersion?.data?.id === version.id)) {
                owner = candidate;
                ownerItems = candidateItems;
                break;
            }
        }
        if (owner === null) {
            fail(`version ${inputs.version} is ${foundState} but no ${REPLACEABLE_STATES.join(' or ')} review submission contains it, so there is nothing to cancel.`);
        }
        assertHoldsOnly(owner, ownerItems, version.id);
        await cancelSubmission(owner, REPLACEABLE_STATES, version.id, 'replacing the build in review');
        const edited = await step('Wait for version to become editable', inputs.version, async () => {
            const deadline = Date.now() + inputs.pollTimeoutMs;
            while (Date.now() < deadline) {
                const current = (await client.get(`/appStoreVersions/${version.id}`))?.data ?? fail(`version ${inputs.version} disappeared while its review submission was canceling.`);
                if (EDITABLE_STATES.includes(versionState(current))) {
                    return current;
                }
                await new Promise(resolve => setTimeout(resolve, Math.max(0, Math.min(inputs.pollIntervalMs, deadline - Date.now()))));
            }
            return fail(`version ${inputs.version} did not become editable within ${Math.round(inputs.pollTimeoutMs / 1000)}s after canceling review submission ${owner.id}; re-run once App Store Connect has finished canceling it.`);
        });
        version = edited ?? version;
    }
    if (version !== null) {
        rows.push(['App Store version', `${inputs.version} (${versionState(version)})`, 'found']);
    }

    const keepReleaseType = inputs.releaseType === '';
    const releaseAttributes = keepReleaseType
        ? {}
        : {
              releaseType: inputs.releaseType,
              ...(inputs.scheduledReleaseDate !== null && { earliestReleaseDate: inputs.scheduledReleaseDate }),
          };
    if (version === null) {
        if (editable) {
            version = editable;
            attachedBuildId = (await client.get(`/appStoreVersions/${version.id}/build`))?.data?.id ?? null;
            await step('Rename editable version', `${editable.attributes.versionString} -> ${inputs.version}, ${inputs.releaseType || `${editable.attributes.releaseType} (kept)`}`, () =>
                client.mutate('PATCH', `/appStoreVersions/${version.id}`, {
                    data: { type: 'appStoreVersions', id: version.id, attributes: { versionString: inputs.version, ...releaseAttributes } },
                }),
            );
        } else {
            const created = await step('Create App Store version', `${inputs.version}, ${inputs.releaseType || 'MANUAL'}`, () =>
                client.mutate('POST', '/appStoreVersions', {
                    data: {
                        type: 'appStoreVersions',
                        attributes: { platform: 'IOS', versionString: inputs.version, ...(keepReleaseType ? { releaseType: 'MANUAL' } : releaseAttributes) },
                        relationships: { app: { data: { type: 'apps', id: inputs.appId } } },
                    },
                }),
            );
            version = created?.data ?? null;
        }
    } else if (keepReleaseType) {
        rows.push(['Release type', `${version.attributes.releaseType} (kept)`, 'unchanged']);
    } else if (
        version.attributes.releaseType !== inputs.releaseType ||
        (inputs.scheduledReleaseDate !== null && Date.parse(version.attributes.earliestReleaseDate ?? '') !== Date.parse(inputs.scheduledReleaseDate))
    ) {
        await step('Set release type', inputs.releaseType, () =>
            client.mutate('PATCH', `/appStoreVersions/${version.id}`, {
                data: { type: 'appStoreVersions', id: version.id, attributes: releaseAttributes },
            }),
        );
    }

    if (attachedBuildId === build.id) {
        rows.push(['Attach build', buildNumber, 'unchanged']);
    } else {
        await step('Attach build', buildNumber, () =>
            client.mutate('PATCH', `/appStoreVersions/${version.id}/relationships/build`, { data: { type: 'builds', id: build.id } }),
        );
    }

    const phased = version === null ? null : ((await client.get(`/appStoreVersions/${version.id}/appStoreVersionPhasedRelease`))?.data ?? null);
    if (inputs.phasedRelease && phased === null) {
        await step('Phased release', 'enable (7-day rollout)', () =>
            client.mutate('POST', '/appStoreVersionPhasedReleases', {
                data: {
                    type: 'appStoreVersionPhasedReleases',
                    attributes: { phasedReleaseState: 'INACTIVE' },
                    relationships: { appStoreVersion: { data: { type: 'appStoreVersions', id: version.id } } },
                },
            }),
        );
    } else if (!inputs.phasedRelease && phased !== null) {
        await step('Phased release', 'disable', () => client.mutate('DELETE', `/appStoreVersionPhasedReleases/${phased.id}`));
    } else {
        rows.push(['Phased release', inputs.phasedRelease ? 'enabled' : 'disabled', 'unchanged']);
    }

    let submission = draft ?? null;
    if (staleDraft) {
        await cancelSubmission(submission, ['UNRESOLVED_ISSUES'], version.id, 'its rejected items cannot be resubmitted');
        submission = null;
    }
    if (submission === null) {
        submission = (
            await step('Create review submission', 'IOS', () =>
                client.mutate('POST', '/reviewSubmissions', {
                    data: {
                        type: 'reviewSubmissions',
                        attributes: { platform: 'IOS' },
                        relationships: { app: { data: { type: 'apps', id: inputs.appId } } },
                    },
                }),
            )
        )?.data ?? null;
    } else {
        rows.push(['Review submission', `${submission.id} (${submission.attributes.state})`, 'found']);
    }

    const items =
        submission === null ? [] : ((await client.get(query(`/reviewSubmissions/${submission.id}/items`, { include: 'appStoreVersion', limit: '50' })))?.data ?? []);
    if (items.some(item => item.relationships?.appStoreVersion?.data?.id === version?.id)) {
        rows.push(['Add version to submission', inputs.version, 'unchanged']);
    } else {
        await step('Add version to submission', inputs.version, () =>
            client.mutate('POST', '/reviewSubmissionItems', {
                data: {
                    type: 'reviewSubmissionItems',
                    relationships: {
                        reviewSubmission: { data: { type: 'reviewSubmissions', id: submission.id } },
                        appStoreVersion: { data: { type: 'appStoreVersions', id: version.id } },
                    },
                },
            }),
        );
    }

    await step('Submit for App Review', `${inputs.version} (${buildNumber})`, () =>
        client.mutate('PATCH', `/reviewSubmissions/${submission.id}`, {
            data: { type: 'reviewSubmissions', id: submission.id, attributes: { submitted: true } },
        }),
    );

    return { inputs, rows, buildNumber, result: inputs.dryRun ? 'planned' : 'submitted', app };
};

const writeReport = report => {
    const { inputs } = report;
    const title = `### App Store release${inputs.dryRun ? ' (dry run: nothing was changed)' : ''}`;
    const subject = `${report.app.attributes?.bundleId ?? inputs.appId} ${inputs.version} (${report.buildNumber}) - ${report.result}`;
    const table = ['| Step | Detail | Status |', '| --- | --- | --- |', ...report.rows.map(row => `| ${row.join(' | ')} |`)];
    for (const row of report.rows) {
        console.log(`${row[2].padEnd(10)} ${row[0]}: ${row[1]}`);
    }
    if (process.env.GITHUB_STEP_SUMMARY) {
        appendFileSync(process.env.GITHUB_STEP_SUMMARY, `${[title, '', subject, '', ...table].join('\n')}\n`);
    }
    if (process.env.GITHUB_OUTPUT) {
        appendFileSync(process.env.GITHUB_OUTPUT, `version=${inputs.version}\nbuild-number=${report.buildNumber}\nresult=${report.result}\n`);
    }
};

try {
    writeReport(await run());
} catch (error) {
    const lines = error instanceof ReleaseError ? error.message.split('\n') : [String(error?.stack ?? error)];
    for (const line of lines) {
        console.log(`::error::${line}`);
    }
    process.exitCode = 1;
}
