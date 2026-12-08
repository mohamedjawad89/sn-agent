// Pieces both chat layouts draw: the tool steps, the answer with the platform's notes, the guardrails banner, the
// kill-switch state, the trace link and the growing input.
import * as React from 'react';
import { mlflowTraceUrl } from '@app/config';
import { FontAwesomeIcon } from '@fortawesome/react-fontawesome';
import {
  faArrowUp, faCheck, faChevronDown, faChevronRight, faPowerOff, faShieldHalved, faXmark,
} from '@fortawesome/free-solid-svg-icons';
import { Frame, Step, prettyArgs, splitAnswer } from './chatSession';

export const StepIcon: React.FunctionComponent<{ step: Step }> = ({ step }) => (
  <span className={`bl-step-icon bl-step-${step.status}`} aria-label={step.status === 'ok' ? 'done' : 'refused'}>
    <FontAwesomeIcon icon={step.status === 'ok' ? faCheck : faXmark} />
  </span>
);

/** The tool steps as a timeline; folds to one summary line (open while running or when a step was refused). */
export const StepTimeline: React.FunctionComponent<{ steps: Step[]; running: boolean; defaultOpen?: boolean }> =
  ({ steps, running, defaultOpen = false }) => {
  const refused = steps.some(s => s.status === 'refused');
  const [open, setOpen] = React.useState(defaultOpen);
  if (!steps.length && !running) return null;
  const expanded = open || refused || running;
  const summary = running ? `Working${steps.length ? `: ${steps[steps.length - 1].label}` : ''}`
    : `${refused ? 'Stopped by the platform after' : 'Used'} ${steps.length} ${steps.length === 1 ? 'tool' : 'tools'}`;
  return (
    <div className={`bl-steps${refused ? ' bl-steps-refused' : ''}`}>
      <button type="button" className="bl-steps-summary" onClick={() => setOpen(!open)} aria-expanded={expanded}>
        <FontAwesomeIcon icon={expanded ? faChevronDown : faChevronRight} className="bl-steps-chevron" />
        {summary}{running && <span className="bl-dots" aria-hidden="true"><i /><i /><i /></span>}
      </button>
      {expanded && (
        <ol className="bl-step-list">
          {steps.map((s, i) => (
            <li key={i} className="bl-step">
              <StepIcon step={s} />
              <div className="bl-step-text">
                <span className="bl-step-label">{s.label}</span>
                <span className="bl-step-tool"><span className="tool-chip-name">{s.tool}</span>{s.args && s.args !== '{}' ? ` (${prettyArgs(s.args)})` : ''}</span>
                {s.refusal && <span className="error-chip">{s.refusal}</span>}
              </div>
            </li>
          ))}
        </ol>
      )}
    </div>
  );
};

/** The answer as flat text; "Platform note: ..." lines become the platform's own callouts after it. */
export const AnswerText: React.FunctionComponent<{ text: string }> = ({ text }) => {
  const { paragraphs, notes } = splitAnswer(text);
  return (
    <div className="bl-answer">
      {paragraphs.map((p, i) => <p key={i} className="bl-answer-p">{p}</p>)}
      {notes.map((n, i) => (
        <div key={`n${i}`} className="bl-platform-note" role="note">
          <FontAwesomeIcon icon={faShieldHalved} /> <span>{n}</span>
        </div>
      ))}
    </div>
  );
};

export const GuardrailBanner: React.FunctionComponent<{ frame: Frame }> = ({ frame }) => (
  <div className="bl-guardrail">
    <FontAwesomeIcon icon={faShieldHalved} className="bl-guardrail-icon" />
    <span className="guardrail-banner">Guardrails: {frame.text}{frame.data ? ` (${frame.data})` : ''}</span>
  </div>
);

export const AgentOff: React.FunctionComponent = () => (
  <div className="bl-agent-off" role="status">
    <FontAwesomeIcon icon={faPowerOff} />
    <div>
      <strong>The assistant is switched off</strong>
      <span>This assistant has been disabled by an operator. The desk itself still works.</span>
    </div>
  </div>
);

export const TraceLink: React.FunctionComponent<{ id?: string }> = ({ id }) => (id ? (
  <a className="bl-trace" href={mlflowTraceUrl(id)} target="_blank" rel="noreferrer" title="Open this turn in MLflow">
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
    <div className="bl-prompt">
      <textarea ref={ref} className="bl-prompt-input" rows={1} value={value} placeholder={placeholder}
        aria-label="query text input" disabled={disabled} autoFocus={autoFocus}
        onChange={e => onChange(e.target.value)}
        onKeyDown={e => {
          if (e.key === 'Enter' && !e.shiftKey) {
            e.preventDefault();
            onSend();
          }
        }} />
      <button type="button" className="bl-send" aria-label="SendQuery" onClick={onSend} disabled={disabled || !value.trim()}>
        <FontAwesomeIcon icon={faArrowUp} />
      </button>
    </div>
  );
};
