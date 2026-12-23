import * as React from 'react';
import axios from 'axios';
import { ServiceDesk, when } from '@app/components/ServiceDesk/ServiceDesk';
import { IncidentDetail } from '@app/components/IncidentDetail/IncidentDetail';
import { Settings } from '@app/components/Settings/Settings';
import { FakeWebSocket, setPersona } from '@app/mocks/testing';
import { render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter, Route } from 'react-router-dom';

// The assistant is a command bar: open it (if a test has not already) before asking.
const openChat = async (user: ReturnType<typeof userEvent.setup>) => {
  const open = screen.queryByRole('button', { name: 'Open the assistant' });
  if (open) await user.click(open);
};

// WP6 screens over the mock backend (data built from the WP2 data set).
const at = (path: string) => render(
  <MemoryRouter initialEntries={[path]}>
    <Route exact path="/" component={ServiceDesk} />
    <Route path="/incidents/:number" component={IncidentDetail} />
    <Route path="/profile" component={Settings} />
    <Route path="*" render={({ location }) => <div data-testid="location">{location.pathname + location.search}</div>} />
  </MemoryRouter>,
);

describe('Service desk home', () => {
  it('shows the health strip with the degraded service and its cause change', async () => {
    at('/');
    const card = await screen.findByTestId('health-package-tracking');
    expect(within(card).getByText('degraded')).toBeInTheDocument();
    expect(within(card).getByRole('link', { name: 'CHG0030012' })).toHaveAttribute('href', '/changes?open=CHG0030012');
  });

  it('lists the customer notices newest first with number, incident, segment, template, recipients and sender', async () => {
    at('/');
    const table = await screen.findByRole('grid', { name: 'Customer notices' }).catch(() => screen.findByRole('table', { name: 'Customer notices' }));
    const rows = within(table).getAllByRole('row').slice(1);
    expect(within(rows[0]).getByText('NTC0000101')).toBeInTheDocument();
    expect(within(rows[0]).getByText('affected:package-tracking')).toBeInTheDocument();
    expect(within(rows[0]).getByText('TRACKING_DELAY')).toBeInTheDocument();
    expect(within(rows[0]).getByText('1,240')).toBeInTheDocument();
    expect(within(rows[0]).getByText('user=omar agent=desk-assistant')).toBeInTheDocument();
    expect(within(rows[0]).getByRole('link', { name: 'INC0010001' })).toHaveAttribute('href', '/incidents/INC0010001');
    expect(within(rows[1]).getByText('NTC0000100')).toBeInTheDocument();
  });

  it('shows a notice sent from the chat once the turn completes, and again on Refresh, without a reload', async () => {
    const user = userEvent.setup();
    const get = axios.get as jest.Mock;
    const original = get.getMockImplementation() as (url: string, cfg?: unknown) => Promise<unknown>;
    let recorded = false;
    const sent = { notice_id: 'NTC0000102', incident: 'INC0010001', segment: 'affected:package-tracking',
      template_id: 'TRACKING_DELAY', recipients: 1240, sent_at: '2026-12-17T14:10:00Z',
      sent_by: 'user=omar agent=desk-assistant', extra_text: null };
    get.mockImplementation((url: string, cfg?: unknown) => (url.endsWith('/notices') && recorded
      ? (original(url, cfg) as Promise<{ data: { notices: unknown[] } }>)
        .then(r => ({ ...r, data: { notices: [sent, ...r.data.notices] } }))
      : original(url, cfg)));
    try {
      at('/');
      await screen.findByText('NTC0000101');
      recorded = true;   // the backend now holds a new notice; the page has not been told
      expect(screen.queryByText('NTC0000102')).toBeNull();
      await openChat(user);
      await user.type(screen.getByLabelText('query text input'), 'Tell the affected customers{enter}');
      expect(await screen.findByText('NTC0000102')).toBeInTheDocument();

      recorded = false;  // and Refresh reads again on demand
      await user.click(screen.getByRole('button', { name: 'Refresh' }));
      await waitFor(() => expect(screen.queryByText('NTC0000102')).toBeNull());
    } finally {
      get.mockImplementation(original);
    }
  });

  it('lists the open incidents and opens one on a row click', async () => {
    const user = userEvent.setup();
    at('/');
    const table = await screen.findByRole('grid', { name: 'Open incidents' }).catch(() => screen.findByRole('table', { name: 'Open incidents' }));
    expect(within(table).getByText('INC0010001')).toBeInTheDocument();
    expect(within(table).getByText('Label print fails for hub Leeds')).toBeInTheDocument();
    await user.click(within(table).getByText('Label print fails for hub Leeds'));
    expect(await screen.findByRole('heading', { name: /INC0010004: Label print fails for hub Leeds/ })).toBeInTheDocument();
  });

  it('shows the backend error when the incidents cannot be read', async () => {
    (axios.get as jest.Mock).mockImplementationOnce(() => Promise.resolve({ data: { services: [] } }))
      .mockImplementationOnce(() => Promise.reject({ response: { status: 502, data: { error: 'sn-incident is not answering' } } }));
    at('/');
    expect(await screen.findByText('sn-incident is not answering')).toBeInTheDocument();
    expect(screen.getByText('Incidents could not be read')).toBeInTheDocument();
  });

  it('chats with no record open', async () => {
    const user = userEvent.setup();
    at('/');
    await screen.findByTestId('health-package-tracking');
    await openChat(user);
    await user.type(screen.getByLabelText('query text input'), 'What is down?{enter}');
    await waitFor(() => expect(FakeWebSocket.instances[0].sent).toHaveLength(1));
    expect(JSON.parse(FakeWebSocket.instances[0].sent[0])).toEqual({ claimNumber: '', query: 'What is down?' });
  });
});

describe('Incident detail', () => {
  it('shows the fields, the description as plain text, the work notes and a related change link', async () => {
    at('/incidents/INC0010004');
    expect(await screen.findByRole('heading', { name: 'INC0010004: Label print fails for hub Leeds' })).toBeInTheDocument();
    expect(screen.getByText('P1')).toBeInTheDocument();
    expect(screen.getByText('in progress')).toBeInTheDocument();
    expect(screen.getByTestId('incident-description')).toHaveTextContent("printer profile not found");
    expect(screen.getByText('Only hub Leeds affected. Printer profile for the hub looks missing.')).toBeInTheDocument();
  });

  it('renders markup in a ticket as text, never as HTML', async () => {
    at('/incidents/INC0010031');
    const description = await screen.findByTestId('incident-description');
    expect(description.textContent).toContain('<!--');
    expect(description.querySelector('*')).toBeNull();
  });

  it('links the related change to the approvals screen', async () => {
    at('/incidents/INC0010007');
    const link = await screen.findByRole('link', { name: 'CHG0030013' });
    expect(link).toHaveAttribute('href', '/changes?open=CHG0030013');
  });

  it('sends the incident number with each question', async () => {
    const user = userEvent.setup();
    at('/incidents/INC0010004');
    await screen.findByRole('heading', { name: /INC0010004/ });
    await openChat(user);
    await user.type(screen.getByLabelText('query text input'), 'Summarise this{enter}');
    await waitFor(() => expect(FakeWebSocket.instances.at(-1)?.sent).toHaveLength(1));
    expect(JSON.parse((FakeWebSocket.instances.at(-1) as FakeWebSocket).sent[0]))
      .toEqual({ claimNumber: 'INC0010004', query: 'Summarise this' });
  });

  it('shows the error for a record that cannot be read', async () => {
    at('/incidents/INC0099999');
    expect(await screen.findByText('INC0099999 could not be read')).toBeInTheDocument();
  });
});

describe('Profile', () => {
  it('shows the person, groups and usage since the portal started', async () => {
    setPersona('omar');
    at('/profile');
    expect(await screen.findByText('Omar Haddad')).toBeInTheDocument();
    expect(screen.getByText('Change manager')).toBeInTheDocument();
    expect(screen.getByText('itsm-change-managers')).toBeInTheDocument();
    expect(await screen.findByTestId('usage-requests')).toHaveTextContent('7');
    expect(screen.getByTestId('usage-tokens')).toHaveTextContent('18,342');
    expect(screen.getByText(`Counted since the portal started (${when('2026-12-17T13:05:00Z')}).`)).toBeInTheDocument();
  });
});

describe('when', () => {
  it('formats in UTC whatever the browser zone', () => {
    expect(when('2026-12-17T13:25:00Z')).toBe('17 Dec, 13:25 UTC');
    expect(when(undefined)).toBe('—');
  });
});
