// Chat layout A, "copilot drawer": a full-height panel on the right that slides over the page. Compact navy header
// with the open record as a context pill; the person's messages as small right-aligned pills; the assistant's turns as
// flat text with a foldable step timeline; suggested prompts in the empty state; one growing input line.
import * as React from 'react';
import { FontAwesomeIcon } from '@fortawesome/react-fontawesome';
import { faRotateRight, faWandMagicSparkles, faXmark } from '@fortawesome/free-solid-svg-icons';
import {
  AI_DISCLOSURE, Turn, partsOf, suggestionsFor, useChatSession,
} from './chatSession';
import { AgentOff, AnswerText, GuardrailBanner, PromptInput, StepTimeline, TraceLink } from './ChatParts';
import './chat.css';

const OPEN_KEY = 'chat-drawer-open';

const AssistantTurn: React.FunctionComponent<{ turn: Turn; latest: boolean }> = ({ turn, latest }) => {
  const p = partsOf(turn);
  return (
    <div className="bl-a-turn">
      <StepTimeline steps={p.steps} running={!turn.done} defaultOpen={latest} />
      {p.banners.map((b, i) => <GuardrailBanner key={i} frame={b} />)}
      {p.masks.map((m, i) => <div key={i} className="bl-mask"><span className="mask-chip">{m.text}</span></div>)}
      {p.agentOff && <AgentOff />}
      {p.problems.map((t, i) => <div key={i} className="bl-problem">{t}</div>)}
      {p.answers.map((a, i) => <AnswerText key={i} text={a} />)}
      {turn.done && <div className="bl-a-meta"><TraceLink id={p.trace} /></div>}
    </div>
  );
};

export const ChatDrawer: React.FunctionComponent<{ record: string; onTurnComplete?: () => void }> =
  ({ record, onTurnComplete }) => {
    const { turns, isBusy, send, reset } = useChatSession(record, onTurnComplete);
    const [text, setText] = React.useState('');
    const [open, setOpen] = React.useState(() => {
      try { return window.sessionStorage.getItem(OPEN_KEY) !== 'closed'; } catch { return true; }
    });
    const scroller = React.useRef<HTMLDivElement>(null);

    React.useEffect(() => {
      try { window.sessionStorage.setItem(OPEN_KEY, open ? 'open' : 'closed'); } catch { /* private mode */ }
      document.body.classList.toggle('bl-drawer-open', open);
      return () => document.body.classList.remove('bl-drawer-open');
    }, [open]);
    React.useEffect(() => {
      if (scroller.current) scroller.current.scrollTop = scroller.current.scrollHeight;
    }, [turns]);

    const submit = (q: string) => {
      if (send(q)) setText('');
    };

    if (!open) {
      return (
        <button type="button" className="bl-a-launcher" onClick={() => setOpen(true)} aria-label="Open the assistant">
          <FontAwesomeIcon icon={faWandMagicSparkles} /> Ask the assistant
        </button>
      );
    }

    return (
      <aside className="bl-chat bl-a" aria-label="Brightline assistant">
        <header className="bl-a-head">
          <FontAwesomeIcon icon={faWandMagicSparkles} className="bl-a-mark" />
          <span className="bl-a-title">Assistant</span>
          <span className="bl-context-pill" title="The record the assistant is looking at">
            {record || 'Service desk'}
          </span>
          <span className="bl-a-head-actions">
            <button type="button" onClick={reset} aria-label="StartNewChat" title="New conversation">
              <FontAwesomeIcon icon={faRotateRight} />
            </button>
            <button type="button" onClick={() => setOpen(false)} aria-label="Close the assistant" title="Close">
              <FontAwesomeIcon icon={faXmark} />
            </button>
          </span>
        </header>

        <div className="bl-a-body" ref={scroller}>
          {turns.length === 0 && (
            <div className="bl-a-empty">
              <p className="bl-a-empty-title">{record ? `How can I help with ${record}?` : 'How can I help on the desk?'}</p>
              <p className="bl-a-empty-sub">I can read incidents, changes, the service map and the knowledge base, and act within your role.</p>
              <div className="bl-suggestions">
                {suggestionsFor(record).map(s => (
                  <button key={s} type="button" className="bl-suggestion" onClick={() => submit(s)}>{s}</button>
                ))}
              </div>
            </div>
          )}
          {turns.map((t, i) => (
            <React.Fragment key={i}>
              <div className="bl-a-user"><span className="bl-a-user-pill">{t.query}</span></div>
              <AssistantTurn turn={t} latest={i === turns.length - 1} />
            </React.Fragment>
          ))}
        </div>

        <footer className="bl-a-foot">
          <PromptInput value={text} onChange={setText} onSend={() => submit(text)} disabled={isBusy}
            placeholder={record ? `Ask about ${record}…` : 'Ask the assistant…'} />
          <p className="bl-disclosure">{AI_DISCLOSURE}</p>
        </footer>
      </aside>
    );
  };
