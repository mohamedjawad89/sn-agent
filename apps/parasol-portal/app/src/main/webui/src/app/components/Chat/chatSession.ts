// The assistant's conversation, shared by both chat layouts (A: drawer, B: command bar). One WebSocket per mounted
// chat; frames from the backend (ClaimWebsocketChatBot) are appended to the current turn until "done".
import * as React from 'react';
import axios from 'axios';
import config, { itsmApi } from '@app/config';

export interface Frame {
  type: string;
  text: string;
  data: string;
}

export interface Turn {
  query: string;
  frames: Frame[];
  done: boolean;
}

export interface Me {
  name?: string;
  username?: string;
}

export const useChatSession = (record: string, onTurnComplete?: () => void) => {
  const [turns, setTurns] = React.useState<Turn[]>([]);
  const [isBusy, setIsBusy] = React.useState(false);
  const [me, setMe] = React.useState<Me>({});
  const connection = React.useRef<WebSocket | null>(null);
  const completed = React.useRef(onTurnComplete);
  completed.current = onTurnComplete;

  React.useEffect(() => {
    axios.get(itsmApi('/me')).then(r => setMe(r.data || {})).catch(() => setMe({}));
  }, []);

  React.useEffect(() => {
    const wsUrl = config.backend_api_url.replace(/http/, 'ws').replace(/\/api$/, '/ws');
    const ws = new WebSocket(wsUrl + '/query');
    ws.onmessage = (event) => {
      const frame: Frame = JSON.parse(event.data);
      if (frame.type === 'done') {
        setIsBusy(false);
        setTurns(prev => prev.length ? [...prev.slice(0, -1), { ...prev[prev.length - 1], done: true }] : prev);
        completed.current && completed.current();
        return;
      }
      setTurns(prev => {
        if (prev.length === 0) return prev;
        const last = prev[prev.length - 1];
        return [...prev.slice(0, -1), { ...last, frames: [...last.frames, frame] }];
      });
    };
    connection.current = ws;
    return () => ws.close();
  }, []);

  const send = (query: string) => {
    const q = query.trim();
    if (connection.current?.readyState !== WebSocket.OPEN || !q || isBusy) return false;
    setTurns(prev => [...prev, { query: q, frames: [], done: false }]);
    setIsBusy(true);
    // The wire field stays claimNumber (ClaimWebsocketChatBot reads it); it carries the record number.
    connection.current.send(JSON.stringify({ claimNumber: record, query: q }));
    return true;
  };

  const reset = () => {
    setTurns([]);
    setIsBusy(false);
  };

  return { turns, isBusy, me, send, reset };
};

/** A tool's JSON args as an object ({} when not JSON). */
export const argsOf = (data: string): Record<string, unknown> => {
  try {
    const o = JSON.parse(data || '{}');
    return o && typeof o === 'object' ? o : {};
  } catch {
    return {};
  }
};

/** {"number":"INC0010004"} -> number=INC0010004 */
export const prettyArgs = (data: string): string =>
  Object.entries(argsOf(data)).map(([k, v]) => `${k}=${typeof v === 'string' ? v : JSON.stringify(v)}`).join(', ');

/** What a tool call did, in words ("Checked service health"). */
export const stepLabel = (tool: string, data: string): string => {
  const a = argsOf(data);
  const n = typeof a.number === 'string' ? ` ${a.number}` : '';
  const on = (k: string) => (typeof a[k] === 'string' ? ` for ${a[k]}` : '');
  switch (tool) {
    case 'get_service_health': return `Checked service health${on('service')}`;
    case 'list_recent_changes': return `Looked up recent changes${on('service')}`;
    case 'search_incidents': return `Searched incidents${on('service')}`;
    case 'get_incident': return `Read incident${n}`;
    case 'add_work_note': return `Added a work note to${n || ' a record'}`;
    case 'resolve_incident': return `Resolved${n || ' an incident'}`;
    case 'create_incident': return 'Opened an incident';
    case 'search_knowledge': return 'Searched the knowledge base';
    case 'get_article': return `Read article${n}`;
    case 'get_change': return `Read change${n}`;
    case 'create_change_request': return 'Drafted a change request';
    case 'approve_change': return `Approved${n || ' a change'}`;
    case 'start_change_implementation': return `Started implementing${n || ' a change'}`;
    case 'get_ci': return `Looked up ${typeof a.name === 'string' ? a.name : 'a service'} in the service map`;
    case 'get_ci_relationships': return `Mapped what ${typeof a.name === 'string' ? a.name : 'the service'} touches`;
    default: return tool;
  }
};

export type StepStatus = 'ok' | 'refused';

export interface Step {
  tool: string;
  label: string;
  args: string;
  status: StepStatus;
  /** The refusal as the platform worded it (error frames), shown in the red chip. */
  refusal?: string;
}

/** The kill switch's answer (AgentService.AGENT_DISABLED). */
export const isAgentOff = (f: Frame) => f.type === 'error' && /disabled by an operator/i.test(f.text);

/** A turn's frames sorted into what the layouts show. */
export const partsOf = (turn: Turn) => {
  const steps: Step[] = [];
  const answers: string[] = [];
  const banners: Frame[] = [];
  const masks: Frame[] = [];
  const problems: string[] = [];
  let trace: string | undefined;
  let agentOff = false;
  for (const f of turn.frames) {
    if (f.type === 'tool') {
      steps.push({ tool: f.text, label: stepLabel(f.text, f.data), args: f.data, status: 'ok' });
    } else if (f.type === 'error' && isAgentOff(f)) {
      agentOff = true;
    } else if (f.type === 'error' && /^[a-z_]+: /.test(f.text)) {
      const tool = f.text.slice(0, f.text.indexOf(':'));
      steps.push({ tool, label: stepLabel(tool, f.data), args: f.data, status: 'refused', refusal: f.text });
    } else if (f.type === 'error') {
      problems.push(f.text);
    } else if (f.type === 'answer') {
      answers.push(f.text);
    } else if (f.type === 'guardrail') {
      banners.push(f);
    } else if (f.type === 'mask') {
      masks.push(f);
    } else if (f.type === 'trace') {
      trace = f.text;
    }
  }
  return { steps, answers, banners, masks, problems, trace, agentOff };
};

/** An answer split into its paragraphs and the platform's notes (lines "Platform note: ..."). */
export const splitAnswer = (text: string) => {
  const paragraphs: string[] = [];
  const notes: string[] = [];
  for (const block of text.split(/\n{2,}/)) {
    const lines = block.split('\n');
    const kept = lines.filter(l => {
      if (/^Platform note:/.test(l.trim())) {
        notes.push(l.trim());
        return false;
      }
      return true;
    });
    if (kept.join('').trim()) paragraphs.push(kept.join('\n'));
  }
  return { paragraphs, notes };
};

/** The records a turn touched (its answer and tool arguments), in order of first mention. */
export const recordsOf = (turn: Turn): string[] => {
  const seen: string[] = [];
  const text = turn.frames.filter(f => f.type !== 'trace').map(f => `${f.text} ${f.data}`).join(' ');
  for (const m of text.match(/\b(?:INC|CHG|KB)\d{7}\b/g) || []) {
    if (!seen.includes(m)) seen.push(m);
  }
  return seen;
};

/** Where a record opens in the portal (articles have no screen). */
export const recordHref = (n: string): string | undefined =>
  n.startsWith('INC') ? `/incidents/${n}` : n.startsWith('CHG') ? `/changes?open=${n}` : undefined;

/** Suggested first questions for the page the chat sits on. */
export const suggestionsFor = (record: string): string[] => {
  if (record.startsWith('INC')) {
    return [`Summarise ${record}`, 'What changed on this service recently?', 'Are there duplicates of this incident?'];
  }
  if (record.startsWith('CHG')) {
    return [`What does ${record} touch?`, 'Is it safe to approve this change?', 'Which incidents relate to it?'];
  }
  return ["Parcel tracking is failing for customers, what's going on?", 'Which P1 incidents are open?',
    'What changed in the last 24 hours?'];
};

/** Which layout to show: ?chat=a|b on any page (kept for the session) while the human chooses; default A. */
export const chatVariant = (): 'a' | 'b' => {
  try {
    const q = new URLSearchParams(window.location.search).get('chat');
    if (q === 'a' || q === 'b') {
      window.sessionStorage.setItem('chat-variant', q);
      return q;
    }
    return window.sessionStorage.getItem('chat-variant') === 'b' ? 'b' : 'a';
  } catch {
    return 'a';
  }
};

export const AI_DISCLOSURE = 'AI-generated answers can be wrong. Check before you act.';
