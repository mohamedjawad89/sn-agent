// Test helpers over the mock backend (WP4): the persona the mocked axios answers as, and a fake WebSocket
// that replays the mock chat sequence for every message sent.

type Frame = { type: string; text: string; data: string };

const g = globalThis as unknown as { __mockPersona?: string; __mockMode?: string };

export const setPersona = (persona: 'lena' | 'omar'): void => {
    g.__mockPersona = persona;
};

export const persona = (): string => g.__mockPersona || 'lena';

/** The mock backend's mode (WP10): free (default), secured (R2 refusals) or disabled (agent switched off). */
export const setMode = (mode: 'free' | 'secured' | 'disabled'): void => {
    g.__mockMode = mode;
};

export const mode = (): string => g.__mockMode || 'free';

export class FakeWebSocket {
    static readonly CONNECTING = 0;
    static readonly OPEN = 1;
    static readonly CLOSING = 2;
    static readonly CLOSED = 3;
    static instances: FakeWebSocket[] = [];
    static frames: (message: string) => Frame[] = () => [];

    readonly url: string;
    readyState = FakeWebSocket.CONNECTING;
    sent: string[] = [];
    onopen: ((e: unknown) => void) | null = null;
    onclose: ((e: { code: number; reason: string }) => void) | null = null;
    onmessage: ((e: { data: string }) => void) | null = null;
    onerror: ((e: unknown) => void) | null = null;

    constructor(url: string) {
        this.url = url;
        FakeWebSocket.instances.push(this);
        setTimeout(() => {
            this.readyState = FakeWebSocket.OPEN;
            if (this.onopen) this.onopen({});
        }, 0);
    }

    send(message: string): void {
        this.sent.push(message);
        FakeWebSocket.frames(message).forEach((frame, i) => setTimeout(() => {
            if (this.readyState === FakeWebSocket.OPEN && this.onmessage) this.onmessage({ data: JSON.stringify(frame) });
        }, i + 1));
    }

    close(): void {
        this.readyState = FakeWebSocket.CLOSED;
        if (this.onclose) this.onclose({ code: 1000, reason: '' });
    }
}
