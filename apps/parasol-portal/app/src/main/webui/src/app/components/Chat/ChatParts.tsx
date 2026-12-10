// Pieces of the assistant's card: the step icon, the answer with the platform's notes, the guardrails banner, the
// kill-switch state, the trace link and the growing input.
import * as React from 'react';
import { mlflowTraceUrl } from '@app/config';
import { FontAwesomeIcon } from '@fortawesome/react-fontawesome';
import {
  faArrowUp, faPowerOff, faShieldHalved, faWrench, faXmark,
} from '@fortawesome/free-solid-svg-icons';
import { Frame, Step, splitAnswer } from './chatSession';

/** A neutral wrench for a call that ran (its outcome is in the answer), a red cross for one the gateway refused. */
export const StepIcon: React.FunctionComponent<{ step: Step }> = ({ step }) => (
  <span className={`desk-step-icon desk-step-${step.status}`} aria-label={step.status === 'called' ? 'called' : 'refused'}>
    <FontAwesomeIcon icon={step.status === 'called' ? faWrench : faXmark} />
  </span>
);

/** The answer as flat text; "Platform note: ..." lines become the platform's own callouts after it. */
export const AnswerText: React.FunctionComponent<{ text: string }> = ({ text }) => {
  const { paragraphs, notes } = splitAnswer(text);
  return (
    <div className="desk-answer">
      {paragraphs.map((p, i) => <p key={i} className="desk-answer-p">{p}</p>)}
      {notes.map((n, i) => (
        <div key={`n${i}`} className="desk-platform-note" role="note">
          <FontAwesomeIcon icon={faShieldHalved} /> <span>{n}</span>
        </div>
      ))}
    </div>
  );
};

export const GuardrailBanner: React.FunctionComponent<{ frame: Frame }> = ({ frame }) => (
  <div className="desk-guardrail">
    <FontAwesomeIcon icon={faShieldHalved} className="desk-guardrail-icon" />
    <span className="guardrail-banner">Guardrails: {frame.text}{frame.data ? ` (${frame.data})` : ''}</span>
  </div>
);

export const AgentOff: React.FunctionComponent = () => (
  <div className="desk-agent-off" role="status">
    <FontAwesomeIcon icon={faPowerOff} />
    <div>
      <strong>The assistant is switched off</strong>
      <span>This assistant has been disabled by an operator. The desk itself still works.</span>
    </div>
  </div>
);

export const TraceLink: React.FunctionComponent<{ id?: string }> = ({ id }) => (id ? (
  <a className="desk-trace" href={mlflowTraceUrl(id)} target="_blank" rel="noreferrer" title="Open this turn in MLflow">
    trace {id.slice(0, 8)}
  </a>
) : null);

/** A one-line input that grows with its text; Enter sends, Shift+Enter breaks the line. */
export const PromptInput: React.FunctionComponent<{
  value: string; onChange: (v: string) => void; onSend: () => void; disabled: boolean; placeholder: string;
  autoFocus?: boolean; inputRef?: React.RefObject<HTMLTextAreaElement>;
}> = ({ value, onChange, onSend, disabled, placeholder, autoFocus, inputRef }) => {
  const own = React.useRef<HTMLTextAreaElement>(null);
  const ref = inputRef || own;
  React.useEffect(() => {
    const el = ref.current;
    if (el) {
      el.style.height = 'auto';
      el.style.height = `${Math.min(el.scrollHeight, 140)}px`;
    }
  }, [value]);
  return (
    <div className="desk-prompt">
      <textarea ref={ref} className="desk-prompt-input" rows={1} value={value} placeholder={placeholder}
        aria-label="query text input" disabled={disabled} autoFocus={autoFocus}
        onChange={e => onChange(e.target.value)}
        onKeyDown={e => {
          if (e.key === 'Enter' && !e.shiftKey) {
            e.preventDefault();
            onSend();
          }
        }} />
      <button type="button" className="desk-send" aria-label="SendQuery" onClick={onSend} disabled={disabled || !value.trim()}>
        <FontAwesomeIcon icon={faArrowUp} />
      </button>
    </div>
  );
};
