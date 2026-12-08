import * as React from 'react';
import { ChatCommandBar } from './ChatCommandBar';

interface ChatProps {
    /** The record open on screen (INC… or CHG…), sent with each question as the turn's context. */
    recordNumber?: string;
    /** @deprecated use recordNumber; kept so the old claims screens still compile. */
    claimNumber?: string;
    onTurnComplete?: () => void;
}

/**
 * The Brightline assistant: a command bar at the bottom of the page (D-CHAT-1). It overlays the page, so screens
 * render it outside their grid. Same props and WebSocket contract as before.
 */
const Chat: React.FunctionComponent<ChatProps> = ({ recordNumber, claimNumber, onTurnComplete }) => (
    <ChatCommandBar record={recordNumber ?? claimNumber ?? ''} onTurnComplete={onTurnComplete} />
);

export { Chat };
