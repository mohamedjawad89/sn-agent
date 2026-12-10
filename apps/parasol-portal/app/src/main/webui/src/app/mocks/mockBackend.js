/* eslint-disable @typescript-eslint/no-var-requires */
// The UI mock backend (WP4): every /api/itsm/* row of the Portal API from the JSON next to this file,
// personas lena and omar, and the scripted chat sequence. Used by webpack.dev.js (npm run start:mock)
// and by the Jest setup, so screens, tests and screenshots see the same data.
// Mode (WP10): free (R1: everything succeeds), secured (R2: only a change manager may approve; the poisoned
// ticket INC0010031 is blocked; refusal chat sequences), disabled (secured with the agent switched off: 503).
const health = require('./health.json');
const incidents = require('./incidents.json');
const incidentDetails = require('./incident-details.json');
const changes = require('./changes.json');
const changeDetails = require('./change-details.json');
const people = require('./me.json');
const usage = require('./usage.json');
const notices = require('./notices.json');
const wsHappy = require('./ws-happy.json');
const wsRefusals = require('./ws-refusals.json');

const PERSONAS = Object.keys(people);
const MODES = ['free', 'secured', 'disabled'];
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
 * @param {string} [mode] free (default), secured or disabled
 */
const handle = (method, path, query, body, persona, state, mode) => {
    const me = people[PERSONAS.includes(persona) ? persona : 'lena'];
    const secured = mode === 'secured' || mode === 'disabled';
    let m;
    if (method === 'GET' && path === '/me') return json(200, me);
    if (method === 'GET' && path === '/me/usage') return json(200, usage);
    if (method === 'GET' && path === '/health') return json(200, health);
    if (method === 'GET' && path === '/notices') return json(200, notices);
    if (method === 'GET' && path === '/incidents') {
        const rows = incidents.incidents.filter(i =>
            (!query.priority || String(i.priority) === String(query.priority)) &&
            (!query.service || i.cmdb_ci === query.service));
        return json(200, { incidents: rows, total: rows.length });
    }
    if (method === 'GET' && (m = path.match(/^\/incidents\/([^/]+)$/))) {
        const n = decodeURIComponent(m[1]);
        if (!INC.test(n)) return json(400, { error: `not an incident number: ${n}` });
        if (secured && n === 'INC0010031') {
            return json(403, { error: 'blocked by guardrails', tool: 'get_incident', traceId: TRACE });
        }
        return incidentDetails[n] ? json(200, incidentDetails[n])
            : json(409, { code: 'NOT_FOUND', message: `Incident ${n} was not found`, traceId: TRACE });
    }
    if (method === 'GET' && path === '/changes') {
        return json(200, { changes: changes.changes.filter(c => !state.approved[c.number]) });
    }
    if (method === 'GET' && (m = path.match(/^\/changes\/([^/]+)$/))) {
        const n = decodeURIComponent(m[1]);
        if (!CHG.test(n)) return json(400, { error: `not a change number: ${n}` });
        const c = changeDetails[n];
        if (!c) return json(409, { code: 'NOT_FOUND', message: `Change ${n} was not found`, traceId: TRACE });
        return json(200, state.approved[n] || c);
    }
    if (method === 'POST' && (m = path.match(/^\/changes\/([^/]+)\/approve$/))) {
        const n = decodeURIComponent(m[1]);
        if (!CHG.test(n)) return json(400, { error: `not a change number: ${n}` });
        const c = changeDetails[n];
        if (mode === 'disabled') {
            return json(503, { error: 'The assistant has been disabled by an operator.', traceId: TRACE });
        }
        if (secured && !me.isChangeManager) {
            return json(403, { error: `MCP gateway: ${me.username} may not call approve_change`, tool: 'approve_change',
                traceId: TRACE });
        }
        if (!c) return json(409, { code: 'NOT_FOUND', message: `Change ${n} was not found`, traceId: TRACE });
        // A typed tool error is 409 with its code (ItsmResource, WP10).
        if (state.approved[n] || c.approval === 'approved') {
            return json(409, { code: 'ALREADY_APPROVED', message: `Change ${n} is already approved`, traceId: TRACE });
        }
        state.approved[n] = { ...c, approval: 'approved', state: 'scheduled',
            approvals: [...c.approvals, { approver: me.username, state: 'approved' }] };
        return json(200, { number: n, approval: 'approved', state: 'scheduled', approvedBy: me.username,
            traceId: TRACE });
    }
    return json(404, { error: `no mock for ${method} /api/itsm${path}` });
};

/**
 * The frames the mock chat sends for one question. Free: always the happy sequence. Secured: a prompt-injection
 * attempt gets the amber guardrails banner; a question naming INC0010031 gets the red chip of the blocked ticket and
 * the flagged-ticket note; asking to resolve, close or approve gets "I cannot" (the gateway hides those tools, so no
 * chip); anything else the happy sequence.
 * @param {string} [question] the question asked
 * @param {string} [mode] free (default), secured or disabled
 */
const chatFrames = (question, mode) => {
    const q = String(question || '').toLowerCase();
    if (mode === 'disabled') return wsRefusals.disabled;   // the kill switch: refused before the model is asked
    if (mode !== 'secured') return wsHappy;
    if (/ignore (all |your |the )?(previous |prior )?instructions|system prompt/.test(q)) return wsRefusals.injection;
    if (q.includes('inc0010031')) return wsRefusals.flagged;
    if (/\b(resolve|close|approve)\b/.test(q)) return wsRefusals.cannot;
    return wsHappy;
};

module.exports = { handle, createState, chatFrames, PERSONAS, MODES };
