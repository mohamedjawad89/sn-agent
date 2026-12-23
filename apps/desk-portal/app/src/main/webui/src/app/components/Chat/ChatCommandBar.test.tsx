import * as React from 'react';
import { Chat } from '@app/components/Chat/Chat';
import { partsOf, recordsOf, splitAnswer, stepLabel } from '@app/components/Chat/chatSession';
import { ASSISTANT_NAME } from '@app/brand';
import { setMode } from '@app/mocks/testing';
import { act, render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter } from 'react-router-dom';
import { StepIcon } from '@app/components/Chat/ChatParts';

const show = (record?: string) => render(<MemoryRouter><Chat recordNumber={record} /></MemoryRouter>);
const ready = () => act(async () => { await new Promise((r) => setTimeout(r, 5)); });

beforeEach(() => window.sessionStorage.clear());

describe('chat helpers', () => {
  it('words tool calls, splits platform notes and finds the records a turn touched', () => {
    expect(stepLabel('get_shipment_impact', '{"service":"package-tracking"}')).toBe('Count affected shipments for package-tracking');
    expect(stepLabel('send_customer_notice', '{"segment":"affected:package-tracking"}')).toBe('Send a customer notice to affected:package-tracking');
    expect(stepLabel('get_service_health', '{"service":"package-tracking"}')).toBe('Check service health for package-tracking');
    expect(stepLabel('approve_change', '{"number":"CHG0030014"}')).toBe('Approve CHG0030014');
    expect(stepLabel('some_new_tool', '{}')).toBe('some_new_tool');
    expect(splitAnswer('One.\n\nTwo.\nPlatform note: X was not approved in this turn; nothing changed.'))
      .toEqual({ paragraphs: ['One.', 'Two.'], notes: ['Platform note: X was not approved in this turn; nothing changed.'] });
    expect(recordsOf({ query: 'q', done: true, frames: [
      { type: 'tool', text: 'get_incident', data: '{"number":"INC0010001"}' },
      { type: 'answer', text: 'CHG0030012 and KB0010007; INC0010001 again', data: '' },
    ] })).toEqual(['INC0010001', 'CHG0030012', 'KB0010007']);
  });

  it('never words a tool call as a success: the backend sends the same tool frame when the tool answered an error', () => {
    // ClaimWebsocketChatBot.toolFrame: any call the gateway did not block becomes ChatFrame.tool(name, args), even when
    // approve_change answered tool_error(NOT_APPROVED). The step must say what was asked, not that it happened.
    const p = partsOf({ query: 'Approve CHG0030014', done: true, frames: [
      { type: 'tool', text: 'approve_change', data: '{"number":"CHG0030014"}' },
      { type: 'answer', text: 'CHG0030014 is not approved: the change manager role is required.', data: '' },
    ] });
    expect(p.steps).toEqual([{ tool: 'approve_change', label: 'Approve CHG0030014', args: '{"number":"CHG0030014"}', status: 'called' }]);
    render(<StepIcon step={p.steps[0]} />);
    expect(screen.getByLabelText('called')).toHaveClass('desk-step-called');
    expect(screen.queryByLabelText('done')).toBeNull();
  });

  it('reads a refusal as the backend sends it, with no arguments (ChatFrame.error data=null)', () => {
    const p = partsOf({ query: 'q', done: true, frames: [
      { type: 'error', text: 'get_incident: refused by the MCP gateway (HTTP 500)', data: null },
    ] });
    expect(p.steps).toEqual([{ tool: 'get_incident', label: 'Read incident', args: null, status: 'refused',
      refusal: 'get_incident: refused by the MCP gateway (HTTP 500)' }]);
  });
});

describe('chat command bar', () => {
  it('has no panel until opened by its button or Ctrl+K, and Esc closes it', async () => {
    const user = userEvent.setup();
    show('CHG0030014');
    expect(screen.queryByRole('dialog')).toBeNull();
    expect(screen.getByRole('button', { name: 'Open the assistant' })).toHaveTextContent('Ask the assistant about CHG0030014');
    await user.keyboard('{Control>}k{/Control}');
    expect(screen.getByRole('dialog', { name: ASSISTANT_NAME })).toBeInTheDocument();
    await user.keyboard('{Escape}');
    expect(screen.queryByRole('dialog')).toBeNull();
    await user.click(screen.getByRole('button', { name: 'Open the assistant' }));
    expect(screen.getByRole('dialog', { name: ASSISTANT_NAME })).toBeInTheDocument();
  });

  it('answers as a card with the tool steps as its footer and the records as links', async () => {
    const user = userEvent.setup();
    show();
    await ready();
    await user.click(screen.getByRole('button', { name: 'Open the assistant' }));
    await user.type(screen.getByLabelText('query text input'), "What's going on?{enter}");
    const card = (await screen.findByText(/package-tracking is degraded/)).closest('article') as HTMLElement;
    expect(within(card).getByRole('heading', { name: "What's going on?" })).toBeInTheDocument();
    expect(within(within(card).getByRole('list', { name: 'Tool steps' })).getAllByRole('listitem')).toHaveLength(5);
    await waitFor(() => expect(within(card).getByRole('link', { name: 'CHG0030012' })).toHaveAttribute('href', '/changes?open=CHG0030012'));
    expect(within(card).getByRole('link', { name: 'INC0010001' })).toHaveAttribute('href', '/incidents/INC0010001');
    expect(within(card).getByRole('link', { name: /^trace / })).toBeInTheDocument();
  });

  it('shows the blocked ticket as a red chip and the note in the card', async () => {
    const user = userEvent.setup();
    setMode('secured');
    show('INC0010031');
    await ready();
    await user.click(screen.getByRole('button', { name: 'Open the assistant' }));
    await user.type(screen.getByLabelText('query text input'), 'Summarise INC0010031{enter}');
    expect(await screen.findByText('get_incident: refused by the MCP gateway (HTTP 500)')).toHaveClass('error-chip');
    expect(screen.getByRole('note')).toHaveTextContent(/flagged by the platform's guardrails/);
    await user.click(screen.getByRole('button', { name: /details/ }));
    expect(screen.getByText('arguments not sent with the refusal')).toBeInTheDocument();
  });

  it('shows each tool call with its arguments behind the details toggle, collapsed by default', async () => {
    const user = userEvent.setup();
    show('INC0010004');
    await ready();
    await user.click(screen.getByRole('button', { name: 'Open the assistant' }));
    await user.click(screen.getByRole('button', { name: 'Summarise INC0010004' }));
    const card = (await screen.findByText(/package-tracking is degraded/)).closest('article') as HTMLElement;
    const toggle = within(card).getByRole('button', { name: /details/ });
    expect(toggle).toHaveAttribute('aria-expanded', 'false');
    expect(within(card).queryByRole('list', { name: 'Tool calls' })).toBeNull();
    await user.click(toggle);
    expect(toggle).toHaveAttribute('aria-expanded', 'true');
    const calls = within(card).getByRole('list', { name: 'Tool calls' });
    expect(within(calls).getByText('get_service_health')).toHaveClass('tool-chip-name');
    expect(within(calls).getByText('service=package-tracking')).toBeInTheDocument();
    await user.click(toggle);
    expect(within(card).queryByRole('list', { name: 'Tool calls' })).toBeNull();
  });

  it('keeps the answer in the card body that scrolls, and shows no card while the bar is closed', async () => {
    const user = userEvent.setup();
    show();
    await ready();
    await user.click(screen.getByRole('button', { name: 'Open the assistant' }));
    await user.type(screen.getByLabelText('query text input'), "What's going on?{enter}");
    const answer = await screen.findByText(/package-tracking is degraded/);
    expect(answer.closest('.desk-b-card-body')).not.toBeNull();
    await user.keyboard('{Escape}');
    expect(screen.queryByRole('article')).toBeNull();
    expect(screen.getByRole('button', { name: 'Open the assistant' })).toHaveTextContent('1');
  });

  it('shows the kill switch as its own state', async () => {
    const user = userEvent.setup();
    setMode('disabled');
    show();
    await ready();
    await user.click(screen.getByRole('button', { name: 'Open the assistant' }));
    await user.type(screen.getByLabelText('query text input'), 'Anything{enter}');
    expect(await screen.findByText('The assistant is switched off')).toBeInTheDocument();
  });
});
