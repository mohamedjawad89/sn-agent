// The assistant as a "command bar": no panel. A prompt bar centred at the bottom of the page, opened by its button or
// Ctrl/Cmd+K and closed with Esc; the answers stack above it as cards, one card per turn, with the tool steps as the
// card's footer row (a details toggle shows each tool's name and arguments) and the records the turn touched as
// linked chips. A long answer scrolls inside its card.
import * as React from 'react';
import { Link } from 'react-router-dom';
import { FontAwesomeIcon } from '@fortawesome/react-fontawesome';
import { faChevronDown, faChevronRight, faRotateRight, faWandMagicSparkles, faXmark } from '@fortawesome/free-solid-svg-icons';
import {
  AI_DISCLOSURE, Step, Turn, partsOf, prettyArgs, recordHref, recordsOf, suggestionsFor, useChatSession,
} from './chatSession';
import { AgentOff, AnswerText, GuardrailBanner, PromptInput, StepIcon, TraceLink } from './ChatParts';
import { ASSISTANT_NAME } from '@app/brand';
import './chat.css';

const OPEN_KEY = 'chat-bar-open';
let cardSeq = 0;

/** A step's arguments for the details list; the platform sends none with a refusal, so say so instead of guessing. */
const argsText = (s: Step) => {
  if (s.args && s.args !== '{}') return prettyArgs(s.args);
  return s.status === 'refused' ? 'arguments not sent with the refusal' : 'no arguments';
};
const isMac = typeof navigator !== 'undefined' && /Mac/.test(navigator.platform || '');

const TurnCard: React.FunctionComponent<{ turn: Turn }> = ({ turn }) => {
  const p = partsOf(turn);
  const records = turn.done ? recordsOf(turn) : [];
  const [details, setDetails] = React.useState(false);
  const [detailsId] = React.useState(() => `desk-tool-calls-${++cardSeq}`);
  return (
    <article className="desk-b-card">
      <h3 className="desk-b-question">{turn.query}</h3>
      <div className="desk-b-card-body">
        {p.banners.map((b, i) => <GuardrailBanner key={i} frame={b} />)}
        {p.masks.map((m, i) => <div key={i} className="desk-mask"><span className="mask-chip">{m.text}</span></div>)}
        {p.agentOff && <AgentOff />}
        {p.problems.map((t, i) => <div key={i} className="desk-problem">{t}</div>)}
        {p.answers.map((a, i) => <AnswerText key={i} text={a} />)}
        {!turn.done && <p className="desk-b-working">Working<span className="desk-dots" aria-hidden="true"><i /><i /><i /></span></p>}
        {p.steps.some(s => s.refusal) && (
          <div className="desk-b-refusals">
            {p.steps.filter(s => s.refusal).map((s, i) => <span key={i} className="error-chip">{s.refusal}</span>)}
          </div>
        )}
      </div>
      {(p.steps.length > 0 || records.length > 0 || p.trace) && (
        <footer className="desk-b-card-foot">
          {p.steps.length > 0 && (
            <>
              <button type="button" className="desk-b-details-toggle" aria-expanded={details} aria-controls={detailsId}
                onClick={() => setDetails(!details)} title={details ? 'Hide the tool calls' : 'Show the tool calls (what the assistant asked for; the answer says what came of it)'}>
                <FontAwesomeIcon icon={details ? faChevronDown : faChevronRight} /> details
              </button>
              <ul className="desk-b-steps" aria-label="Tool steps">
                {p.steps.map((s, i) => (
                  <li key={i} className={`desk-b-step desk-b-step-${s.status}`}>
                    <StepIcon step={s} /> {s.label}
                  </li>
                ))}
              </ul>
            </>
          )}
          <div className="desk-b-foot-right">
            {records.map(n => {
              const href = recordHref(n);
              return href
                ? <Link key={n} to={href} className="desk-record-chip">{n}</Link>
                : <span key={n} className="desk-record-chip desk-record-chip-plain">{n}</span>;
            })}
            <TraceLink id={p.trace} />
          </div>
          {p.steps.length > 0 && details && (
            <ol id={detailsId} className="desk-b-details" aria-label="Tool calls">
              {p.steps.map((s, i) => (
                <li key={i} className={`desk-b-detail desk-b-step-${s.status}`}>
                  <StepIcon step={s} />
                  <code className="tool-chip-name">{s.tool}</code>
                  <code className="desk-b-args">{argsText(s)}</code>
                </li>
              ))}
            </ol>
          )}
        </footer>
      )}
    </article>
  );
};

export const ChatCommandBar: React.FunctionComponent<{ record: string; onTurnComplete?: () => void }> =
  ({ record, onTurnComplete }) => {
    const { turns, isBusy, send, reset } = useChatSession(record, onTurnComplete);
    const [text, setText] = React.useState('');
    const [open, setOpen] = React.useState(() => {
      try { return window.sessionStorage.getItem(OPEN_KEY) === 'open'; } catch { return false; }
    });
    const input = React.useRef<HTMLTextAreaElement>(null);
    const stack = React.useRef<HTMLDivElement>(null);

    React.useEffect(() => {
      try { window.sessionStorage.setItem(OPEN_KEY, open ? 'open' : 'closed'); } catch { /* private mode */ }
      if (open) input.current?.focus();
    }, [open]);
    React.useEffect(() => {
      const onKey = (e: KeyboardEvent) => {
        if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 'k') {
          e.preventDefault();
          setOpen(true);
        } else if (e.key === 'Escape') {
          setOpen(false);
        }
      };
      window.addEventListener('keydown', onKey);
      return () => window.removeEventListener('keydown', onKey);
    }, []);
    React.useEffect(() => {
      if (stack.current) stack.current.scrollTop = stack.current.scrollHeight;
    }, [turns, open]);

    const submit = (q: string) => {
      if (send(q)) setText('');
    };

    if (!open) {
      return (
        <button type="button" className="desk-b-launcher" onClick={() => setOpen(true)} aria-label="Open the assistant">
          <FontAwesomeIcon icon={faWandMagicSparkles} />
          <span>Ask the assistant{record ? ` about ${record}` : ''}</span>
          <kbd>{isMac ? '⌘' : 'Ctrl'} K</kbd>
          {turns.length > 0 && <span className="desk-b-count">{turns.length}</span>}
        </button>
      );
    }

    return (
      <div className="desk-chat desk-b" role="dialog" aria-label={ASSISTANT_NAME}>
        <div className="desk-b-scrim" onClick={() => setOpen(false)} />
        <div className="desk-b-column">
          <div className="desk-b-stack" ref={stack}>
            {turns.length === 0 && (
              <div className="desk-b-empty">
                <p>{record ? `Ask about ${record}, or anything on the desk.` : 'Ask anything on the desk.'}</p>
                <div className="desk-suggestions">
                  {suggestionsFor(record).map(s => (
                    <button key={s} type="button" className="desk-suggestion" onClick={() => submit(s)}>{s}</button>
                  ))}
                </div>
              </div>
            )}
            {turns.map((t, i) => <TurnCard key={i} turn={t} />)}
          </div>
          <div className="desk-b-bar">
            <FontAwesomeIcon icon={faWandMagicSparkles} className="desk-b-mark" />
            {record && <span className="desk-context-pill">{record}</span>}
            <PromptInput value={text} onChange={setText} onSend={() => submit(text)} disabled={isBusy}
              placeholder="Ask the assistant…" inputRef={input} />
            <button type="button" className="desk-b-icon" onClick={reset} aria-label="StartNewChat" title="New conversation">
              <FontAwesomeIcon icon={faRotateRight} />
            </button>
            <button type="button" className="desk-b-icon" onClick={() => setOpen(false)} aria-label="Close the assistant" title="Close (Esc)">
              <FontAwesomeIcon icon={faXmark} />
            </button>
          </div>
          <p className="desk-disclosure desk-b-disclosure">{AI_DISCLOSURE} <span>Esc to close</span></p>
        </div>
      </div>
    );
  };
