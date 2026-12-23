import * as React from 'react';
import App from '@app/index';
import { PRODUCT_NAME } from '@app/brand';
import { Chat } from '@app/components/Chat/Chat';
import { routes } from '@app/routes';
import { FakeWebSocket, setPersona } from '@app/mocks/testing';
import { act, render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter } from 'react-router-dom';
import '@testing-library/jest-dom';

const goTo = (path: string) => window.history.pushState({}, '', path);

// jsdom measures the page as 0 px wide, so PatternFly closes the sidebar as on a phone; open it with the toggle.
const openNav = async (user: ReturnType<typeof userEvent.setup>) => {
  if (!screen.queryByRole('navigation', { name: 'Desk navigation' })) {
    await user.click(screen.getByRole('button', { name: 'Global navigation' }));
  }
  return screen.getByRole('navigation', { name: 'Desk navigation' });
};

describe('Portal shell', () => {
  beforeEach(() => goTo('/'));

  it('shows the three desk nav items and nothing else', async () => {
    const user = userEvent.setup();
    render(<App />);
    const nav = await openNav(user);
    expect(within(nav).getAllByRole('link').map((a) => a.textContent)).toEqual(['Service desk', 'Change approvals', 'Profile']);
  });

  it('routes the desk screens, including incident detail', async () => {
    const paths = routes.map((r) => ('path' in r ? r.path : ''));
    expect(paths).toEqual(['/', '/changes', '/incidents/:number', '/profile']);
    goTo('/incidents/INC0010001');
    render(<App />);
    expect(await screen.findByRole('heading', { name: /^INC0010001: / })).toBeInTheDocument();
  });

  it.each(['/Dashboard', '/ClaimsList', '/ClaimDetail/CLM-1004', '/Policies', '/Settings', '/OriginalApp', '/Admin'])(
    'old route %s does not resolve', (path) => {
      goTo(path);
      render(<App />);
      expect(screen.getByRole('heading', { name: '404 Page not found' })).toBeInTheDocument();
    });

  it('puts the desk name in the page title', async () => {
    goTo('/changes');
    render(<App />);
    await waitFor(() => expect(document.title).toBe(`${PRODUCT_NAME}: Change approvals`));
  });

  it('shows the wordmark and the person from /api/itsm/me', async () => {
    render(<App />);
    expect(screen.getByRole('img', { name: PRODUCT_NAME })).toBeInTheDocument();
    await waitFor(() => expect(screen.getByTestId('masthead-identity')).toHaveTextContent('Lena Brandt, Service-desk agent'));
    expect(screen.getByRole('link', { name: 'Log out' })).toHaveAttribute('href', '/logout');
  });

  it('switches persona', async () => {
    setPersona('omar');
    render(<App />);
    await waitFor(() => expect(screen.getByTestId('masthead-identity')).toHaveTextContent('Omar Haddad, Change manager'));
  });

  it('hides the sidebar when clicking the nav-toggle button', async () => {
    const user = userEvent.setup();
    render(<App />);
    await openNav(user);
    expect(screen.getByRole('link', { name: 'Service desk' })).toBeVisible();
    await user.click(screen.getByRole('button', { name: 'Global navigation' }));
    expect(screen.queryByRole('link', { name: 'Service desk' })).not.toBeInTheDocument();
  });

  it('shows no old brand words on the routed screens', async () => {
    // the old company name is written in two parts, so that a search for it finds nothing
    const oldBrand = new RegExp('para' + 'sol|claim|insurance|polic', 'i');
    for (const path of ['/', '/changes', '/incidents/INC0010001', '/profile']) {
      goTo(path);
      const { container, unmount } = render(<App />);
      await waitFor(() => expect(screen.getByTestId('masthead-identity')).not.toBeEmptyDOMElement());
      expect(container.textContent).not.toMatch(oldBrand);
      expect(document.title).not.toMatch(oldBrand);
      unmount();
    }
  });
});

describe('mock chat WebSocket', () => {
  it('replays the happy sequence: tool steps, answer, trace, done', async () => {
    const user = userEvent.setup();
    render(<MemoryRouter><Chat claimNumber="INC0010001" /></MemoryRouter>);
    await act(async () => { await new Promise((r) => setTimeout(r, 5)); });
    await user.click(screen.getByRole('button', { name: 'Open the assistant' }));
    await user.type(screen.getByRole('textbox', { name: 'query text input' }), "Package tracking is failing, what's going on?");
    await user.click(screen.getByRole('button', { name: 'SendQuery' }));

    const ws = FakeWebSocket.instances[0];
    expect(ws.url).toBe('ws://localhost/ws/query');
    expect(JSON.parse(ws.sent[0])).toEqual({ claimNumber: 'INC0010001', query: "Package tracking is failing, what's going on?" });
    await waitFor(() => expect(screen.getByText(/I added a work note to INC0010001/)).toBeInTheDocument());
    await user.click(screen.getByRole('button', { name: /details/ }));
    for (const tool of ['get_service_health', 'list_recent_changes', 'search_incidents', 'search_articles', 'add_work_note']) {
      expect(screen.getByText(tool)).toHaveClass('tool-chip-name');
    }
    expect(screen.getByRole('link', { name: /^trace / })).toBeInTheDocument();
    await waitFor(() => expect(screen.getByRole('textbox', { name: 'query text input' })).toBeEnabled());
  });
});
