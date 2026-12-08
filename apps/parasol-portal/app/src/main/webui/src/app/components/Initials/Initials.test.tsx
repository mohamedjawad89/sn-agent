import * as React from 'react';
import { AppLayout } from '@app/components/AppLayout/AppLayout';
import { initialsOf } from '@app/components/Initials/Initials';
import { setPersona } from '@app/mocks/testing';
import { render, screen } from '@testing-library/react';
import { MemoryRouter } from 'react-router-dom';

describe('Initials', () => {
  it('takes the first and last name, else the username', () => {
    expect(initialsOf('Lena Brandt')).toBe('LB');
    expect(initialsOf('Omar Al Haddad')).toBe('OH');
    expect(initialsOf('', 'lena')).toBe('L');
    expect(initialsOf()).toBe('?');
  });

  it('shows the signed-in person as initials in the header, with no photo', async () => {
    setPersona('omar');
    render(<MemoryRouter><AppLayout><div /></AppLayout></MemoryRouter>);
    expect(await screen.findByText('OH')).toHaveClass('initials');
    expect(document.querySelector('img[src*="avatar"]')).toBeNull();
  });
});
