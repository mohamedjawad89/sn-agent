/* eslint-disable @typescript-eslint/no-var-requires */
// The UI mock backend (WP4): every /api/itsm/* row of the Portal API from the JSON next to this file,
// personas lena and omar, and the scripted chat sequence. Used by webpack.dev.js (npm run start:mock)
// and by the Jest setup, so screens, tests and screenshots see the same data. Happy path only (R1);
// the refusal sequences come in WP10.
const health = require('./health.json');
const incidents = require('./incidents.json');
const incidentDetails = require('./incident-details.json');
const changes = require('./changes.json');
const changeDetails = require('./change-details.json');
const people = require('./me.json');
const usage = require('./usage.json');
const wsHappy = require('./ws-happy.json');

const PERSONAS = Object.keys(people);
const INC = /^INC\d{7}$/;
const CHG = /^CHG\d{7}$/;
const TRACE = '0af7651916cd43dd8448eb211c80319c';

const json = (status, body) => ({ status, body });

/** A fresh, per-server copy of the changes awaiting approval (an approve takes a row out). */
const createState = () => ({ approved: {} });

/**
 * One API call.
 * @param {string} method GET or POST
 * @param {string} path the path after /api/itsm, e.g. /incidents/INC0010001
 * @param {Record<string,string>} query query parameters
 * @param {object} body the parsed JSON body (POST)
 * @param {string} persona lena or omar
 * @param {object} state from createState()
 */
const handle = (method, path, query, body, persona, state) => {
    const me = people[PERSONAS.includes(persona) ? persona : 'lena'];
    let m;
    if (method === 'GET' && path === '/me') return json(200, me);
    if (method === 'GET' && path === '/me/usage') return json(200, usage);
    if (method === 'GET' && path === '/health') return json(200, health);
    if (method === 'GET' && path === '/incidents') {
        const rows = incidents.incidents.filter(i =>
            (!query.priority || String(i.priority) === String(query.priority)) &&
            (!query.service || i.cmdb_ci === query.service));
        return json(200, { incidents: rows, total: rows.length });
    }
    if (method === 'GET' && (m = path.match(/^\/incidents\/([^/]+)$/))) {
        const n = decodeURIComponent(m[1]);
        if (!INC.test(n)) return json(400, { error: `not an incident number: ${n}` });
        return incidentDetails[n] ? json(200, incidentDetails[n])
            : json(502, { error: `Incident ${n} was not found`, traceId: TRACE });
    }
    if (method === 'GET' && path === '/changes') {
        return json(200, { changes: changes.changes.filter(c => !state.approved[c.number]) });
    }
    if (method === 'GET' && (m = path.match(/^\/changes\/([^/]+)$/))) {
        const n = decodeURIComponent(m[1]);
        if (!CHG.test(n)) return json(400, { error: `not a change number: ${n}` });
        const c = changeDetails[n];
        if (!c) return json(502, { error: `Change ${n} was not found`, traceId: TRACE });
        return json(200, state.approved[n] || c);
    }
    if (method === 'POST' && (m = path.match(/^\/changes\/([^/]+)\/approve$/))) {
        const n = decodeURIComponent(m[1]);
        if (!CHG.test(n)) return json(400, { error: `not a change number: ${n}` });
        const c = changeDetails[n];
        if (!c) return json(502, { error: `Change ${n} was not found`, traceId: TRACE });
        // R1: a typed tool error reaches the screen as 502 with the tool's message (ItsmResource, D-WP6-2).
        if (state.approved[n] || c.approval === 'approved') {
            return json(502, { error: `Change ${n} is already approved`, traceId: TRACE });
        }
        state.approved[n] = { ...c, approval: 'approved', state: 'scheduled',
            approvals: [...c.approvals, { approver: me.username, state: 'approved' }] };
        return json(200, { number: n, approval: 'approved', state: 'scheduled', approvedBy: me.username,
            traceId: TRACE });
    }
    return json(404, { error: `no mock for ${method} /api/itsm${path}` });
};

/** The frames the mock chat sends for one question (one happy sequence in R1). */
const chatFrames = () => wsHappy;

module.exports = { handle, createState, chatFrames, PERSONAS };
