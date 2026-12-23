// Jest setup (WP4): every test sees the mock backend. axios answers /api/itsm/* from mockBackend.js as the
// current persona (setPersona, default lena); window.WebSocket replays the mock chat sequence.
import '@testing-library/jest-dom';
import { FakeWebSocket, setMode, setPersona } from './testing';

jest.mock('axios', () => {
    // eslint-disable-next-line @typescript-eslint/no-var-requires
    const backend = jest.requireActual('./mockBackend.js');
    const holder = { state: backend.createState() };
    const call = (method: string, url: string, data?: unknown, params?: Record<string, unknown>) => {
        const u = new URL(url, 'http://localhost');
        Object.entries(params || {}).forEach(([k, v]) => v !== undefined && v !== '' && u.searchParams.set(k, String(v)));
        const p = u.pathname.startsWith('/api/itsm') ? u.pathname.slice('/api/itsm'.length) : null;
        const out = p === null ? { status: 404, body: { error: `no mock for ${url}` } }
            : backend.handle(method, p, Object.fromEntries(u.searchParams), data || {},
                (globalThis as unknown as { __mockPersona?: string }).__mockPersona || 'lena', holder.state,
                (globalThis as unknown as { __mockMode?: string }).__mockMode || 'free');
        if (out.status < 400) return Promise.resolve({ status: out.status, data: out.body });
        return Promise.reject(Object.assign(new Error(`Request failed with status code ${out.status}`),
            { isAxiosError: true, response: { status: out.status, data: out.body } }));
    };
    const axios = {
        get: jest.fn((url: string, cfg?: { params?: Record<string, unknown> }) => call('GET', url, undefined, cfg?.params)),
        post: jest.fn((url: string, data?: unknown) => call('POST', url, data)),
        isAxiosError: (e: { isAxiosError?: boolean }) => !!(e && e.isAxiosError),
        resetMock: () => { holder.state = backend.createState(); },
    };
    return { __esModule: true, default: axios, ...axios };
});

// eslint-disable-next-line @typescript-eslint/no-var-requires
const backend = require('./mockBackend.js');
FakeWebSocket.frames = (message: string) => {
    let question = '';
    try { question = JSON.parse(message).query; } catch { /* not JSON: no question */ }
    return backend.chatFrames(question, (globalThis as unknown as { __mockMode?: string }).__mockMode || 'free');
};
(window as unknown as { WebSocket: unknown }).WebSocket = FakeWebSocket;

beforeEach(() => {
    setPersona('lena');
    setMode('free');
    FakeWebSocket.instances = [];
    // eslint-disable-next-line @typescript-eslint/no-var-requires
    require('axios').default.resetMock();
});
