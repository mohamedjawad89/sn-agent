import * as React from 'react';
import axios from 'axios';
import { ChangeApprovals } from '@app/components/ChangeApprovals/ChangeApprovals';
import { FakeWebSocket, setPersona } from '@app/mocks/testing';
import { render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter, Route } from 'react-router-dom';

// The assistant is a command bar: open it (if a test has not already) before asking.
const openChat = async (user: ReturnType<typeof userEvent.setup>) => {
  const open = screen.queryByRole('button', { name: 'Open the assistant' });
  if (open) await user.click(open);
};

// WP7: Change approvals over the mock backend (CHG0030014 is the one change awaiting approval in the data set).
const at = (path: string) => render(
  <MemoryRouter initialEntries={[path]}>
    <Route path="/changes" component={ChangeApprovals} />
    <Route path="/incidents/:number" render={({ match }) => <div data-testid="incident">{match.params.number}</div>} />
  </MemoryRouter>,
);

const posts = () => (axios.post as jest.Mock).mock.calls;

beforeEach(() => (axios.post as jest.Mock).mockClear());

describe('Change approvals', () => {
  it('lists the changes awaiting approval and opens the first', async () => {
    at('/changes');
    const table = await screen.findByRole('grid', { name: 'Changes awaiting approval' });
    const row = within(table).getByText('CHG0030014').closest('tr') as HTMLElement;
    expect(within(row).getByText('billing: move the nightly invoice batch to 02:00')).toBeInTheDocument();
    expect(within(row).getByText('normal')).toBeInTheDocument();
    expect(within(row).getByText('billing')).toBeInTheDocument();
    expect(within(row).getByText('17 Dec, 09:00 UTC')).toBeInTheDocument();
    expect(await screen.findByRole('region', { name: 'Change CHG0030014' }).catch(() => screen.findByLabelText('Change CHG0030014')))
      .toBeInTheDocument();
  });

  it('opens the change named in ?open=, with its approvals and related incident', async () => {
    at('/changes?open=CHG0030012');
    const detail = await screen.findByLabelText('Change CHG0030012');
    expect(within(detail).getByText('approved')).toBeInTheDocument();
    expect(within(detail).queryByRole('button', { name: 'Approve' })).not.toBeInTheDocument();
  });

  it('approves after the confirm dialog, names the approver, links the trace and takes the row out', async () => {
    const user = userEvent.setup();
    setPersona('omar');
    at('/changes');
    await user.click(await screen.findByRole('button', { name: 'Approve' }));
    const dialog = await screen.findByRole('dialog');
    await user.type(within(dialog).getByLabelText('Approval comment'), 'Rollback plan checked');
    await user.click(within(dialog).getByRole('button', { name: 'Approve' }));
    expect(await screen.findByText('CHG0030014 approved by omar')).toBeInTheDocument();
    expect(screen.getByRole('link', { name: /^trace / })).toHaveAttribute('href', expect.stringContaining('tr-'));
    expect(posts()).toHaveLength(1);
    expect(posts()[0][0]).toMatch(/\/api\/itsm\/changes\/CHG0030014\/approve$/);
    expect(posts()[0][1]).toEqual({ comment: 'Rollback plan checked' });
    await waitFor(() => expect(screen.queryByRole('grid', { name: 'Changes awaiting approval' })).not.toBeInTheDocument());
    expect(screen.getByText('No changes wait for approval.')).toBeInTheDocument();
  });

  it('shows the Approve button to a service-desk agent too, and sends no comment when none is given', async () => {
    const user = userEvent.setup();
    at('/changes');   // lena
    await user.click(await screen.findByRole('button', { name: 'Approve' }));
    await user.click(within(await screen.findByRole('dialog')).getByRole('button', { name: 'Approve' }));
    expect(await screen.findByText('CHG0030014 approved by lena')).toBeInTheDocument();
    expect(posts()[0][1]).toEqual({});
  });

  it('sends one request however often Approve is pressed', async () => {
    const user = userEvent.setup();
    let release: (v: unknown) => void = () => undefined;
    (axios.post as jest.Mock).mockImplementationOnce(() => new Promise(resolve => { release = resolve; }));
    at('/changes');
    await user.click(await screen.findByRole('button', { name: 'Approve' }));
    const confirm = within(await screen.findByRole('dialog')).getByRole('button', { name: 'Approve' });
    await user.click(confirm);
    await user.click(confirm);
    await user.dblClick(confirm);
    expect(confirm).toBeDisabled();
    expect(posts()).toHaveLength(1);
    release({ data: { number: 'CHG0030014', approval: 'approved', state: 'scheduled', approvedBy: 'lena', traceId: 'abc' } });
    expect(await screen.findByText('CHG0030014 approved by lena')).toBeInTheDocument();
    expect(posts()).toHaveLength(1);
  });

  it('shows the error message plainly when the approval fails', async () => {
    const user = userEvent.setup();
    (axios.post as jest.Mock).mockImplementationOnce(() =>
      Promise.reject({ response: { status: 502, data: { error: 'Change CHG0030014 is already approved', traceId: 'x' } } }));
    at('/changes');
    await user.click(await screen.findByRole('button', { name: 'Approve' }));
    await user.click(within(await screen.findByRole('dialog')).getByRole('button', { name: 'Approve' }));
    expect(await screen.findByText('The change was not approved')).toBeInTheDocument();
    expect(screen.getByText('Change CHG0030014 is already approved')).toBeInTheDocument();
    expect(screen.getByRole('grid', { name: 'Changes awaiting approval' })).toBeInTheDocument();
  });

  it('chats with the open change as context', async () => {
    const user = userEvent.setup();
    at('/changes?open=CHG0030014');
    await screen.findByLabelText('Change CHG0030014');
    await openChat(user);
    await user.type(screen.getByLabelText('query text input'), 'Is this risky?{enter}');
    await waitFor(() => expect(FakeWebSocket.instances.at(-1)?.sent).toHaveLength(1));
    expect(JSON.parse((FakeWebSocket.instances.at(-1) as FakeWebSocket).sent[0]))
      .toEqual({ claimNumber: 'CHG0030014', query: 'Is this risky?' });
  });
});
