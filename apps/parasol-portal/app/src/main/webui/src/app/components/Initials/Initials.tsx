import * as React from 'react';

/** "Lena Brandt" -> "LB"; "lena" -> "L"; nothing -> "?". */
export const initialsOf = (name?: string, username?: string): string => {
  const words = (name || '').trim().split(/\s+/).filter(Boolean);
  if (words.length) {
    return (words[0][0] + (words.length > 1 ? words[words.length - 1][0] : '')).toUpperCase();
  }
  return username ? username[0].toUpperCase() : '?';
};

/** The signed-in person as plain initials in a circle (no photo: the sample avatar's licence is unknown). */
export const Initials: React.FunctionComponent<{ name?: string; username?: string; size?: number; className?: string }> =
  ({ name, username, size = 36, className }) => (
    <span className={`initials ${className || ''}`.trim()} data-testid="initials" aria-hidden="true"
      style={{ width: size, height: size, lineHeight: `${size}px`, fontSize: Math.round(size * 0.4) }}>
      {initialsOf(name, username)}
    </span>
  );
