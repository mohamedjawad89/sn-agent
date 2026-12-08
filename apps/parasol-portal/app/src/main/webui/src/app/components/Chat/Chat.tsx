import * as React from 'react';
import { chatVariant } from './chatSession';
import { ChatDrawer } from './ChatDrawer';
import { ChatCommandBar } from './ChatCommandBar';

interface ChatProps {
    /** The record open on screen (INC… or CHG…), sent with each question as the turn's context. */
    recordNumber?: string;
    /** @deprecated use recordNumber; kept so the old claims screens still compile. */
    claimNumber?: string;
    onTurnComplete?: () => void;
}

/**
 * The Brightline assistant. Two layouts while the human chooses (?chat=a drawer, ?chat=b command bar; default a);
 * both overlay the page, so screens render it outside their grid. Same props and WebSocket contract as before.
 */
const Chat: React.FunctionComponent<ChatProps> = ({ recordNumber, claimNumber, onTurnComplete }) => {
    const record = recordNumber ?? claimNumber ?? '';
    return chatVariant() === 'b'
        ? <ChatCommandBar record={record} onTurnComplete={onTurnComplete} />
        : <ChatDrawer record={record} onTurnComplete={onTurnComplete} />;
};

export { Chat };
